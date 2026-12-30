import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('权益条目（v10 双值语义）', () {
    late AppDatabase db;
    late AssetService service;
    String currentUserId = 'user-a';

    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => currentUserId);
      currentUserId = 'user-a';
    });
    tearDown(() async {
      await db.close();
    });

    Future<int> createAsset() => db.insertAsset(AssetBaseCompanion(
          userId: const Value('user-a'),
          name: const Value('端艾堂'),
          platformId: const Value(1),
          assetType: const Value('stored_value'),
        ));

    test('端艾堂场景：1 权益 5 条目（余额+次数）', () async {
      final assetId = await createAsset();
      await service.addItem(
          assetId: assetId, itemType: 'balance', name: '余额', unit: '元', baseline: 5000, current: 5000);
      for (final part in ['肺部', '肝胆', '肠胃']) {
        await service.addItem(
            assetId: assetId, itemType: 'times', name: part, unit: '次', baseline: 12, current: 12);
      }
      await service.addItem(
          assetId: assetId,
          itemType: 'membership',
          name: '黄金会员',
          unit: '期',
          baseline: 1, current: 1,
          expiresAt: DateTime(2027, 1));

      final items = await service.getItems(assetId);
      expect(items, hasLength(5));
      expect(items.where((i) => i.itemType == 'times'), hasLength(3));
    });

    test('消费扣减与超额度拒绝', () async {
      final assetId = await createAsset();
      final id = await service.addItem(
          assetId: assetId, itemType: 'times', name: '肺部', unit: '次', baseline: 12, current: 12);

      await service.consumeItem(id, 1);
      var item = (await service.getItems(assetId)).single;
      expect(item.current, 11, reason: '消费后当前值=12-1');

      // 超额度拒绝
      await expectLater(service.consumeItem(id, 99), throwsStateError);
      // 非法量拒绝
      await expectLater(service.consumeItem(id, 0), throwsArgumentError);
    });

    test('充值加总额度', () async {
      final assetId = await createAsset();
      final id = await service.addItem(
          assetId: assetId, itemType: 'balance', name: '余额', unit: '元', baseline: 100, current: 100);
      await service.rechargeItem(id, 500);
      final item = (await service.getItems(assetId)).single;
      expect(item.current, 600, reason: '充值后当前值=100+500');
    });

    test('条目归属校验：跨账户权益拒绝', () async {
      final assetId = await createAsset();
      currentUserId = 'user-b';
      await expectLater(
        service.addItem(
            assetId: assetId, itemType: 'times', name: 'x', baseline: 1, current: 1),
        throwsStateError,
      );
    });

    test('删除条目', () async {
      final assetId = await createAsset();
      final id = await service.addItem(
          assetId: assetId, itemType: 'times', name: '临时', baseline: 1, current: 1);
      await service.deleteItem(id);
      expect(await service.getItems(assetId), isEmpty);
    });
  });
}
