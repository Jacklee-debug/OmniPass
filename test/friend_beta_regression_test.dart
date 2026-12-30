import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/constants/asset_quantity.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/storage/app_paths.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/features/asset/presentation/paid_fx_fields.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/auth_secure_storage_backend.dart';
import 'support/authenticated_fixture.dart';
import 'support/temp_workspace.dart';

const _paths = MethodChannel('plugins.flutter.io/path_provider');
const _notifications = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);

class _RefuseActiveSessionRemoval extends InMemorySharedPreferencesStore {
  _RefuseActiveSessionRemoval() : super.withData({});
  bool refuse = false;

  @override
  Future<bool> remove(String key) async {
    if (refuse && key == 'flutter.current_user_id') {
      throw StateError('synthetic active preference deletion failure');
    }
    return super.remove(key);
  }
}

AppDatabase _open(File file, String key) => AppDatabase.test(
  NativeDatabase(
    file,
    setup: (db) => DatabaseEncryptionService.applyKey(db, key),
  ),
);

AssetService _owner(AppDatabase db) =>
    AssetService(db, currentUserId: () async => 'A');

Future<int> _seed(File file, String key, String name) async {
  final db = _open(file, key);
  try {
    return await _owner(db).createStoredValueAsset(platformId: 1, name: name);
  } finally {
    await db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late Directory support;
  late String key;

  setUp(() async {
    root = await createTestDirectory('omnipass-friend-audit-');
    support = await Directory('${root.path}/support').create();
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    SessionManager.resetProcessStateForTesting();
    key = await DatabaseEncryptionService.getOrCreateKey();
    messenger.setMockMethodCallHandler(
      _paths,
      (call) async => call.method == 'getApplicationSupportDirectory'
          ? support.path
          : root.path,
    );
    messenger.setMockMethodCallHandler(
      _notifications,
      (call) async =>
          call.method == 'pendingNotificationRequests' ? <dynamic>[] : null,
    );
  });

  tearDown(() async {
    SessionManager.resetProcessStateForTesting();
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.resetBackendForTesting();
    messenger.setMockMethodCallHandler(_paths, null);
    messenger.setMockMethodCallHandler(_notifications, null);
    await root.delete(recursive: true);
  });

  Future<File> seedLive(String name) async {
    final live = File('${support.path}/OmniPass/omnipass.db');
    await live.parent.create(recursive: true);
    await _seed(live, key, name);
    return live;
  }

  Future<List<String?>> names(File file, {bool verify = false}) async {
    final db = _open(file, key);
    try {
      if (verify) await verifyDatabaseReadWrite(db);
      return (await db.getAllAssets(userId: 'A')).map((a) => a.name).toList();
    } finally {
      await db.close();
    }
  }

  test(
    'B01 nonempty foreign encrypted DB is refused without replacing the live file',
    () async {
      final live = await seedLive('existing right');
      final candidate = File('${root.path}/unversioned.db');
      final raw = sqlite.sqlite3.open(candidate.path);
      try {
        DatabaseEncryptionService.applyKey(raw, key);
        raw.execute('CREATE TABLE unrelated(value TEXT)');
        raw.execute("INSERT INTO unrelated VALUES ('not an OmniPass backup')");
        expect(raw.userVersion, 0);
      } finally {
        raw.close();
      }
      expect(await candidate.length(), greaterThan(0));
      var checkpointed = false;
      final restore = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => checkpointed = true,
          reopenAndVerify: () async =>
              fail('cannot reopen a rejected candidate'),
        ),
      );
      final before = await live.readAsBytes();
      for (final version in [0, AppDatabase.schemaVersionValue]) {
        final handle = sqlite.sqlite3.open(candidate.path);
        try {
          DatabaseEncryptionService.applyKey(handle, key);
          handle.userVersion = version;
        } finally {
          handle.close();
        }
        final rejected = await candidate.readAsBytes();
        await expectLater(
          restore.restoreBackup(candidate.path),
          throwsFormatException,
        );
        expect(await candidate.readAsBytes(), rejected);
      }
      expect(checkpointed, isFalse);
      expect(await live.readAsBytes(), before);
      expect(await names(live), ['existing right']);
    },
  );

  test(
    'B02 restore includes committed rows from the selected backup WAL',
    () async {
      final live = await seedLive('live before restore');
      final candidate = File('${root.path}/hot-backup.db');
      final id = await _seed(candidate, key, 'checkpointed');
      final writer = sqlite.sqlite3.open(candidate.path);
      try {
        DatabaseEncryptionService.applyKey(writer, key);
        writer.execute('PRAGMA journal_mode=WAL');
        writer.execute('PRAGMA wal_autocheckpoint=0');
        writer.execute(
          "UPDATE asset_base SET name='committed in WAL' WHERE id=?",
          [id],
        );
        expect(
          writer.select('SELECT name FROM asset_base WHERE id=?', [
            id,
          ]).single['name'],
          'committed in WAL',
        );
        expect(await File('${candidate.path}-wal').length(), greaterThan(0));
        final sourceBytes = await candidate.readAsBytes();
        var finalised = false;
        final restore = BackupService(
          lifecycle: BackupDatabaseLifecycle(
            checkpointAndClose: () async {},
            reopenAndVerify: () async {
              expect(await names(live, verify: true), ['committed in WAL']);
            },
            afterRestore: () async => finalised = true,
          ),
        );
        await restore.restoreBackup(candidate.path);
        expect(finalised, isTrue);
        expect(await candidate.readAsBytes(), sourceBytes);
        expect(await names(live), ['committed in WAL']);
        expect(
          writer.select('SELECT name FROM asset_base WHERE id=?', [
            id,
          ]).single['name'],
          'committed in WAL',
        );
      } finally {
        writer.close();
      }
    },
  );

  test(
    'B03 failure removing the active preference still revokes remembered access',
    () async {
      final backing = _RefuseActiveSessionRemoval();
      SharedPreferencesStorePlatform.instance = backing;
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      await session.rememberThisDevice('A');
      expect((await backing.getAll())['flutter.remembered_user_id'], 'A');
      backing.refuse = true;
      await expectLater(session.logout(), throwsStateError);
      expect(await session.getCurrentUserId(), isNull);
      expect((await backing.getAll())['flutter.remembered_user_id'], isNull);
      expect(
        await SecureStorageService.readStrict('remembered_session:A'),
        isNull,
      );
      SessionManager.resetProcessStateForTesting();
      final cold = SessionManager(db);
      expect(await cold.tryRememberedSession(), isFalse);
      expect(await cold.getCurrentUserId(), isNull);
    },
  );

  test(
    'B04 an empty target and empty sidecar do not mask a populated old DB',
    () async {
      final legacy = File('${root.path}/omnipass.db');
      await _seed(legacy, key, 'legacy right');
      final target = File('${support.path}/OmniPass/omnipass.db');
      await target.parent.create(recursive: true);
      await target.writeAsBytes([]);
      await File('${target.path}-wal').writeAsBytes([]);
      final selected = await resolveDatabaseFile(
        documentsDir: root,
        supportDir: support,
      );
      expect(selected.path, legacy.path);
      await DatabaseEncryptionService.ensureEncryptedDatabase(selected, key);
      expect(await names(selected), ['legacy right']);
      expect(await target.length(), 0);
      final wal = File('${target.path}-wal');
      await wal.writeAsBytes([1]);
      await expectLater(
        resolveDatabaseFile(documentsDir: root, supportDir: support),
        throwsStateError,
      );
      expect(await wal.readAsBytes(), [1]);
      expect(await names(legacy), ['legacy right']);
    },
  );

  testWidgets(
    'B05 switching foreign currency clears and requires a new conversion',
    (tester) async {
      final rate = TextEditingController();
      final base = TextEditingController();
      addTearDown(rate.dispose);
      addTearDown(base.dispose);
      var currency = 'USD';
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) {
                update = setState;
                return PaidFxFields(
                  currency: currency,
                  amountCents: () => 100,
                  rateController: rate,
                  baseController: base,
                );
              },
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).first, '7.25');
      await tester.pumpAndSettle();
      expect(base.text, '7.25');
      update(() => currency = 'HKD');
      await tester.pumpAndSettle();
      expect(find.textContaining('HKD 付款'), findsOneWidget);
      expect(rate.text, isEmpty);
      expect(base.text, isEmpty);
      expect(
        () => parsePaymentFx(
          amountCents: 100,
          currency: currency,
          rateText: rate.text,
          baseText: base.text,
        ),
        throwsArgumentError,
      );
      await tester.enterText(find.byType(TextField).first, '0.92');
      await tester.pumpAndSettle();
      final conversion = parsePaymentFx(
        amountCents: 100,
        currency: currency,
        rateText: rate.text,
        baseText: base.text,
      );
      await tester.runAsync(() async {
        final db = AppDatabase.test(NativeDatabase.memory());
        try {
          final service = _owner(db);
          final id = await service.createStoredValueAsset(
            platformId: 1,
            name: 'synthetic FX',
          );
          await service.recharge(
            id,
            1,
            paidAmountCents: 100,
            paidCurrency: currency,
            paidBaseCents: conversion.baseCents,
            fxRateMicros: conversion.rateMicros,
            cashDirection: 'out',
          );
          final entry = (await service.getTransactions(id)).single;
          expect(entry.paidCurrency, 'HKD');
          expect(entry.paidBaseCents, 92);
        } finally {
          await db.close();
        }
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('B05 passing through CNY clears a previous foreign quote', () {
    final rate = TextEditingController(text: '7.25');
    final base = TextEditingController(text: '7.25');
    addTearDown(rate.dispose);
    addTearDown(base.dispose);
    final cny = changePaymentFxCurrency('USD', 'CNY', rate: rate, base: base);
    expect(cny, 'CNY');
    expect(rate.text, isEmpty);
    expect(base.text, isEmpty);
    expect(changePaymentFxCurrency(cny, 'USD', rate: rate, base: base), 'USD');
    expect(rate.text, isEmpty);
  });

  test(
    'B06 A10 rejects excessive finite inputs before writing either row',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = _owner(db);
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'points',
        initialPoints: 100,
      );
      final first = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'first',
        unit: '积分',
      );
      final second = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'second',
        unit: '积分',
      );
      final preview = (await service.previewPointsReconciliation(id))!;
      expect(preview.isCandidate, isTrue);
      final applied = await service.applyPointsReconciliation(
        PointsReconciliationPlan(
          operationId: 'synthetic-large-values',
          preview: preview,
          changes: [
            PointsReconciliationChange(itemId: first, current: 1e308),
            PointsReconciliationChange(itemId: second, current: 1e308),
          ],
        ),
        confirmed: true,
      );
      expect(applied, PointsReconciliationStatus.rejected);
      expect((await service.getItems(id)).map((row) => row.current), [0, 0]);
      expect(await db.select(db.pointsReconciliationOperations).get(), isEmpty);
      final summary = await service.getStatistics();
      expect(summary['currentByTypeAndUnit']['points']['积分'], 0);
    },
  );

  test(
    'C01 quantity rejection is atomic for items and legacy points',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = _owner(db);
      final assetId = await service.createPointsAsset(
        platformId: 1,
        name: 'points',
      );
      final maximum = maxAssetQuantity.toDouble();
      await expectLater(
        service.addItem(
          assetId: assetId,
          itemType: 'points',
          unit: '分',
          name: 'oversize',
          current: 1e308,
        ),
        throwsArgumentError,
      );
      expect(await service.getItems(assetId), isEmpty);
      await expectLater(
        service.earnPoints(assetId, 1e308),
        throwsArgumentError,
      );
      final itemId = await service.addItem(
        assetId: assetId,
        itemType: 'points',
        name: 'valid',
        current: maximum,
        unit: '积分',
      );
      await expectLater(service.rechargeItem(itemId, 1), throwsArgumentError);
      await expectLater(
        service.updateItem(
          itemId,
          const AssetItemsCompanion(baseline: Value(1e308)),
        ),
        throwsArgumentError,
      );
      expect((await service.getItem(itemId))?.current, maximum);
      expect((await service.getItem(itemId))?.baseline, isNull);
      expect(await db.select(db.transactionLedger).get(), isEmpty);
      expect(await db.select(db.pointsBatch).get(), isEmpty);
    },
  );

  test(
    'C01 invalid quantities in JSON leave both import destinations empty',
    () async {
      final source = AppDatabase.test(NativeDatabase.memory());
      final target = AppDatabase.test(NativeDatabase.memory());
      addTearDown(source.close);
      addTearDown(target.close);
      final service = _owner(source);
      final id = await service.createPointsAsset(platformId: 1, name: 'valid');
      await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'item',
        current: 10,
      );
      final doc =
          jsonDecode(await service.exportToJson()) as Map<String, dynamic>;
      (doc['tables']['asset_items'] as List).single['current'] = 1e308;
      final corrupted = jsonEncode(doc);
      final importer = _owner(target);
      await expectLater(
        importer.importFromJson(corrupted),
        throwsFormatException,
      );
      await expectLater(
        importer.importFromJsonStream(
          Stream.value(utf8.encode(corrupted)),
          stagingRoot: root,
        ),
        throwsFormatException,
      );
      expect(await target.getAllAssets(userId: 'A'), isEmpty);
    },
  );
}
