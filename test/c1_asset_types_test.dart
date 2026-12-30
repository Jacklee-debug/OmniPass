// C-1：信用卡 / 里程 / 欠款拥有独立资产类型，不再借 points 表达。
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/asset_types.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;
  var owner = 'c1-owner';

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => owner);
    owner = 'c1-owner';
  });
  tearDown(() => db.close());

  test('信用卡是 credit 资产：额度不进入余额合计', () async {
    final id = await service.createCreditAsset(
      platformId: 1,
      name: '招行信用卡',
      creditLimit: 20000,
    );
    await service.addItem(
      assetId: id,
      itemType: 'credit',
      name: '可用额度',
      unit: '元',
      baseline: 20000,
      current: 18000,
    );

    final asset = (await db.getAssetById(id, userId: owner))!;
    expect(asset.assetType, 'credit');
    expect(asset.valueUnit, '元');
    // 额度由条目承载，主表不重复计一份
    expect(asset.totalValue, 0);

    final stats = await service.getStatistics();
    expect((stats['typeCount'] as Map)['credit'], 1);
    expect((stats['typeCount'] as Map)['points'], 0);
    expect(
      (stats['currentByTypeAndUnit'] as Map)['credit'],
      {'元': 18000.0},
    );
    // 信用额度不是资产，不能并入余额合计
    expect(
      ((stats['valueByUnit'] as Map)['元'] as double?) ?? 0,
      0,
    );
  });

  test('里程是 mileage 资产，单位为里程', () async {
    final id = await service.createMileageAsset(
      platformId: 1,
      name: '国航里程',
      initialMiles: 12000,
    );
    await service.addItem(
      assetId: id,
      itemType: 'mileage',
      name: '里程余额',
      unit: '里程',
      baseline: 12000,
      current: 12000,
    );

    final asset = (await db.getAssetById(id, userId: owner))!;
    expect(asset.assetType, 'mileage');
    expect(asset.valueUnit, '里程');

    final stats = await service.getStatistics();
    expect((stats['typeCount'] as Map)['mileage'], 1);
    expect((stats['currentByTypeAndUnit'] as Map)['mileage'], {
      '里程': 12000.0,
    });
  });

  test('欠款是 debt 资产，且不计入正余额', () async {
    final id = await service.createDebtAsset(
      platformId: 1,
      name: '花呗待还',
      owedAmount: 800,
    );
    await service.addItem(
      assetId: id,
      itemType: 'debt',
      name: '待还金额',
      unit: '元',
      baseline: 800,
      current: 800,
    );

    final asset = (await db.getAssetById(id, userId: owner))!;
    expect(asset.assetType, 'debt');

    final stats = await service.getStatistics();
    expect((stats['typeCount'] as Map)['debt'], 1);
    expect(
      ((stats['valueByUnit'] as Map)['元'] as double?) ?? 0,
      0,
      reason: '欠款是负债，不能当作可用余额',
    );
  });

  test('三种新类型都支持 operationId 幂等', () async {
    final a = await service.createCreditAsset(
      platformId: 1,
      name: '卡A',
      operationId: 'c1-credit-1',
    );
    final a2 = await service.createCreditAsset(
      platformId: 1,
      name: '卡A',
      operationId: 'c1-credit-1',
    );
    expect(a2, a);

    final b = await service.createMileageAsset(
      platformId: 1,
      name: '里程A',
      operationId: 'c1-mile-1',
    );
    final b2 = await service.createMileageAsset(
      platformId: 1,
      name: '里程A',
      operationId: 'c1-mile-1',
    );
    expect(b2, b);

    expect(await db.getAllAssets(userId: owner), hasLength(2));
  });

  test('新资产类型能导出再导入（白名单放行）', () async {
    await service.createCreditAsset(platformId: 1, name: '信用卡X');
    await service.createMileageAsset(platformId: 1, name: '里程X');
    await service.createDebtAsset(platformId: 1, name: '欠款X');

    final exported = await service.exportToJson();
    owner = 'c1-owner-b';
    final count = await service.importFromJson(exported);

    expect(count, 3);
    final types = (await db.getAllAssets(userId: owner))
        .map((a) => a.assetType)
        .toSet();
    expect(types, {'credit', 'mileage', 'debt'});
  });

  group('条目类型 → 资产类型推断', () {
    test('信用卡条目优先，哪怕同时有余额条目', () {
      expect(derivedAssetTypeForItems(['credit', 'balance']), 'credit');
    });

    test('里程条目 → mileage', () {
      expect(derivedAssetTypeForItems(['mileage']), 'mileage');
    });

    test('只有欠款 → debt；欠款加余额不算纯欠款', () {
      expect(derivedAssetTypeForItems(['debt']), 'debt');
      expect(derivedAssetTypeForItems(['debt', 'balance']), isNull);
    });

    test('普通条目交给分类决定', () {
      expect(derivedAssetTypeForItems(['balance']), isNull);
      expect(derivedAssetTypeForItems(['times', 'points']), isNull);
      expect(derivedAssetTypeForItems(const []), isNull);
    });

    test('新的类型都在白名单里，且额度/负债被标记为非资产价值', () {
      expect(AssetTypes.all, containsAll(['credit', 'mileage', 'debt']));
      expect(AssetTypes.isNonAssetValue('credit'), isTrue);
      expect(AssetTypes.isNonAssetValue('debt'), isTrue);
      expect(AssetTypes.isNonAssetValue('stored_value'), isFalse);
    });

    test('中文标签', () {
      expect(assetTypeLabel('credit'), '信用卡');
      expect(assetTypeLabel('mileage'), '里程');
      expect(assetTypeLabel('debt'), '欠款');
      expect(assetTypeLabel('points'), '积分');
    });
  });

  group('旧数据改判', () {
    test('points 资产里只有信用卡条目 → 改判为 credit，且可重复执行', () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: '老信用卡',
        categoryId: 'finance',
        initialPoints: 0,
      );
      await service.addItem(
        assetId: id,
        itemType: 'credit',
        name: '额度',
        unit: '元',
        baseline: 20000,
        current: 20000,
      );

      final changed = await service.reclassifyLegacyAssetTypes();
      expect(changed, hasLength(1));
      expect(changed.single.from, 'points');
      expect(changed.single.to, 'credit');
      expect((await db.getAssetById(id, userId: owner))!.assetType, 'credit');

      expect(await service.reclassifyLegacyAssetTypes(), isEmpty);
    });

    test('dryRun 只报告不落库', () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: '老里程卡',
        initialPoints: 0,
      );
      await service.addItem(
        assetId: id,
        itemType: 'mileage',
        name: '里程',
        unit: '里程',
        current: 5000,
      );

      final planned = await service.reclassifyLegacyAssetTypes(dryRun: true);
      expect(planned.single.to, 'mileage');
      expect((await db.getAssetById(id, userId: owner))!.assetType, 'points');
    });

    test('储值资产即便含里程条目也不改判', () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: '储值+里程',
        initialBalance: 10,
      );
      await service.addItem(
        assetId: id,
        itemType: 'mileage',
        name: '里程',
        unit: '里程',
        current: 100,
      );

      expect(await service.reclassifyLegacyAssetTypes(), isEmpty);
      expect(
        (await db.getAssetById(id, userId: owner))!.assetType,
        'stored_value',
      );
    });
  });
}
