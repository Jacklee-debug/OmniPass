import 'dart:async';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  late int id, item;
  late PointsReconciliationPreview p;
  Future<String?> Function() resolver = () async => 'A';
  setUp(() async {
    resolver = () async => 'A';
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () => resolver());
    id = await service.createPointsAsset(
      platformId: 1,
      name: 'legacy',
      initialPoints: 100,
    );
    item = await service.addItem(
      assetId: id,
      itemType: 'points',
      unit: '分',
      name: 'zero',
      baseline: 10,
      expiresAt: DateTime(2030),
    );
    p = (await service.previewPointsReconciliation(id))!;
  });
  tearDown(() => db.close());
  PointsReconciliationPlan plan({
    String operation = 'op',
    double current = 80,
    bool baseline = false,
    double? value,
  }) => PointsReconciliationPlan(
    operationId: operation,
    preview: p,
    changes: [
      PointsReconciliationChange(
        itemId: item,
        current: current,
        confirmBaseline: baseline,
        baseline: value,
      ),
    ],
  );
  test('concurrent identical operation is consumed exactly once', () async {
    final request = plan();
    final results = await Future.wait([
      service.applyPointsReconciliation(request, confirmed: true),
      service.applyPointsReconciliation(request, confirmed: true),
    ]);
    expect(
      results.where((r) => r == PointsReconciliationStatus.applied),
      hasLength(1),
    );
    expect(
      results.where((r) => r == PointsReconciliationStatus.alreadyApplied),
      hasLength(1),
    );
    expect(
      await db.select(db.pointsReconciliationOperations).get(),
      hasLength(1),
    );
  });
  test('operation ID different plan is rejected without writes', () async {
    expect(
      await service.applyPointsReconciliation(plan(), confirmed: true),
      PointsReconciliationStatus.applied,
    );
    final before = await allRows(db);
    expect(
      await service.applyPointsReconciliation(
        plan(current: 90),
        confirmed: true,
      ),
      PointsReconciliationStatus.rejected,
    );
    expect(await allRows(db), before);
  });
  test('baseline only changes after separate confirmation', () async {
    expect(
      await service.applyPointsReconciliation(
        plan(baseline: true, value: 150),
        confirmed: true,
      ),
      PointsReconciliationStatus.applied,
    );
    expect((await service.getItem(item))!.baseline, 150);
  });
  test(
    'cancellation invalid quantities and unconfirmed baseline write nothing',
    () async {
      final before = await allRows(db);
      expect(
        await service.applyPointsReconciliation(plan(), confirmed: false),
        PointsReconciliationStatus.cancelled,
      );
      for (final request in [
        plan(current: double.nan),
        plan(current: -1),
        plan(value: 20),
      ]) {
        expect(
          await service.applyPointsReconciliation(request, confirmed: true),
          PointsReconciliationStatus.rejected,
        );
      }
      expect(await allRows(db), before);
    },
  );
  for (final kind in [
    'parent',
    'extension',
    'batch',
    'item',
    'ledger',
    'add',
    'delete',
    'move',
  ]) {
    test(
      'fresh full evidence rejects $kind changes without further writes',
      () async {
        switch (kind) {
          case 'parent':
            await db.customStatement(
              'UPDATE asset_base SET remark = ? WHERE id = ?',
              ['edited', id],
            );
          case 'extension':
            await db.customStatement(
              'UPDATE asset_points SET total_expired = 1 WHERE asset_id = ?',
              [id],
            );
          case 'batch':
            await db.customStatement('UPDATE points_batch SET source = ?', [
              'edited',
            ]);
          case 'item':
            await service.updateItem(
              item,
              const AssetItemsCompanion(name: Value('edited')),
            );
          case 'ledger':
            await service.recordChange(
              itemId: item,
              txType: 'adjust',
              amount: 0,
            );
          case 'add':
            await service.addItem(
              assetId: id,
              itemType: 'points',
              unit: '分',
              name: 'second',
            );
          case 'delete':
            await service.deleteItem(item);
          case 'move':
            final other = await service.createPointsAsset(
              platformId: 1,
              name: 'other',
            );
            await service.updateItem(
              item,
              AssetItemsCompanion(assetId: Value(other)),
            );
        }
        final before = await allRows(db);
        expect(
          await service.applyPointsReconciliation(plan(), confirmed: true),
          PointsReconciliationStatus.staleSnapshot,
        );
        expect(await allRows(db), before);
      },
    );
  }
  test(
    'operation archive failure rolls quantities and sequence back then retries',
    () async {
      await db.customStatement(
        "CREATE TRIGGER reject_a10 BEFORE INSERT ON points_reconciliation_operations BEGIN SELECT RAISE(ABORT,'synthetic'); END",
      );
      final before = await allRows(db);
      await expectLater(
        service.applyPointsReconciliation(plan(), confirmed: true),
        throwsA(anything),
      );
      expect(await allRows(db), before);
      await db.customStatement('DROP TRIGGER reject_a10');
      expect(
        await service.applyPointsReconciliation(plan(), confirmed: true),
        PointsReconciliationStatus.applied,
      );
    },
  );
  test(
    'generation changed during owner lookup rejects even same account ABA',
    () async {
      final reached = Completer<void>(), release = Completer<void>();
      resolver = () async {
        reached.complete();
        await release.future;
        return 'A';
      };
      final before = await allRows(db);
      final result = service.applyPointsReconciliation(plan(), confirmed: true);
      await reached.future;
      SessionNotificationAction.invalidate();
      release.complete();
      expect(await result, PointsReconciliationStatus.rejected);
      expect(await allRows(db), before);
    },
  );
  test(
    'generation changes at final authorization roll back writes and log',
    () async {
      final reached = Completer<void>(), release = Completer<void>();
      var count = 0;
      resolver = () async {
        if (++count == 4) {
          reached.complete();
          await release.future;
        }
        return 'A';
      };
      final before = await allRows(db);
      final result = service.applyPointsReconciliation(plan(), confirmed: true);
      await reached.future;
      SessionNotificationAction.invalidate();
      release.complete();
      expect(await result, PointsReconciliationStatus.rejected);
      expect(await allRows(db), before);
    },
  );
  test('foreign owner cannot preview or confirm account evidence', () async {
    resolver = () async => 'B';
    final before = await allRows(db);
    expect(await service.previewPointsReconciliation(id), isNull);
    expect(
      await service.applyPointsReconciliation(plan(), confirmed: true),
      PointsReconciliationStatus.rejected,
    );
    expect(await allRows(db), before);
  });
  test(
    'no items and miles-only are non-candidates and never rebuild',
    () async {
      await service.deleteItem(item);
      expect(
        (await service.previewPointsReconciliation(id))!.isCandidate,
        isFalse,
      );
      await service.addItem(
        assetId: id,
        itemType: 'miles',
        name: 'miles',
        current: 5,
      );
      final before = await allRows(db);
      final preview = (await service.previewPointsReconciliation(id))!;
      expect(preview.isCandidate, isFalse);
      expect(await allRows(db), before);
    },
  );
  test(
    'operation stays consumed after item move delete and parent soft deletion',
    () async {
      final request = plan();
      await service.applyPointsReconciliation(request, confirmed: true);
      final other = await service.createPointsAsset(
        platformId: 1,
        name: 'other',
      );
      await service.updateItem(
        item,
        AssetItemsCompanion(assetId: Value(other)),
      );
      await service.deleteItem(item);
      await service.deleteAsset(id);
      expect(
        await service.applyPointsReconciliation(request, confirmed: true),
        PointsReconciliationStatus.alreadyApplied,
      );
      expect(await service.exportToJson(), contains('op'));
    },
  );
}
