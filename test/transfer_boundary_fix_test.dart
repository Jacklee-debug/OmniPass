import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart' show Value, Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:sqlite3/sqlite3.dart' as sql;
import 'support/temp_workspace.dart';

class HookRoot implements Directory {
  HookRoot(this.inner, this.afterStageDelete);
  final Directory inner;
  final void Function() afterStageDelete;
  @override
  String get path => inner.path;
  @override
  Future<Directory> createTemp([String? prefix]) async {
    final d = await inner.createTemp(prefix);
    return (prefix ?? '').startsWith('asset-transfer-')
        ? HookStage(d, afterStageDelete)
        : d;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class HookStage implements Directory {
  HookStage(this.inner, this.afterDelete);
  final Directory inner;
  final void Function() afterDelete;
  @override
  String get path => inner.path;
  @override
  Future<FileStat> stat() => inner.stat();
  @override
  Future<Directory> delete({bool recursive = false}) async {
    await inner.delete(recursive: recursive);
    afterDelete();
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// P2（2026-10-27）：导出临时文件改为同目录唯一名（`.omnipass-export-*.tmp`），
/// 不再使用固定的 `$dest.part`。测试用前缀探测代替固定路径。
Future<bool> _hasExportTemp(Directory dir) async {
  await for (final entity in dir.list()) {
    if (entity is File && entity.path.contains('.omnipass-export-')) {
      return true;
    }
  }
  return false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  setUp(() async {
    root = await createTestDirectory('omnipass-transfer-boundary-');
    db = AppDatabase.test(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });
  AssetService asOwner(String id) =>
      AssetService(db, currentUserId: () async => id);
  test(
    'streamed private dictionaries are bound only to import owner',
    () async {
      final a = asOwner('A'), b = asOwner('B'), c = asOwner('C');
      final category = await a.insertPlatformCategory(
        PlatformCategoryCompanion.insert(name: 'PRIVATE-INDUSTRY'),
      );
      await db.customStatement(
        'INSERT INTO platform_category_asset_type '
        '(platform_category_id, asset_category_id, user_id) VALUES (?, ?, ?)',
        [category, 'other', 'A'],
      );
      final merchant = await a.insertMerchant(
        MerchantsCompanion.insert(
          name: 'PRIVATE-MERCHANT',
          category: 'private',
          platformCategoryId: Value(category),
        ),
      );
      await a.createStoredValueAsset(
        platformId: merchant,
        name: 'private asset',
      );
      final doc = await a.exportToJson();
      await b.importFromJsonStream(
        Stream.value(utf8.encode(doc)),
        stagingRoot: root,
      );
      final imported = (await b.getAllAssetsWithPlatform()).single.merchant!;
      expect(imported.userId, 'B');
      final importedCategory = (await b.getAllPlatformCategories()).singleWhere(
        (row) => row.name == 'PRIVATE-INDUSTRY',
      );
      expect(importedCategory.userId, 'B');
      final links = await db
          .customSelect(
            'SELECT user_id FROM platform_category_asset_type '
            'WHERE platform_category_id=${importedCategory.id}',
          )
          .get();
      expect(links.map((row) => row.data['user_id']), ['B']);
      expect(
        (await c.getAllPlatformCategories()).any(
          (row) => row.id == importedCategory.id,
        ),
        isFalse,
      );
      expect(
        (await c.getAllMerchants()).any((m) => m.id == imported.id),
        false,
      );
    },
  );
  test('export picker rejects a switched session', () async {
    await asOwner('A').createStoredValueAsset(platformId: 1, name: 'A-PRIVATE');
    await asOwner('B').createStoredValueAsset(platformId: 1, name: 'B-PRIVATE');
    var owner = 'A';
    final s = AssetService(db, currentUserId: () async => owner);
    final dest = '${root.path}/chosen.json';
    final adapter = SettingsTransferAdapter(
      assetService: s,
      saveLocation: (_) async {
        owner = 'B';
        SessionNotificationAction.invalidate();
        return dest;
      },
      stagingRoot: () async => root,
    );
    await expectLater(
      adapter.exportToUserFile('export.json'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('会话已失效'),
        ),
      ),
    );
    expect(await File(dest).exists(), false);
    expect(await root.list().toList(), isEmpty);
  });
  for (final foreignParent in ['merchant', 'category']) {
    test(
      'both export paths reject a foreign $foreignParent reference',
      () async {
        final a = asOwner('A'), b = asOwner('B');
        late int merchant;
        if (foreignParent == 'merchant') {
          merchant = await b.insertMerchant(
            MerchantsCompanion.insert(
              name: 'B-PRIVATE-MERCHANT',
              category: 'private',
            ),
          );
        } else {
          final category = await b.insertPlatformCategory(
            PlatformCategoryCompanion.insert(name: 'B-PRIVATE-CATEGORY'),
          );
          // F3（2026-10-28 验收）：创建商户时已拒绝跨账户父关联，
          // 这里直接插库模拟历史脏数据，验证导出侧仍然拒绝。
          merchant = await db.customInsert(
            'INSERT INTO merchants '
            '(user_id, name, category, platform_category_id) '
            "VALUES ('A', 'A-MERCHANT', 'private', ?)",
            variables: [Variable.withInt(category)],
          );
        }
        // P2（2026-10-27）：服务已拒绝跨账户父关联。这里直接插库模拟历史脏数据，
        // 验证「已有非法引用不会变成导出他人私有数据的授权」。
        await db.customStatement(
          'INSERT INTO asset_base (user_id, name, platform_id, asset_type, category_id) '
          "VALUES ('A', 'A-asset', ?, 'stored_value', 'daily')",
          [merchant],
        );
        await expectLater(a.exportToJson(), throwsFormatException);
        await expectLater(
          a.exportToFile(stagingRoot: root),
          throwsFormatException,
        );
        expect(await root.list().toList(), isEmpty);
      },
    );
  }
  test('both export paths omit another owners category link', () async {
    final a = asOwner('A');
    final category = await a.insertPlatformCategory(
      PlatformCategoryCompanion.insert(name: 'A-CATEGORY'),
    );
    await db.customStatement(
      'INSERT INTO platform_category_asset_type '
      '(platform_category_id, asset_category_id, user_id) VALUES (?, ?, ?)',
      [category, 'other', 'B'],
    );
    final merchant = await a.insertMerchant(
      MerchantsCompanion.insert(
        name: 'A-MERCHANT',
        category: 'private',
        platformCategoryId: Value(category),
      ),
    );
    await a.createStoredValueAsset(platformId: merchant, name: 'A-asset');
    final memory = jsonDecode(await a.exportToJson()) as Map;
    expect(memory['tables']['platform_category_asset_type'], isEmpty);
    final artifact = await a.exportToFile(stagingRoot: root);
    final file = jsonDecode(await File(artifact.path).readAsString()) as Map;
    expect(file['tables']['platform_category_asset_type'], isEmpty);
  });
  test('import picker rejects a switched session without writes', () async {
    final source = asOwner('SOURCE');
    await source.createStoredValueAsset(platformId: 1, name: 'import source');
    final input = File('${root.path}/source.json');
    await input.writeAsString(await source.exportToJson());
    var owner = 'A';
    final s = AssetService(db, currentUserId: () async => owner);
    final adapter = SettingsTransferAdapter(
      assetService: s,
      openImportFile: () async {
        owner = 'B';
        SessionNotificationAction.invalidate();
        return input.path;
      },
      stagingRoot: () async => root,
    );
    await expectLater(
      adapter.importFromUserFile(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('会话已失效'),
        ),
      ),
    );
    expect(await asOwner('A').getAllAssetsWithPlatform(), isEmpty);
    expect(await asOwner('B').getAllAssetsWithPlatform(), isEmpty);
  });
  test(
    'lease captured before confirmation cannot open later save picker',
    () async {
      var owner = 'A';
      final service = AssetService(db, currentUserId: () async => owner);
      final lease = await service.captureTransferLease();
      // Confirmation awaited; identity changed without an epoch notification.
      owner = 'B';
      var pickerOpened = false;
      final adapter = SettingsTransferAdapter(
        assetService: service,
        saveLocation: (_) async {
          pickerOpened = true;
          return '${root.path}/out.json';
        },
        stagingRoot: () async => root,
      );
      await expectLater(
        adapter.exportToUserFile('out.json', transferLease: lease),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', '迁移期间账户已切换'),
        ),
      );
      expect(pickerOpened, isFalse);
      expect(await root.list().toList(), isEmpty);
    },
  );
  test(
    'session change after copy prevents final rename and removes partial file',
    () async {
      await asOwner('A').createStoredValueAsset(platformId: 1, name: 'private');
      final dest = '${root.path}/out.json';
      var invalidated = false;
      final service = AssetService(
        db,
        currentUserId: () async {
          // P2（2026-10-27）：临时文件不再用固定的 $dest.part，
          // 改为同目录下唯一临时名（.omnipass-export-*.tmp）。
          if (!invalidated && await _hasExportTemp(root)) {
            invalidated = true;
            SessionNotificationAction.invalidate();
          }
          return 'A';
        },
      );
      final adapter = SettingsTransferAdapter(
        assetService: service,
        saveLocation: (_) async => dest,
        stagingRoot: () async => root,
      );
      await expectLater(
        adapter.exportToUserFile('out.json'),
        throwsA(isA<ExpiredBusinessIntent>()),
      );
      expect(invalidated, isTrue);
      expect(await root.list().toList(), isEmpty);
    },
  );
  test('export rejects invalidation during final stage cleanup', () async {
    final a = asOwner('A');
    await a.createStoredValueAsset(platformId: 1, name: 'PRIVATE-ARTIFACT');
    final epoch = SessionNotificationAction.commitEpoch.value;
    await expectLater(
      a.exportToFile(
        stagingRoot: HookRoot(root, SessionNotificationAction.invalidate),
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('会话已失效'),
        ),
      ),
    );
    expect(SessionNotificationAction.commitEpoch.value, greaterThan(epoch));
    expect(await root.list().toList(), isEmpty);
  });
  test('stage cleanup failure deletes unreturned plaintext artifact', () async {
    final a = asOwner('A');
    await a.createStoredValueAsset(platformId: 1, name: 'PRIVATE-RESIDUE');
    await expectLater(
      a.exportToFile(
        stagingRoot: HookRoot(
          root,
          () => throw FileSystemException('synthetic cleanup failure'),
        ),
      ),
      throwsA(isA<FileSystemException>()),
    );
    final artifacts = await root
        .list(recursive: true)
        .where((e) => e is File && e.path.endsWith('.json'))
        .toList();
    expect(artifacts, isEmpty);
  });
  test(
    'legacy interrupted install recovers original before application opens',
    () async {
      const key = 'synthetic-audit-key';
      final main = File('${root.path}/main.db');
      final old = AppDatabase.test(
        NativeDatabase(
          main,
          setup: (d) => DatabaseEncryptionService.applyKey(d, key),
        ),
      );
      await AssetService(
        old,
        currentUserId: () async => 'A',
      ).createStoredValueAsset(platformId: 1, name: 'ORIGINAL-SAFE');
      await old.close();
      await main.rename('${main.path}.restore-old');
      final candidate = sql.sqlite3.open(main.path);
      DatabaseEncryptionService.applyKey(candidate, key);
      candidate.execute('CREATE TABLE incompatible(value TEXT)');
      candidate.userVersion = 17;
      candidate.close();
      DatabaseEncryptionService.verifyEncryptedDatabase(main, key);
      await DatabaseEncryptionService.ensureEncryptedDatabase(main, key);
      final reopened = AppDatabase.test(
        NativeDatabase(
          main,
          setup: (d) => DatabaseEncryptionService.applyKey(d, key),
        ),
      );
      try {
        expect(
          (await reopened
                  .customSelect('SELECT name FROM asset_base')
                  .getSingle())
              .data['name'],
          'ORIGINAL-SAFE',
        );
      } finally {
        await reopened.close();
      }
      expect(await File('${main.path}.restore-old').exists(), false);
    },
  );
}
