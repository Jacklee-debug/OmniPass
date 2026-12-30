import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';

void main() {
  late AppDatabase db;
  late AssetService service;

  setUp(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'test-user');
  });

  tearDown(() async {
    await db.close();
  });

  group('数据库测试', () {
    test('数据库初始化', () async {
      final categories = await db.getAllPlatformCategories('test');
      expect(categories.length, 54);
    });

    test('平台分类数据', () async {
      final categories = await db.getAllPlatformCategories('test');
      // 清单锁死：种子顺序即 catalogMerchantTypes 顺序。
      expect(categories.first.name, '航空公司');
      expect(categories.last.name, '其他');
    });

    test('商户数据', () async {
      final merchants = await db.getAllMerchants('test');
      expect(merchants.length, greaterThanOrEqualTo(49));
    });
  });

  group('权益服务测试', () {
    test('创建积分权益', () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: '招商银行积分',
        initialPoints: 10000,
        pointsUnit: '积分',
        remark: '测试权益',
      );
      expect(id, greaterThan(0));

      final detail = await service.getAssetDetail(id);
      expect(detail, isNotNull);
      expect(detail!.asset.remainingValue, 10000);
    });

    test('积分入账', () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: '招商银行积分',
        initialPoints: 10000,
        pointsUnit: '积分',
      );

      await service.earnPoints(id, 5000, description: '新获取');
      final detail = await service.getAssetDetail(id);
      expect(detail!.asset.remainingValue, 15000);
    });

    test('积分消费', () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: '招商银行积分',
        initialPoints: 10000,
        pointsUnit: '积分',
      );

      await service.redeemPoints(id, 3000, description: '兑换机票');
      final detail = await service.getAssetDetail(id);
      expect(detail!.asset.remainingValue, 7000);
    });

    test('创建预存卡权益', () async {
      final id = await service.createStoredValueAsset(
        platformId: 2,
        name: '星巴克储值卡',
        initialBalance: 500,
      );
      expect(id, greaterThan(0));

      final detail = await service.getAssetDetail(id);
      expect(detail!.asset.remainingValue, 500);
    });

    test('创建订阅权益', () async {
      final id = await service.createSubscriptionAsset(
        platformId: 3,
        name: 'Netflix Premium',
        billingCycle: 'monthly',
        actualPrice: 30,
        autoRenew: true,
      );
      expect(id, greaterThan(0));

      final detail = await service.getAssetDetail(id);
      expect(detail!.asset.assetType, 'subscription');
    });

    test('删除权益', () async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: '测试积分',
        initialPoints: 10000,
        pointsUnit: '积分',
      );

      await service.deleteAsset(id);
      final detail = await service.getAssetDetail(id);
      expect(detail, isNull);
    });

    test('重复检测', () async {
      await service.createPointsAsset(
        platformId: 1,
        name: '招商银行积分',
        initialPoints: 10000,
        pointsUnit: '积分',
        cardNumber: '123456',
      );

      final isDuplicate = await service.checkDuplicate(
        platformId: 1,
        cardNumber: '123456',
      );
      expect(isDuplicate, true);

      final isNotDuplicate = await service.checkDuplicate(
        platformId: 1,
        cardNumber: '789012',
      );
      expect(isNotDuplicate, false);
    });

    test('数据验证', () {
      final error1 = service.validateAssetInput(
        platformId: null,
        assetName: '测试',
        balance: '100',
        categoryId: 'points',
      );
      expect(error1, '请选择商户');

      final error2 = service.validateAssetInput(
        platformId: '1',
        assetName: '',
        balance: '100',
        categoryId: 'points',
      );
      expect(error2, '请输入权益名称');

      final error3 = service.validateAssetInput(
        platformId: '1',
        assetName: '测试',
        balance: 'abc',
        categoryId: 'points',
      );
      expect(error3, '请输入有效的余额数值');

      final noError = service.validateAssetInput(
        platformId: '1',
        assetName: '测试',
        balance: '100',
        categoryId: 'points',
      );
      expect(noError, isNull);
    });

    test('获取统计', () async {
      await service.createPointsAsset(
        platformId: 1,
        name: '招商银行积分',
        initialPoints: 10000,
        pointsUnit: '积分',
      );

      await service.createStoredValueAsset(
        platformId: 2,
        name: '星巴克储值卡',
        initialBalance: 500,
      );

      final stats = await service.getStatistics();
      expect(stats['totalCount'], greaterThanOrEqualTo(2));
      expect(stats['categoryCount']['travel'], 1);
      expect(stats['categoryCount']['commute'], 1);
      expect(stats['typeCount']['points'], 1);
      expect(stats['typeCount']['stored_value'], 1);
    });

    test('订阅费用统计使用周期价格而不是剩余天数', () async {
      final id = await service.createSubscriptionAsset(
        platformId: 3,
        name: '测试订阅',
        billingCycle: 'monthly',
        agreedPriceCents: 8800,
        currentPeriodStart: DateTime.now(),
        currentPeriodEnd: DateTime.now().add(const Duration(days: 30)),
      );

      expect(id, greaterThan(0));
      final stats = await service.getStatistics();
      expect(stats['monthlyCost'], 88);
      expect(stats['yearlyCost'], 1056);
    });

    test('导出CSV', () async {
      await service.createPointsAsset(
        platformId: 1,
        name: '招商银行积分',
        initialPoints: 10000,
        pointsUnit: '积分',
      );

      final csv = await service.exportToCsv();
      expect(csv, contains('ID,名称,平台'));
      expect(csv, contains('银行'));
    });

    test('导出JSON', () async {
      await service.createPointsAsset(
        platformId: 1,
        name: '招商银行积分',
        initialPoints: 10000,
        pointsUnit: '积分',
      );

      final document =
          jsonDecode(await service.exportToJson()) as Map<String, dynamic>;
      expect(document['format'], 'omnipass-assets');
      expect(document['version'], 2);
      expect(document['schemaVersion'], AppDatabase.schemaVersionValue);
      expect(document['catalogVersion'], catalogVersion);
      final tables = document['tables'] as Map<String, dynamic>;
      final asset = (tables['asset_base'] as List).single;
      final merchant = (tables['merchants'] as List).single;
      expect(asset['platform_id'], merchant['id']);
      // 预置商户顺序随清单版本变化，这里只确认导出的是这条权益所属的商户。
      expect(merchant['name'], isNotEmpty);
      expect(asset['remaining_value'], 10000);
      expect(tables.keys, contains('asset_items'));
    });

    test('批量删除', () async {
      final id1 = await service.createPointsAsset(
        platformId: 1,
        name: '测试积分1',
        initialPoints: 10000,
        pointsUnit: '积分',
      );

      final id2 = await service.createPointsAsset(
        platformId: 2,
        name: '测试积分2',
        initialPoints: 5000,
        pointsUnit: '积分',
      );

      await service.batchDeleteAssets([id1, id2]);

      final detail1 = await service.getAssetDetail(id1);
      final detail2 = await service.getAssetDetail(id2);
      expect(detail1, isNull);
      expect(detail2, isNull);
    });
  });

  group('平台分类管理测试', () {
    test('获取平台分类', () async {
      final categories = await db.getAllPlatformCategories('test');
      expect(categories.length, 54);
      expect(categories.first.name, '航空公司');
    });

    test('获取分类下商户', () async {
      final merchants = await db.getMerchantsByPlatformCategory(1, 'test');
      expect(merchants.length, greaterThanOrEqualTo(2));
    });

    test('添加商户', () async {
      final id = await db.insertMerchant(
        MerchantsCompanion.insert(
          name: '西部航空',
          category: 'custom',
          platformCategoryId: const Value(1),
          userId: Value('test'),
        ),
      );
      expect(id, greaterThan(0));

      final merchants = await db.getMerchantsByPlatformCategory(1, 'test');
      final found = merchants.firstWhere((m) => m.name == '西部航空');
      expect(found.id, id);
    });

    test('软删除商户', () async {
      final id = await db.insertMerchant(
        MerchantsCompanion.insert(
          name: '测试航空',
          category: 'custom',
          platformCategoryId: const Value(1),
          userId: Value('test'),
        ),
      );

      await db.softDeleteMerchant(id, 'test');
      final merchants = await db.getMerchantsByPlatformCategory(1, 'test');
      final found = merchants.where((m) => m.id == id);
      expect(found.isEmpty, true);
    });
  });
}
