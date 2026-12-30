import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

// DATA11 切片 4 行为 RED：维护（checkpoint/close）必须等待 owned 顶层事务的
// onFailure 补偿 settle，不能只排空 interceptor 层的 _inFlight 就 close。
//
// 缺陷时序：owned 事务 body 抛错 → drift rollback（interceptor 层 _inFlight
// 归零）→ `_runOwned` catch 里 `await onFailure` 补偿（此时 _inFlight 已归零
// 但 owned 层 owner 仍非 null）→ finally 才清 owner。维护 enter() 只排空
// _inFlight，会在补偿 settle 前就 checkpoint/close。
//
// 本测试用 `runOwnedTopLevelTransaction` 的 onFailure 作为补偿载体（契约第
// 121 行的「prefs 补偿」在 runMerchantCatalogWrite 里正是放进 onFailure 的），
// 用 Completer 卡住补偿，断言 checkpoint 在补偿 settle 前不得完成。

class _MemorySecrets implements SecureStorageBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> deleteAll() async => values.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String key;

  setUp(() async {
    directory = await createTestDirectory('omnipass-s4-maintenance-');
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(_MemorySecrets());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    key = await DatabaseEncryptionService.getOrCreateKey();
    final databaseFile = File('${directory.path}/omnipass.db');
    final db = sqlite.sqlite3.open(databaseFile.path);
    try {
      DatabaseEncryptionService.applyKey(db, key);
      db.execute('CREATE TABLE fixture (value TEXT NOT NULL)');
    } finally {
      db.close();
    }
  });

  tearDown(() async {
    SecureStorageService.resetBackendForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await directory.delete(recursive: true);
  });

  test('维护 checkpoint/close 必须等待 owned 事务补偿 settle', () async {
    final container = ProviderContainer();
    try {
      final db = container.read(appDatabaseProvider);
      final lifecycle = container.read(backupServiceProvider).lifecycle!;

      final compensationStarted = Completer<void>();
      final releaseCompensation = Completer<void>();

      // owned 事务 body 抛错，onFailure 补偿被 Completer 卡住。
      final ownedWrite = db.runOwnedTopLevelTransaction<void>(
        (write) async {
          throw StateError('injected owned failure');
        },
        onFailure: (error) async {
          compensationStarted.complete();
          await releaseCompensation.future; // 补偿卡住（owner 仍非 null）
        },
      );

      // 等 owned 事务进入补偿 pending 态。
      await compensationStarted.future;

      // 触发维护 checkpoint/close（不 await）。
      var checkpointDone = false;
      final checkpointFuture = lifecycle.checkpointAndClose().then(
        (_) => checkpointDone = true,
      );

      // 给 checkpoint 一个在补偿未 release 时完成的机会。
      await Future<void>.delayed(const Duration(milliseconds: 80));

      // 正确行为：checkpoint 必须等补偿 settle，此时不得完成。
      // 当前实现（缺陷）：checkpoint 不等补偿，已经完成 → RED 命中。
      expect(
        checkpointDone,
        isFalse,
        reason: '维护 checkpoint/close 必须在 owned 事务补偿 settle 之后',
      );

      // 放行补偿，两者都应收尾。
      releaseCompensation.complete();
      try {
        await ownedWrite;
      } on StateError {
        // owned body 抛错是预期；补偿已 settle。
      }
      await checkpointFuture;
    } finally {
      await container.read(appDatabaseProvider).close();
      container.dispose();
    }
  });
}
