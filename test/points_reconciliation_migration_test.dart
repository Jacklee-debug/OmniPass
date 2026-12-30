import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'support/temp_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'consumed operation persists across independent database reopening',
    () async {
      final dir = await createTestDirectory('a10-reopen-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/test.db');
      var db = AppDatabase.test(NativeDatabase(file));
      var service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 100,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
      );
      final request = PointsReconciliationPlan(
        operationId: 'persistent',
        preview: (await service.previewPointsReconciliation(id))!,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      );
      expect(
        await service.applyPointsReconciliation(request, confirmed: true),
        PointsReconciliationStatus.applied,
      );
      await db.close();
      db = AppDatabase.test(NativeDatabase(file));
      addTearDown(db.close);
      service = AssetService(db, currentUserId: () async => 'A');
      expect(
        await service.applyPointsReconciliation(request, confirmed: true),
        PointsReconciliationStatus.alreadyApplied,
      );
      expect((await service.getItem(item))!.current, 80);
      expect(
        await db.select(db.pointsReconciliationOperations).get(),
        hasLength(1),
      );
    },
  );
  test(
    'real physical v13 upgrades to v14 without modifying historical quantities',
    () async {
      final dir = await createTestDirectory('a10-v13-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/test.db');
      var db = AppDatabase.test(NativeDatabase(file));
      var service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 1200,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'intentional zero',
        current: 0,
        baseline: 0,
      );
      await db.close();
      final raw = sqlite.sqlite3.open(file.path);
      raw.execute('DROP TABLE points_reconciliation_operations');
      raw.execute('PRAGMA user_version=13');
      expect(
        raw.select(
          "SELECT name FROM sqlite_master WHERE name='points_reconciliation_operations'",
        ),
        isEmpty,
      );
      raw.close();
      db = AppDatabase.test(NativeDatabase(file));
      addTearDown(db.close);
      service = AssetService(db, currentUserId: () async => 'A');
      expect((await service.getItem(item))!.current, 0);
      expect((await service.getItem(item))!.baseline, 0);
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 1200);
      expect(await db.select(db.pointsReconciliationOperations).get(), isEmpty);
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle())
            .data
            .values
            .single,
        AppDatabase.schemaVersionValue,
      );
    },
  );
}
