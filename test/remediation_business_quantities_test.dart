import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() { db = AppDatabase.test(NativeDatabase.memory()); service = AssetService(db, currentUserId: () async => 'A'); });
  tearDown(() => db.close());
  test('DATA-03 form validator rejects nonfinite numeric text', () {
    for (final value in ['Infinity', '-Infinity', 'NaN']) {
      expect(service.validateAssetInput(platformId: '1', assetName: 'valid', balance: value, categoryId: 'daily'), isNotNull);
    }
  });
  test('DATA-04 late ledger SQL fault rolls back complete legacy change', () async {
    final id = await service.createStoredValueAsset(platformId: 1, name: 'legacy', initialBalance: 100);
    await db.customStatement("CREATE TRIGGER reject_business_ledger BEFORE INSERT ON transaction_ledger BEGIN SELECT RAISE(ABORT, 'synthetic ledger failure'); END");
    await expectLater(service.consume(id, 10), throwsA(anything));
    expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 100);
    expect(await db.getTransactionsByAsset(id, userId: 'A'), isEmpty);
  });
  test('DATA-05 simultaneous legacy consumes conserve quantities and ledger', () async {
    final id = await service.createStoredValueAsset(platformId: 1, name: 'concurrent', initialBalance: 100);
    await Future.wait([service.consume(id, 10), service.consume(id, 20)]);
    final row = (await db.getAssetById(id, userId: 'A'))!;
    expect(row.remainingValue, 70); expect(row.usedValue, 30);
    final entries = await db.getTransactionsByAsset(id, userId: 'A');
    expect(entries, hasLength(2)); expect(entries.map((t) => t.txAmount), unorderedEquals([10, 20]));
  });
  for (final kind in ['points', 'stored_value']) {
    test('DATA-03 $kind addition arithmetic overflow rejects without writes', () async {
      final id = kind == 'points'
          ? await service.createPointsAsset(platformId: 1, name: 'overflow')
          : await service.createStoredValueAsset(platformId: 1, name: 'overflow');
      // Simulate quantities written before the upper bound was enforced.
      await db.customStatement(
        'UPDATE asset_base SET total_value=?, remaining_value=? WHERE id=?',
        [double.maxFinite, double.maxFinite, id],
      );
      await expectLater(kind == 'points' ? service.earnPoints(id, double.maxFinite) : service.recharge(id, double.maxFinite), throwsArgumentError);
      expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, double.maxFinite);
      expect(await db.getTransactionsByAsset(id, userId: 'A'), isEmpty);
    });
  }
  for (final operation in ['consume', 'recharge', 'earn', 'redeem']) {
    test('DATA-03 $operation rejects nonpositive and nonfinite amounts without writes', () async {
      final id = await service.createPointsAsset(platformId: 1, name: 'legacy', initialPoints: 100);
      Future<void> change(double n) => switch(operation) {
        'consume' => service.consume(id, n), 'recharge' => service.recharge(id, n),
        'earn' => service.earnPoints(id, n), _ => service.redeemPoints(id, n),
      };
      for (final value in [0.0, -20.0, double.infinity, double.negativeInfinity, double.nan]) {
        await expectLater(change(value), throwsArgumentError);
        expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 100);
        expect(await db.getTransactionsByAsset(id, userId: 'A'), isEmpty);
      }
    });
  }
}
