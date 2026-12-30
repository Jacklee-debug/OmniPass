import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'A10 full JSON preserves detached operations under destination owner',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'A');
      final id = await a.createPointsAsset(
        platformId: 1,
        name: 'source',
        initialPoints: 100,
      );
      final item = await a.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
      );
      final preview = (await a.previewPointsReconciliation(id))!;
      final plan = PointsReconciliationPlan(
        operationId: 'portable',
        preview: preview,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      );
      expect(
        await a.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.applied,
      );
      await a.deleteItem(item);
      final doc = jsonDecode(await a.exportToJson()) as Map<String, dynamic>;
      expect(doc['tables']['points_reconciliation_operations'], hasLength(1));
      final b = AssetService(db, currentUserId: () async => 'B');
      await db.customStatement(
        "CREATE TRIGGER a10_late_import_failure BEFORE INSERT ON points_reconciliation_operations WHEN NEW.user_id = 'B' BEGIN SELECT RAISE(ABORT,'synthetic'); END",
      );
      final beforeFailure = await allRows(db);
      await expectLater(b.importFromJson(jsonEncode(doc)), throwsA(anything));
      expect(await allRows(db), beforeFailure);
      await db.customStatement('DROP TRIGGER a10_late_import_failure');
      expect(await b.importFromJson(jsonEncode(doc)), 1);
      final rows = await db
          .customSelect(
            "SELECT * FROM points_reconciliation_operations WHERE user_id = 'B'",
          )
          .get();
      expect(rows, hasLength(1));
      expect(rows.single.data['evidence_json'], isNot(contains('"owner":"A"')));
      expect(
        await a.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.alreadyApplied,
      );
      expect(await b.exportToJson(), contains('portable'));
      final beforeDuplicate = await allRows(db);
      expect(await b.importFromJson(jsonEncode(doc)), 1);
      expect(await allRows(db), beforeDuplicate);
      await db.clearUserData('A');
      expect(
        (await db.select(db.pointsReconciliationOperations).get())
            .single
            .userId,
        'B',
      );
    },
  );
  test(
    'A10 account cleanup removes detached operation records even without assets',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'A');
      final id = await a.createPointsAsset(
        platformId: 1,
        name: 'source',
        initialPoints: 100,
      );
      final item = await a.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
      );
      final preview = (await a.previewPointsReconciliation(id))!;
      await a.applyPointsReconciliation(
        PointsReconciliationPlan(
          operationId: 'cleanup',
          preview: preview,
          changes: [PointsReconciliationChange(itemId: item, current: 80)],
        ),
        confirmed: true,
      );
      await db.customStatement("DELETE FROM asset_base WHERE user_id = 'A'");
      await db.clearUserData('A');
      expect(await db.select(db.pointsReconciliationOperations).get(), isEmpty);
    },
  );
}
