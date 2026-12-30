import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'B8-02 partial expiry only adjusts a fully explained parent balance',
    () async {
      final instant = DateTime(2026, 11, 14);
      final clock = CommitAdmissionClock.mutable(
        wallMilliseconds: instant
            .subtract(const Duration(minutes: 1))
            .millisecondsSinceEpoch,
      );
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(
        db,
        currentUserId: () async => 'A',
        reconciliationClock: clock,
      );
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'synthetic points',
        initialPoints: 100,
        effectiveUntil: DateTime(2027),
      );
      final extension = (await db.getPointsExtension(id, userId: 'A'))!;
      await db.customStatement(
        'UPDATE points_batch SET original_amount=60, remaining_amount=60, expires_at=?',
        [
          instant.subtract(const Duration(days: 1)).millisecondsSinceEpoch ~/
              1000,
        ],
      );
      await db
          .into(db.pointsBatch)
          .insert(
            PointsBatchCompanion.insert(
              assetPointsId: extension.id,
              originalAmount: 40,
              remainingAmount: 40,
            ),
          );
      final itemId = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'remaining points',
        unit: '积分',
        current: 40,
      );
      expect(
        (await service.getRemainingRights(
          now: instant,
        )).single.lines.single.remaining,
        40,
      );
      Future<bool> isCandidate() async =>
          (await service.previewPointsReconciliation(id))!.isCandidate;
      expect(await isCandidate(), isTrue); // Before the batch expires.
      clock.wallMilliseconds = instant.millisecondsSinceEpoch;
      expect(await isCandidate(), isFalse);
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 100);
      expect(
        (await db.getPointsBatches(
          extension.id,
          userId: 'A',
        )).map((x) => x.status),
        everyElement('active'),
      );
      await db.customStatement('UPDATE asset_items SET current=45 WHERE id=?', [
        itemId,
      ]);
      expect(await isCandidate(), isTrue);
      await db.customStatement('UPDATE asset_items SET current=40 WHERE id=?', [
        itemId,
      ]);

      // Incomplete history or an incompatible extension unit must not erase
      // the real difference between the parent and the item.
      await db.customStatement(
        'UPDATE asset_base SET remaining_value=90 WHERE id=?',
        [id],
      );
      expect(await isCandidate(), isTrue);
      await db.customStatement(
        'UPDATE asset_base SET remaining_value=100 WHERE id=?',
        [id],
      );
      await db.customStatement(
        "UPDATE asset_points SET points_unit='星' WHERE id=?",
        [extension.id],
      );
      expect(await isCandidate(), isTrue);

      // Once already cleared, the 60 historical points must not be deducted again.
      await db.customStatement(
        "UPDATE asset_points SET points_unit='分' WHERE id=?",
        [extension.id],
      );
      await db.customStatement(
        'UPDATE asset_base SET remaining_value=40 WHERE id=?',
        [id],
      );
      await db.customStatement(
        "UPDATE points_batch SET status='expired' WHERE expires_at IS NOT NULL",
      );
      expect(await isCandidate(), isFalse);
    },
  );

  test(
    'B8-03 both restore validators reject invalid cash and accept valid legacy rows',
    () async {
      final root = await Directory.systemTemp.createTemp('omnipass-b8-audit-');
      addTearDown(() => root.delete(recursive: true));
      final path = File('${root.path}/candidate.db');
      const key = '0123456789abcdef0123456789abcdef'; // gitleaks:allow synthetic restore fixture
      AppDatabase open() => AppDatabase.test(
        NativeDatabase(
          path,
          setup: (connection) =>
              DatabaseEncryptionService.applyKey(connection, key),
        ),
      );
      final db = open();
      try {
        final service = AssetService(db, currentUserId: () async => 'A');
        final id = await service.createStoredValueAsset(
          platformId: 1,
          name: 'fixture',
        );
        await service.recharge(
          id,
          100,
          cashDirection: 'out',
          paidAmountCents: 10000,
        );
        await service.recharge(id, 1, cashDirection: 'out');
        await service.recharge(
          id,
          1,
          cashDirection: 'none',
          paidAmountCents: 0,
        );
        await service.recharge(id, 1);
        await service.recharge(
          id,
          1,
          cashDirection: 'out',
          paidAmountCents: 100,
          paidCurrency: 'USD',
          fxRateMicros: 7000000,
        );
        await db.customStatement(
          'UPDATE transaction_ledger SET paid_base_cents=NULL, fx_rate_micros=NULL '
          "WHERE paid_amount_cents=10000 OR paid_currency='USD'",
        );
      } finally {
        await db.close();
      }
      await verifyDatabaseCandidate(path, key);
      await verifyDatabaseCandidateStructure(path, key: key);
      for (final change in [
        'paid_amount_cents=-10000, paid_base_cents=-10000',
        "paid_amount_cents=10000, paid_base_cents=NULL, cash_direction='none'",
        "cash_direction='out', fx_rate_micros=1000000",
        "fx_rate_micros=1000000, paid_base_cents=9000",
      ]) {
        final writer = open();
        try {
          await writer.customStatement(
            "UPDATE transaction_ledger SET $change WHERE id=("
            "SELECT MIN(id) FROM transaction_ledger WHERE paid_amount_cents IS NOT NULL)",
          );
        } finally {
          await writer.close();
        }
        DatabaseEncryptionService.verifyEncryptedDatabase(path, key);
        for (final verify in [
          () => verifyDatabaseCandidate(path, key),
          () => verifyDatabaseCandidateStructure(path, key: key),
        ]) {
          await expectLater(
            verify(),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains('实付组合无效'),
              ),
            ),
          );
        }
      }
    },
  );

  test(
    'B8-04 time boundaries respect stored seconds on both sides of the epoch',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      await service.recharge(
        id,
        100,
        cashDirection: 'out',
        paidAmountCents: 10000,
      );
      for (final second in [
        DateTime.utc(2026, 11, 14, 2, 1),
        DateTime.utc(1969, 12, 31, 23, 59, 59),
      ]) {
        await db.customStatement(
          "UPDATE transaction_ledger SET tx_time=? WHERE cash_direction='out'",
          [second.millisecondsSinceEpoch ~/ 1000],
        );
        final inside = await service.getPaidSummary(
          from: second,
          to: second.add(const Duration(microseconds: 1)),
        );
        expect(inside.exactBaseTotalCents, BigInt.from(10000));
        final beforeLower = await service.getPaidSummary(
          from: second.add(const Duration(microseconds: 1)),
        );
        expect(beforeLower.exactBaseTotalCents, BigInt.zero);
        final afterUpper = await service.getPaidSummary(
          to: second.subtract(const Duration(microseconds: 1)),
        );
        expect(afterUpper.exactBaseTotalCents, BigInt.zero);
      }
    },
  );
}
