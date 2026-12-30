import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

/// v10 条目类型化双值 + 变动记录两层设计锁定。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'user-a');
  });
  tearDown(() async {
    await db.close();
  });

  Future<int> createAccount() => db.insertAsset(AssetBaseCompanion(
        userId: const Value('user-a'),
        name: const Value('测试账户'),
        platformId: const Value(1),
        assetType: const Value('stored_value'),
      ));

  group('类型化双值（基准+当前）', () {
    test('快速登记：基准可空、当前值必填', () async {
      final acc = await createAccount();
      // 积分累积型：无基准（初始总量无意义），只有当前值
      await service.addItem(
          assetId: acc, itemType: 'points', name: '京东积分', current: 3000);
      final item = (await service.getItems(acc)).single;
      expect(item.baseline, isNull, reason: '累积型权益不强设基准');
      expect(item.current, 3000);
    });

    test('信用额度：总额度为基准、可用为当前', () async {
      final acc = await createAccount();
      await service.addItem(
          assetId: acc,
          itemType: 'credit',
          name: '招行信用卡',
          unit: '元',
          baseline: 30000,
          current: 21800,
          dueDay: 25);
      final item = (await service.getItems(acc)).single;
      expect(item.baseline, 30000);
      expect(item.current, 21800);
      expect(item.dueDay, 25);
    });

    test('欠款：递减语义（还款减欠、可透支为欠）', () async {
      final acc = await createAccount();
      final id = await service.addItem(
          assetId: acc,
          itemType: 'debt',
          name: '话费欠款',
          unit: '元',
          current: 200);
      await service.consumeItem(id, 50); // 欠款类型：消费=欠款减少（还了 50）
      var item = (await service.getItems(acc)).single;
      expect(item.current, 150);

      await service.rechargeItem(id, 100); // 欠款类型：充值=欠款增加
      item = (await service.getItems(acc)).single;
      expect(item.current, 250);
    });
  });

  group('变动记录两层设计', () {
    test('记录变动并联动当前值', () async {
      final acc = await createAccount();
      final id = await service.addItem(
          assetId: acc,
          itemType: 'balance',
          name: '余额',
          unit: '元',
          baseline: 1000,
          current: 1000);

      await service.recordChange(itemId: id, txType: 'recharge', amount: 500);
      await service.recordChange(itemId: id, txType: 'consume', amount: 200);

      final item = (await service.getItems(acc)).single;
      expect(item.current, 1300, reason: '1000+500-200');
      expect(item.baseline, 1000, reason: '基准不变');

      final txs = await service.getTransactions(acc);
      expect(txs, hasLength(2), reason: '变动记录可查（两层设计的追踪层）');
    });

    test('还款：欠款递减、信用恢复可用', () async {
      final acc = await createAccount();
      final debt = await service.addItem(
          assetId: acc, itemType: 'debt', name: '欠款', current: 800);
      final credit = await service.addItem(
          assetId: acc, itemType: 'credit', name: '额度', baseline: 5000, current: 4200);

      await service.recordChange(itemId: debt, txType: 'repay', amount: 800);
      await service.recordChange(itemId: credit, txType: 'repay', amount: 800);

      final items = await service.getItems(acc);
      expect(items.firstWhere((i) => i.id == debt).current, 0);
      expect(items.firstWhere((i) => i.id == credit).current, 5000,
          reason: '还款恢复信用可用额度');
    });

    test('变动防透支（欠款类型除外）', () async {
      final acc = await createAccount();
      final id = await service.addItem(
          assetId: acc, itemType: 'times', name: '肺部', current: 2);
      await expectLater(
        service.recordChange(itemId: id, txType: 'consume', amount: 5),
        throwsStateError,
      );
    });
  });
}
