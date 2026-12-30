import 'dart:io';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'support/temp_workspace.dart';

Map<String, Object?> _snapshot(sqlite.Database raw) {
  final schema = raw.select(
    'SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name',
  );
  return {
    'schema': schema.map((r) => Map<String, Object?>.from(r)).toList(),
    for (final row in schema.where((r) => r['type'] == 'table'))
      row['name'] as String: raw
          .select('SELECT * FROM "${row['name']}" ORDER BY rowid')
          .map((r) => Map<String, Object?>.from(r))
          .toList(),
    'user_version': raw.select('PRAGMA user_version').single['user_version'],
  };
}

class _FailPointsReinsert extends AppDatabase {
  _FailPointsReinsert(sqlite.Database raw)
    : super.test(NativeDatabase.opened(raw, closeUnderlyingOnClose: true)) {
    raw.createFunction(
      functionName: 'audit_after_delete',
      directOnly: false,
      argumentCount: const sqlite.AllowedArgumentCount(1),
      function: (args) {
        deletes++;
        rowsAtFailure =
            raw.select(
                  'SELECT count(*) AS n FROM asset_items WHERE asset_id = ?',
                  [args[0]],
                ).single['n']
                as int;
        fired = true;
        return 0;
      },
    );
  }
  bool instrumented = false;
  bool fired = false;
  int deletes = 0;
  int? rowsAtFailure;

