import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_service.dart';

import 'support/temp_workspace.dart';

String _canonical(Object? value) {
  Object? sorted(Object? input) {
    if (input is Map) {
      final keys = input.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: sorted(input[key])};
    }
    if (input is List) return input.map(sorted).toList();
    return input;
  }

  return jsonEncode(sorted(value));
}

Future<void> _archive(AssetService service, String operationId) async {
  final id = await service.createPointsAsset(
    platformId: 1,
    name: operationId,
    initialPoints: 100,
  );
  final item = await service.addItem(
    assetId: id,
    itemType: 'points',
    unit: '分',
    name: 'zero',
  );
  final preview = (await service.previewPointsReconciliation(id))!;
  final result = await service.applyPointsReconciliation(
    PointsReconciliationPlan(
      operationId: operationId,
      preview: preview,
      changes: [PointsReconciliationChange(itemId: item, current: 80)],
    ),
    confirmed: true,
  );
  expect(result, PointsReconciliationStatus.applied);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'opt-in cleanup preserves source facts and migrates a sanitized copy',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final root = await createTestDirectory('legacy-transfer-cleanup-');
      addTearDown(() => root.delete(recursive: true));
      AssetService owner(String id) =>
          AssetService(db, currentUserId: () async => id);
      final source = owner('source');
      final value = await source.createStoredValueAsset(
        platformId: 1,
        name: 'value',
      );
      await source.recharge(
        value,
        10,
        paidAmountCents: 100,
        paidCurrency: 'USD',
        cashDirection: 'out',
        fxRateMicros: 7250000,
      );
      await source.recharge(
        value,
        20,
        paidAmountCents: 200,
        cashDirection: 'out',
      );
      await source.recharge(
        value,
        30,
        paidAmountCents: 300,
        cashDirection: 'out',
      );
      final payments = await source.getTransactions(value);
      final ids = {
        for (final payment in payments) payment.txAmount: payment.id,
      };
      await db.customStatement(
        'UPDATE transaction_ledger SET paid_base_cents = ? WHERE id = ?',
        [5000000000000000000, ids[10]],
      );
      await db.customStatement(
        'UPDATE transaction_ledger SET paid_amount_cents = -200 WHERE id = ?',
        [ids[20]],
      );
      await source.createSubscriptionAsset(
        platformId: 1,
        name: 'subscription',
        actualPrice: 20,
        agreedPriceCents: 2000,
      );
      await db.customStatement(
        'UPDATE asset_subscription SET agreed_price_cents = -1',
      );
      await _archive(source, 'portable-receipt');
      await _archive(source, 'oversized-receipt');
      await _archive(source, 'legacy-money-receipt');
      final sourceReceipts = await db
          .select(db.pointsReconciliationOperations)
          .get();
      final template =
          (await db
                  .customSelect(
                    'SELECT * FROM transaction_ledger WHERE id = ?',
                    variables: [
                      // The row has a valid original USD payment and a legacy oversized conversion.
                      // Copy only into the frozen archive fixture, never into another live asset.
                      Variable.withInt(ids[10]!),
                    ],
                  )
                  .get())
              .single
              .data;
      for (final operation in sourceReceipts.where(
        (r) => r.operationId != 'portable-receipt',
      )) {
        final evidence =
            jsonDecode(operation.evidenceJson) as Map<String, dynamic>;
        final parent = (evidence['parent'] as List).single as Map;
        final ledger = evidence['ledger'] as List;
        if (operation.operationId == 'oversized-receipt') {
          for (var i = 0; i < 13; i++) {
            ledger.add({
              ...template,
              'id': 10000 + i,
              'asset_id': parent['id'],
              'item_id': null,
              'paid_base_cents': 725,
              'remark': 'x' * 700000,
            });
          }
        } else {
          ledger.add({
            ...template,
            'id': 10000,
            'asset_id': parent['id'],
            'item_id': null,
          });
        }
        final evidenceText = _canonical(evidence);
        final plan = jsonDecode(operation.planJson) as Map<String, dynamic>;
        plan['digest'] = sha256.convert(utf8.encode(evidenceText)).toString();
        await db.customStatement(
          'UPDATE points_reconciliation_operations SET evidence_json=?, plan_json=? WHERE id=?',
          [evidenceText, _canonical(plan), operation.id],
        );
      }
      final ownerB = owner('other');
      final other = await ownerB.createStoredValueAsset(
        platformId: 1,
        name: 'other',
      );
      await ownerB.recharge(
        other,
        5,
        paidAmountCents: 500,
        cashDirection: 'out',
      );

      await expectLater(source.exportToJson(), throwsFormatException);
      await expectLater(
        source.exportToFile(stagingRoot: root),
        throwsFormatException,
      );
      final adapter = SettingsTransferAdapter(
        assetService: source,
        stagingRoot: () async => root,
        saveLocation: (name) async => '${root.path}/$name',
      );
      final artifact = (await adapter.exportToUserFile(
        'clean.json',
        cleanLegacy: true,
      ))!;
      expect(artifact.cleanupCounts, (payments: 2, prices: 1, archives: 2));

      Future<void> verifyCopy(String ownerId) async {
        final assets = await db.getAllAssets(userId: ownerId);
        expect(assets, hasLength(5));
        final transferred = await owner(
          ownerId,
        ).getTransactions(assets.singleWhere((a) => a.name == 'value').id);
        final byQuantity = {for (final row in transferred) row.txAmount: row};
        expect(byQuantity[10]!.paidAmountCents, 100);
        expect(byQuantity[10]!.paidCurrency, 'USD');
        expect(byQuantity[10]!.paidBaseCents, isNull);
        expect(byQuantity[10]!.fxRateMicros, isNull);
        expect(byQuantity[20]!.paidAmountCents, isNull);
        expect(byQuantity[20]!.paidCurrency, isNull);
        expect(byQuantity[20]!.cashDirection, 'out');
        expect(byQuantity[30]!.paidAmountCents, 300);
        final subId = assets.singleWhere((a) => a.name == 'subscription').id;
        final sub = await (db.select(
          db.assetSubscription,
        )..where((row) => row.assetId.equals(subId))).getSingle();
        expect(sub.agreedPriceCents, isNull);
        expect(sub.actualPrice, 20);
        final receipts = await (db.select(
          db.pointsReconciliationOperations,
        )..where((row) => row.userId.equals(ownerId))).get();
        expect(receipts.map((r) => r.operationId), ['portable-receipt']);
        for (final name in [
          'portable-receipt',
          'oversized-receipt',
          'legacy-money-receipt',
        ]) {
          final asset = assets.singleWhere((a) => a.name == name);
          expect((await owner(ownerId).getItems(asset.id)).single.current, 80);
        }
      }

      expect(
        (await owner('file-target').importFromJsonStream(
          File(artifact.path).openRead(),
          stagingRoot: root,
        )).assetCount,
        5,
      );
      await verifyCopy('file-target');

      final wire = await source.exportToJson(cleanLegacy: true);
      expect(await owner('string-target').importFromJson(wire), 5);
      await verifyCopy('string-target');

      final unchanged = {
        for (final row in await source.getTransactions(value))
          row.txAmount: row,
      };
      expect(unchanged[10]!.paidBaseCents, 5000000000000000000);
      expect(unchanged[20]!.paidAmountCents, -200);
      expect((await ownerB.getTransactions(other)).single.paidAmountCents, 500);
      final receipts = await (db.select(
        db.pointsReconciliationOperations,
      )..where((row) => row.userId.equals('source'))).get();
      expect(
        receipts.map((r) => r.operationId),
        unorderedEquals([
          'portable-receipt',
          'oversized-receipt',
          'legacy-money-receipt',
        ]),
      );
      expect(
        receipts
            .singleWhere((r) => r.operationId == 'oversized-receipt')
            .evidenceJson
            .length,
        greaterThan(8 * 1024 * 1024),
      );
    },
  );

  test(
    'cleanup fails closed on a bounded archive with an invalid digest',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final root = await createTestDirectory('invalid-archive-cleanup-');
      addTearDown(() => root.delete(recursive: true));
      final service = AssetService(db, currentUserId: () async => 'source');
      await _archive(service, 'invalid-digest');
      await db.customStatement(
        "UPDATE points_reconciliation_operations SET plan_json = '{}'",
      );
      await expectLater(
        service.exportToJson(cleanLegacy: true),
        throwsFormatException,
      );
      await expectLater(
        service.exportToFile(stagingRoot: root, cleanLegacy: true),
        throwsFormatException,
      );
      expect(await root.list().toList(), isEmpty);
      expect(
        (await db.select(db.pointsReconciliationOperations).get())
            .single
            .planJson,
        '{}',
      );
    },
  );
}
