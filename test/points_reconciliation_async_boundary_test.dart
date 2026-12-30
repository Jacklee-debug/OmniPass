import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'A10 expiry crossing during final asynchronous authorization rolls back',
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
      var reads = 0;
      var hold = false;
      final reached = Completer<void>(), release = Completer<void>();
      final service = AssetService(
        db,
        reconciliationClock: now,
        currentUserId: () async {
          if (hold && ++reads == 3) {
            reached.complete();
            await release.future;
          }
          return 'A';
        },
      );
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
        expiresAt: DateTime(2030, 1, 1),
      );
      final p = (await service.previewPointsReconciliation(id))!;
      final before = await allRows(db);
      hold = true;
      final future = service.applyPointsReconciliation(
        PointsReconciliationPlan(
          operationId: 'expiry-await',
          preview: p,
          changes: [PointsReconciliationChange(itemId: item, current: 80)],
        ),
        confirmed: true,
      );
      await reached.future;
      now.wallMilliseconds = DateTime(2030, 1, 2).millisecondsSinceEpoch;
      release.complete();
      expect(await future, PointsReconciliationStatus.staleSnapshot);
      expect(await allRows(db), before);
    },
  );
}
