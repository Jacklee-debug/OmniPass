import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

// Independent audit fixtures: do not reuse the implementation's canonicalizer
// or reconciliation-specific test helpers when checking database preservation.
Future<String> databaseSnapshot(AppDatabase db) async {
  final names = db.allTables.map((t) => t.actualTableName).toList()..sort();
  return jsonEncode({
    for (final name in [...names, 'sqlite_sequence'])
      name:
          (await db.customSelect('SELECT * FROM "$name" ORDER BY rowid').get())
              .map((r) => r.data)
              .toList(),
  });
}

Future<(int, int, int)> seed(AssetService service) async {
  final asset = await service.createPointsAsset(
    platformId: 1,
    name: 'independent synthetic evidence',
    initialPoints: 900,
  );
  final first = await service.addItem(
    assetId: asset,
    itemType: 'points',
    unit: '分',
    name: 'first',
    baseline: 50,
    current: 0,
  );
  final second = await service.addItem(
    assetId: asset,
    itemType: 'points',
    unit: '分',
    name: 'second',
    baseline: 75,
    current: 5,
  );
  return (asset, first, second);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'independent: second item failure rolls back first and all history',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'audit-A');
      final (asset, first, second) = await seed(service);
      final plan = PointsReconciliationPlan(
        operationId: 'independent-partial-failure',
        preview: (await service.previewPointsReconciliation(asset))!,
        changes: [
          PointsReconciliationChange(itemId: second, current: 200),
          PointsReconciliationChange(itemId: first, current: 100),
        ],
      );
      await db.customStatement('''
      CREATE TRIGGER audit_second_update BEFORE UPDATE ON asset_items
      WHEN OLD.id = $second
      BEGIN SELECT RAISE(ABORT, 'independent second-item failure'); END
    ''');
      final before = await databaseSnapshot(db);
      await expectLater(
        service.applyPointsReconciliation(plan, confirmed: true),
        throwsA(anything),
      );
      expect(await databaseSnapshot(db), before);
      await db.customStatement('DROP TRIGGER audit_second_update');
      expect(
        await service.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.applied,
      );
      expect((await service.getItem(first))!.current, 100);
      expect((await service.getItem(second))!.current, 200);
      expect(
        await db.select(db.pointsReconciliationOperations).get(),
        hasLength(1),
      );
    },
  );

  for (final scope in [
    'transaction',
    'exclusive',
    'exclusive-in-transaction',
  ]) {
    test('independent: $scope rejects before resolving owner', () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'audit-A');
      final (asset, first, _) = await seed(service);
      final plan = PointsReconciliationPlan(
        operationId: 'independent-$scope',
        preview: (await service.previewPointsReconciliation(asset))!,
        changes: [PointsReconciliationChange(itemId: first, current: 100)],
      );
      var ownerReads = 0;
      final guarded = AssetService(
        db,
        currentUserId: () async {
          ownerReads++;
          throw StateError('owner must not be consulted in an outer scope');
        },
      );
      final before = await databaseSnapshot(db);
      Future<PointsReconciliationStatus> apply() =>
          guarded.applyPointsReconciliation(plan, confirmed: true);
      final status = switch (scope) {
        'transaction' => await db.transaction(apply),
        'exclusive' => await db.exclusively(apply),
        _ => await db.transaction(() => db.exclusively(apply)),
      };
      expect(status, PointsReconciliationStatus.unsupportedTransaction);
      expect(ownerReads, 0);
      expect(await databaseSnapshot(db), before);
    });
  }

  test(
    'independent: a mixed points/miles plan rejects every selected row',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'audit-A');
      final (asset, first, _) = await seed(service);
      final miles = await service.addItem(
        assetId: asset,
        itemType: 'miles',
        name: 'excluded miles',
        current: 30,
      );
      final plan = PointsReconciliationPlan(
        operationId: 'independent-mixed-types',
        preview: (await service.previewPointsReconciliation(asset))!,
        changes: [
          PointsReconciliationChange(itemId: first, current: 100),
          PointsReconciliationChange(itemId: miles, current: 200),
        ],
      );
      final before = await databaseSnapshot(db);
      expect(
        await service.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.rejected,
      );
      expect(await databaseSnapshot(db), before);
    },
  );

  test(
    'independent: explicit zero and null baseline change only selected columns',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'audit-A');
      final (asset, first, second) = await seed(service);
      final before =
          jsonDecode(await databaseSnapshot(db)) as Map<String, dynamic>;
      final plan = PointsReconciliationPlan(
        operationId: 'independent-explicit-zero',
        preview: (await service.previewPointsReconciliation(asset))!,
        changes: [
          PointsReconciliationChange(
            itemId: second,
            current: 0,
            confirmBaseline: true,
            baseline: null,
          ),
        ],
      );
      expect(
        await service.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.applied,
      );
      expect((await service.getItem(first))!.baseline, 50);
      expect((await service.getItem(second))!.baseline, isNull);
      expect((await service.getItem(second))!.current, 0);
      final after =
          jsonDecode(await databaseSnapshot(db)) as Map<String, dynamic>;
      for (final table in before.keys) {
        if (table == 'points_reconciliation_operations' ||
            table == 'sqlite_sequence') {
          continue;
        }
        if (table == 'asset_items') {
          for (final rows in [before[table], after[table]]) {
            for (final row in rows as List) {
              if (row['id'] == second) {
                row.remove('current');
                row.remove('baseline');
                row.remove('updated_at');
              }
            }
          }
        }
        expect(
          after[table],
          before[table],
          reason: 'unexpected changes in $table',
        );
      }
    },
  );

  test(
    'independent: encrypted reopen retains operation and blocks replay',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'omnipass-a10-independent-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/synthetic.db');
      const key = 'independent-synthetic-key-no-keychain';
      AppDatabase open() => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (database) =>
              DatabaseEncryptionService.applyKey(database, key),
        ),
      );
      var db = open();
      var service = AssetService(db, currentUserId: () async => 'audit-A');
      final (asset, first, _) = await seed(service);
      final plan = PointsReconciliationPlan(
        operationId: 'independent-encrypted-reopen',
        preview: (await service.previewPointsReconciliation(asset))!,
        changes: [PointsReconciliationChange(itemId: first, current: 123)],
      );
      expect(
        await service.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.applied,
      );
      await db.close();
      expect(await DatabaseEncryptionService.hasPlaintextHeader(file), isFalse);
      DatabaseEncryptionService.verifyEncryptedDatabase(file, key);
      db = open();
      addTearDown(db.close);
      service = AssetService(db, currentUserId: () async => 'audit-A');
      // Later legitimate edits must not be overwritten by retrying the old plan.
      await service.rechargeItem(first, 7);
      final before = await databaseSnapshot(db);
      expect(
        await service.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.alreadyApplied,
      );
      expect((await service.getItem(first))!.current, 130);
      expect(await databaseSnapshot(db), before);
    },
  );
}