  @override
  Future<void> customStatement(String statement, [List<Object?>? args]) async {
    await super.customStatement(statement, args);
    if (!instrumented &&
        statement.contains('UPDATE asset_items SET baseline = total')) {
      instrumented = true;
      // Initial conversion has already inserted its row. Observe its real
      // DELETE, then fail the private replacement insert with actual SQLite SQL.
      await super.customStatement('''
        CREATE TRIGGER audit_record_delete AFTER DELETE ON asset_items
        BEGIN SELECT audit_after_delete(OLD.asset_id); END
      ''');
      await super.customStatement('''
        CREATE TRIGGER audit_reject_reinsert BEFORE INSERT ON asset_items
        BEGIN INSERT INTO audit_missing_table VALUES (1); END
      ''');
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<Directory> scratch() => createTestDirectory('migration-regression-');
  test(
    'v8 upgrade SQL failure rolls back all schema and data then retries once',
    () async {
      final dir = await scratch();
      final file = File('${dir.path}/rollback-v8.db');
      var db = AppDatabase.test(NativeDatabase(file));
      final service = AssetService(db, currentUserId: () async => 'A');
      final asset = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 1200,
      );
      final ext = (await db.getPointsExtension(asset, userId: 'A'))!;
      await db.insertPointsBatch(
        PointsBatchCompanion(
          assetPointsId: Value(ext.id),
          originalAmount: const Value(300),
          remainingAmount: const Value(300),
          expiresAt: Value(DateTime(2027, 5, 1)),
        ),
        userId: 'A',
      );
      await db.updateAsset(
        AssetBaseCompanion(
          id: Value(asset),
          remainingValue: const Value(1500),
          totalValue: const Value(1500),
        ),
        userId: 'A',
      );
      await db.close();
      final raw = sqlite.sqlite3.open(file.path);
      raw.execute('DROP TABLE asset_items');
      raw.execute('ALTER TABLE asset_base DROP COLUMN sub_category');
      raw.execute('ALTER TABLE transaction_ledger DROP COLUMN item_id');
      raw.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
      raw.execute('PRAGMA user_version = 8');
      expect(
        raw.select('PRAGMA table_info(asset_base)').map((r) => r['name']),
        isNot(contains('sub_category')),
      );
      expect(
        raw
            .select('PRAGMA table_info(transaction_ledger)')
            .map((r) => r['name']),
        isNot(contains('item_id')),
      );
      final before = _snapshot(raw);
      raw.close();
      final fault = _FailPointsReinsert(sqlite.sqlite3.open(file.path));
      db = fault;
      try {
        await expectLater(
          db.getItemsByAsset(asset, userId: 'A'),
          throwsA(
            isA<sqlite.SqliteException>().having(
              (e) => e.message,
              'SQL failure',
              contains('audit_missing_table'),
            ),
          ),
        );
        expect(fault.instrumented, isTrue);
        expect(fault.deletes, 1);
        expect(
          fault.rowsAtFailure,
          0,
          reason: 'original conversion row was deleted before failure',
        );
        expect(
          fault.fired,
          isTrue,
          reason: 'fault must reach replacement insert after DELETE',
        );
        await db.close();
        final failed = sqlite.sqlite3.open(file.path);
        expect(
          _snapshot(failed),
          before,
          reason: 'failed upgrade must restore exact v8 schema and rows',
        );
        expect(failed.select('PRAGMA user_version').single['user_version'], 8);
        failed.close();
        db = AppDatabase.test(NativeDatabase(file));
        final items = await db.getItemsByAsset(asset, userId: 'A');
        expect(items, hasLength(2));
        expect(items.fold<double>(0, (s, i) => s + i.current), 1500);
        await db.close();
        db = AppDatabase.test(NativeDatabase(file));
        expect(
          await db.getItemsByAsset(asset, userId: 'A'),
          items,
          reason: 'second open cannot duplicate conversion',
        );
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'genuine v8 points conserve quantity and per-batch expiry on upgrade',
    () async {
      final dir = await scratch();
      final file = File('${dir.path}/v8.db');
      var db = AppDatabase.test(NativeDatabase(file));
      final service = AssetService(db, currentUserId: () async => 'A');
      final asset = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 1200,
        effectiveUntil: DateTime(2027, 1, 1),
      );
      final ext = (await db.getPointsExtension(asset, userId: 'A'))!;
      await db.insertPointsBatch(
        PointsBatchCompanion(
          assetPointsId: Value(ext.id),
          originalAmount: const Value(300),
          remainingAmount: const Value(300),
          expiresAt: Value(DateTime(2027, 5, 1)),
        ),
        userId: 'A',
      );
      await db.updateAsset(
        AssetBaseCompanion(
          id: Value(asset),
          remainingValue: const Value(1500),
          totalValue: const Value(1500),
        ),
        userId: 'A',
      );
      await db.close();
      final raw = sqlite.sqlite3.open(file.path);
      // Exact physical additions since v8 commit 8dbe0ef.
      raw.execute('DROP TABLE asset_items');
      raw.execute('ALTER TABLE asset_base DROP COLUMN sub_category');
      raw.execute('ALTER TABLE transaction_ledger DROP COLUMN item_id');
      raw.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
      raw.execute('PRAGMA user_version = 8');
      raw.close();
      db = AppDatabase.test(NativeDatabase(file));
      try {
        final items = await db.getItemsByAsset(asset, userId: 'A');
        expect(items.fold<double>(0, (sum, i) => sum + i.current), 1500);
        expect(items, hasLength(2));
        expect(
          items.map((i) => i.expiresAt),
          containsAll([DateTime(2027, 1, 1), DateTime(2027, 5, 1)]),
        );
        expect(items.every((i) => i.userId == 'A'), isTrue);
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'v11 intentionally cleared zero item is not overwritten from stale parent',
    () async {
      final dir = await scratch();
      final file = File('${dir.path}/zero.db');
      var db = AppDatabase.test(NativeDatabase(file));
      final service = AssetService(db, currentUserId: () async => 'A');
      final asset = await service.createPointsAsset(
        platformId: 1,
        name: 'cleared',
        initialPoints: 1200,
      );
      final item = await service.addItem(
        assetId: asset,
        itemType: 'points',
        name: '积分',
        baseline: 0,
        current: 0,
      );
      await db.close();
      final raw = sqlite.sqlite3.open(file.path);
      raw.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
      raw.execute('PRAGMA user_version = 11');
      raw.close();
      db = AppDatabase.test(NativeDatabase(file));
      try {
        final result = await db.getItemById(item, userId: 'A');
        expect(result, isNotNull, reason: '升级不可删除或替换用户已录入的零值条目');
        expect(result?.current, 0);
        expect(await db.getItemsByAsset(asset, userId: 'A'), hasLength(1));
      } finally {
        await db.close();
        await dir.delete(recursive: true);
      }
    },
  );
  for (final version in [10, 11]) {
    test(
      'v$version names repaired without changing edited item amounts',
      () async {
        final dir = await scratch();
        final file = File('${dir.path}/old.db');
        var db = AppDatabase.test(NativeDatabase(file));
        final service = AssetService(db, currentUserId: () async => 'A');
        final asset = await service.createPointsAsset(
          platformId: 1,
          name: 'old',
          initialPoints: 1200,
          subCategory: '电商积分',
        );
        final item = await service.addItem(
          assetId: asset,
          itemType: 'points',
          name: '积分',
          baseline: 17,
          current: 9,
          variety: '电商积分',
        );
        await db.close();
        final raw = sqlite.sqlite3.open(file.path);
        raw.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
        raw.execute('PRAGMA user_version = $version');
        raw.close();
        db = AppDatabase.test(NativeDatabase(file));
        try {
          expect(
            (await db.getAssetById(asset, userId: 'A'))!.subCategory,
            '电商会员',
          );
          final result = (await db.getItemById(item, userId: 'A'))!;
          expect(result.variety, '电商会员');
          expect(result.current, 9);
          expect(result.baseline, 17);
          expect(
            (await db.customSelect('PRAGMA user_version').getSingle())
                .data['user_version'],
            AppDatabase.schemaVersionValue,
          );
        } finally {
          await db.close();
          await dir.delete(recursive: true);
        }
      },
    );
  }
}
