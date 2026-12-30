import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'A10 read-only conflict preview preserves intentional zero and all evidence',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 1200,
      );
      await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'intentional zero',
        current: 0,
        baseline: 0,
      );
      final before = await service.exportToJson();
      final preview = await service.previewPointsReconciliation(id);
      expect(preview, isNotNull);
      expect(preview!.items.single.current, 0);
      expect(preview.isCandidate, isTrue);
      expect(preview.evidenceJson, contains('1200'));
      expect(await service.exportToJson(), before);
    },
  );
  test(
    'A10 explicit absolute current persists once without changing baseline or legacy data',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 1200,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
        current: 0,
        baseline: 50,
      );
      final preview = (await service.previewPointsReconciliation(id))!;
      final plan = PointsReconciliationPlan(
        operationId: 'op-1',
        preview: preview,
        changes: [PointsReconciliationChange(itemId: item, current: 700)],
      );
      expect(
        await service.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.applied,
      );
      expect((await service.getItem(item))!.current, 700);
      expect((await service.getItem(item))!.baseline, 50);
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 1200);
      expect(await service.getTransactions(id), isEmpty);
      expect(
        await service.applyPointsReconciliation(plan, confirmed: true),
        PointsReconciliationStatus.alreadyApplied,
      );
      expect((await service.getItem(item))!.current, 700);
      final rows = await db
          .customSelect('SELECT * FROM points_reconciliation_operations')
          .get();
      expect(rows, hasLength(1));
    },
  );
  test(
    'A10 exact expiry day-end crossing makes confirmation stale with zero writes',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final now = CommitAdmissionClock.mutable(
        wallMilliseconds: DateTime(
          2030,
          1,
          1,
          23,
          59,
          59,
        ).millisecondsSinceEpoch,
      );
      final service = AssetService(
        db,
        currentUserId: () async => 'A',
        reconciliationClock: now,
      );
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 1200,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
        current: 0,
        expiresAt: DateTime(2030, 1, 1),
      );
      final preview = (await service.previewPointsReconciliation(id))!;
      final before = await service.exportToJson();
      now.wallMilliseconds = DateTime(2030, 1, 2).millisecondsSinceEpoch;
      expect(
        await service.applyPointsReconciliation(
          PointsReconciliationPlan(
            operationId: 'expiry',
            preview: preview,
            changes: [PointsReconciliationChange(itemId: item, current: 7)],
          ),
          confirmed: true,
        ),
        PointsReconciliationStatus.staleSnapshot,
      );
      expect(await service.exportToJson(), before);
    },
  );
}
