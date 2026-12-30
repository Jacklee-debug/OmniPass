import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('DATA-14 explicit foreign owner cannot read or mutate private graph', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    try {
      final a = await db.insertAsset(AssetBaseCompanion(userId: const Value('A'), name: const Value('private-A'), platformId: const Value(1), assetType: const Value('points')));
      final b = await db.insertAsset(AssetBaseCompanion(userId: const Value('B'), name: const Value('private-B'), platformId: const Value(1), assetType: const Value('points')));
      final extension = await db.insertPointsExtension(AssetPointsCompanion(assetId: Value(a)), userId: 'A');
      final batch = await db.insertPointsBatch(PointsBatchCompanion(assetPointsId: Value(extension), originalAmount: const Value(100), remainingAmount: const Value(100)), userId: 'A');
      final bExtension = await db.insertPointsExtension(AssetPointsCompanion(assetId: Value(b)), userId: 'B');
      final item = await db.insertItem(AssetItemsCompanion.insert(userId: 'B', assetId: b, itemType: 'points', name: 'B-item'));
      expect(await db.getPointsExtension(a, userId: 'B'), isNull);
      expect(await db.getPointsBatches(extension, userId: 'B'), isEmpty);
      await expectLater(db.insertPointsExtension(AssetPointsCompanion(assetId: Value(a)), userId: 'B'), throwsStateError);
      await expectLater(db.insertPointsBatch(PointsBatchCompanion(assetPointsId: Value(extension), originalAmount: const Value(1), remainingAmount: const Value(1)), userId: 'B'), throwsStateError);
      await expectLater(db.updatePointsBatch(PointsBatchCompanion(id: Value(batch), remainingAmount: const Value(0)), userId: 'B'), throwsStateError);
      await expectLater(db.updatePointsBatch(PointsBatchCompanion(id: Value(batch), assetPointsId: Value(bExtension)), userId: 'A'), throwsStateError);
      await expectLater(db.deductPointsBatch(batch, remaining: 0, status: 'consumed', userId: 'B'), throwsStateError);
      await expectLater(db.expirePointsBatch(batch, userId: 'B'), throwsStateError);
      await expectLater(db.addPointsExpired(extension, 100, userId: 'B'), throwsStateError);
      await expectLater(db.insertStoredValueExtension(AssetStoredValueCompanion(assetId: Value(a)), userId: 'B'), throwsStateError);
      await expectLater(db.insertSubscriptionExtension(AssetSubscriptionCompanion(assetId: Value(a)), userId: 'B'), throwsStateError);
      await expectLater(db.insertTransaction(TransactionLedgerCompanion(assetId: Value(a), txType: const Value('adjust'), txDirection: const Value('in'), txAmount: const Value(1)), userId: 'B'), throwsStateError);
      await expectLater(db.insertTransaction(TransactionLedgerCompanion(assetId: Value(a), itemId: Value(item), txType: const Value('adjust'), txDirection: const Value('in'), txAmount: const Value(1)), userId: 'A'), throwsStateError);
      expect((await db.getPointsBatches(extension, userId: 'A')).single.remainingAmount, 100);
      expect((await db.getPointsExtension(a, userId: 'A'))!.totalExpired, 0);
      expect(await db.select(db.transactionLedger).get(), isEmpty);
      await db.deductPointsBatch(batch, remaining: 90, status: 'active', userId: 'A');
      await db.addPointsExpired(extension, 10, userId: 'A');
      await db.insertTransaction(TransactionLedgerCompanion(assetId: Value(a), txType: const Value('adjust'), txDirection: const Value('in'), txAmount: const Value(1)), userId: 'A');
      expect((await db.getPointsBatches(extension, userId: 'A')).single.remainingAmount, 90);
      expect((await db.getPointsExtension(a, userId: 'A'))!.totalExpired, 10);
      expect(await db.getTransactionsByAsset(a, userId: 'A'), hasLength(1));
    } finally { await db.close(); }
  });
  test('DATA-14 unscoped extension batch and ledger APIs fail closed', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    try {
      final id = await db.insertAsset(AssetBaseCompanion(userId: const Value('A'), name: const Value('private'), platformId: const Value(1), assetType: const Value('points')));
      final extension = await db.into(db.assetPoints).insert(AssetPointsCompanion(assetId: Value(id)));
      await db.into(db.pointsBatch).insert(PointsBatchCompanion(assetPointsId: Value(extension), originalAmount: const Value(100), remainingAmount: const Value(100)));
      await expectLater(db.getPointsExtension(id), throwsStateError);
      await expectLater(db.getPointsBatches(extension), throwsStateError);
      await expectLater(db.insertTransaction(TransactionLedgerCompanion(assetId: Value(id), txType: const Value('adjust'), txDirection: const Value('in'), txAmount: const Value(999))), throwsStateError);
      expect(await db.select(db.transactionLedger).get(), isEmpty);
    } finally { await db.close(); }
  });
}
