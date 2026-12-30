// 订阅约定价、历史参考价与实付的独立持久化和界面测试。
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  late int videoMerchant;
  late int supermarketMerchant;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'probe-user');
    final video = await service.insertPlatformCategory(
      PlatformCategoryCompanion.insert(name: '在线影视'),
    );
    final shop = await service.insertPlatformCategory(
      PlatformCategoryCompanion.insert(name: '超市便利'),
    );
    videoMerchant = await service.insertMerchant(
      MerchantsCompanion.insert(
        name: '视频平台甲',
        category: 'custom',
        platformCategoryId: Value(video),
      ),
    );
    supermarketMerchant = await service.insertMerchant(
      MerchantsCompanion.insert(
        name: '超市甲',
        category: 'custom',
        platformCategoryId: Value(shop),
      ),
    );
  });

  tearDown(() => db.close());

  Future<void> pumpPage(WidgetTester tester, Widget app) async {
    tester.view.physicalSize = const Size(1400, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: app,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('权益首页')),
        ),
        GoRoute(path: '/add', builder: (_, _) => const AddAssetPage()),
      ],
    );
    addTearDown(router.dispose);
    await pumpPage(tester, MaterialApp.router(routerConfig: router));
    unawaited(router.push<void>('/add'));
    await tester.pumpAndSettle();
  }

  DropdownButton<String> dropdown(WidgetTester tester, String label) =>
      tester.widget<DropdownButton<String>>(
        find.descendant(
          of: find.widgetWithText(DropdownButtonFormField<String>, label),
          matching: find.byType(DropdownButton<String>),
        ),
      );

  /// 权益类型已改为底部面板选择：点输入框 → 在面板里点选项。
  Future<void> selectVariety(WidgetTester tester, String variety) async {
    await tester.tap(find.text('请选择权益类型').first);
    await tester.pumpAndSettle();
    expect(find.text(variety), findsWidgets, reason: '面板里应有该权益类型');
    await tester.tap(find.text(variety).last);
    await tester.pumpAndSettle();
  }

  Future<void> selectMerchant(WidgetTester tester, int id) async {
    dropdown(tester, '选择商户').onChanged!(id.toString());
    await tester.pumpAndSettle();
  }

  testWidgets('subscription variety reveals asset-level fee fields', (
    tester,
  ) async {
    await open(tester);
    await selectMerchant(tester, videoMerchant);
    await selectVariety(tester, '会员卡');

    expect(find.text('订阅信息'), findsOneWidget);
    expect(find.text('每期约定价（CNY）'), findsOneWidget);
    expect(find.text('付费周期'), findsOneWidget);
    // 会员卡默认模板带一条「会员期（按年）」条目，条目上也有自动续费开关。
    expect(find.text('自动续费'), findsWidgets);
  });

  testWidgets('non-subscription variety hides subscription fields', (
    tester,
  ) async {
    await open(tester);
    await selectMerchant(tester, supermarketMerchant);
    expect(find.text('订阅信息'), findsNothing);
    expect(find.text('每期约定价（CNY）'), findsNothing);
  });

  testWidgets('add page saves the confirmed agreement and payment separately', (
    tester,
  ) async {
    await open(tester);
    await selectMerchant(tester, videoMerchant);
    await selectVariety(tester, '会员卡');
    dropdown(tester, '付费周期').onChanged!('yearly');
    final price = find.widgetWithText(TextFormField, '每期约定价（CNY）');
    expect(find.text('本次实付(元)'), findsNothing);
    await tester.tap(find.text('本次购买'));
    await tester.pumpAndSettle();
    final paid = find.widgetWithText(TextFormField, '本次实付(元)');
    await tester.enterText(price, '199.001');
    await tester.enterText(paid, '179');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('最多两位小数，不能静默舍入'), findsOneWidget);
    expect(await service.getAllAssetsWithPlatform(), isEmpty);

    await tester.enterText(price, '199');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('权益首页'), findsOneWidget);
    final asset = (await service.getAllAssetsWithPlatform()).single.asset;
    final sub = (await db.getSubscriptionExtension(
      asset.id,
      userId: 'probe-user',
    ))!;
    expect(sub.agreedPriceCents, 19900);
    expect(sub.billingCycle, 'yearly');
    expect(sub.actualPrice, isNull);
    expect(sub.renewPrice, isNull);
    expect((await service.getAssetPaidSummary(asset.id)).knownCnyCents, 17900);
  });

  testWidgets(
    'details confirm free and can clear an agreement without changing history',
    (tester) async {
      final id = await service.createSubscriptionAsset(
        platformId: videoMerchant,
        name: '历史订阅',
        actualPrice: 29,
        cashDirection: 'out',
        paidAmountCents: 1900,
      );
      await pumpPage(tester, MaterialApp(home: AssetDetailPage(assetId: id)));
      expect(find.text('历史订阅价'), findsOneWidget);
      await tester.tap(find.text('确认约定价'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '0');
      await tester.tap(find.text('保存约定'));
      await tester.pumpAndSettle();
      expect(find.text('¥0 / 每月'), findsOneWidget);
      expect(
        (await db.getSubscriptionExtension(
          id,
          userId: 'probe-user',
        ))?.agreedPriceCents,
        0,
      );

      await tester.tap(find.text('修改约定价'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '');
      await tester.tap(find.text('保存约定'));
      await tester.pumpAndSettle();
      final sub = (await db.getSubscriptionExtension(
        id,
        userId: 'probe-user',
      ))!;
      expect(sub.agreedPriceCents, isNull);
      expect(sub.actualPrice, 29);
      expect(sub.renewPrice, 29);
      final ledger = await db.getTransactionsByAsset(id, userId: 'probe-user');
      expect(ledger.single.paidAmountCents, 1900);
    },
  );

  test(
    'agreement updates bind to the current owner, lease and prior price',
    () async {
      final id = await service.createSubscriptionAsset(
        platformId: videoMerchant,
        name: 'current',
        agreedPriceCents: 19900,
      );
      Future<void> change(AssetService owner, {CommitAdmissionLease? lease}) =>
          owner.updateSubscriptionAgreement(
            id,
            agreedPriceCents: 21000,
            billingCycle: 'quarterly',
            expectedAgreedPriceCents: 19900,
            expectedBillingCycle: 'monthly',
            operationId: 'confirm-agreement',
            admissionLease: lease,
          );
      final outsider = AssetService(
        db,
        currentUserId: () async => 'other-user',
      );
      await expectLater(change(outsider), throwsStateError);
      final lease = SessionNotificationAction.captureBusinessLease();
      SessionNotificationAction.invalidate();
      await expectLater(
        change(service, lease: lease),
        throwsA(isA<ExpiredBusinessIntent>()),
      );
      expect(
        (await db.getSubscriptionExtension(
          id,
          userId: 'probe-user',
        ))?.agreedPriceCents,
        19900,
      );
      await change(service);
      await change(service);
      await expectLater(
        service.updateSubscriptionAgreement(
          id,
          agreedPriceCents: 0,
          billingCycle: 'monthly',
          expectedAgreedPriceCents: 19900,
          expectedBillingCycle: 'monthly',
          operationId: 'stale-agreement',
        ),
        throwsStateError,
      );
      final sub = (await db.getSubscriptionExtension(
        id,
        userId: 'probe-user',
      ))!;
      expect(sub.agreedPriceCents, 21000);
      expect(sub.billingCycle, 'quarterly');
      expect(await db.select(db.commandReceipt).get(), hasLength(1));
      expect(
        await db.getTransactionsByAsset(id, userId: 'probe-user'),
        isEmpty,
      );
    },
  );

  test(
    'historical prices remain available with an unconfirmed agreement',
    () async {
      final id = await service.createSubscriptionAsset(
        platformId: videoMerchant,
        name: '视频会员',
        categoryId: 'media',
        actualPrice: 19.9,
        billingCycle: 'yearly',
        renewPrice: 29.9,
        originalPrice: 39.9,
        autoRenew: false,
      );
      final sub = await db.getSubscriptionExtension(id, userId: 'probe-user');
      expect(sub, isNotNull);
      expect(sub!.actualPrice, 19.9);
      expect(sub.agreedPriceCents, isNull);
      expect(sub.billingCycle, 'yearly');
      expect(sub.renewPrice, 29.9);
      expect(sub.originalPrice, 39.9);
      expect(sub.autoRenew, isFalse);
      final asset = await db.getAssetById(id, userId: 'probe-user');
      expect(asset!.assetType, 'subscription');
      // 订阅资产不再依赖 balance 条目。
      final items = await service.getItems(id);
      expect(items, isEmpty);
    },
  );

  test(
    'forecast annualizes confirmed cycles and distinguishes free from unknown',
    () async {
      for (final (cycle, cents) in [
        ('weekly', 150),
        ('monthly', 0),
        ('quarterly', 2500),
        ('yearly', 19900),
      ]) {
        await service.createSubscriptionAsset(
          platformId: videoMerchant,
          name: cycle,
          billingCycle: cycle,
          agreedPriceCents: cents,
          renewPrice: 999,
        );
      }
      await service.createSubscriptionAsset(
        platformId: videoMerchant,
        name: 'legacy',
        actualPrice: 30,
      );
      final stats = await service.getStatistics();
      expect(stats['yearlyCost'], 377);
      expect(stats['monthlyCost'], closeTo(377 / 12, 1e-10));
      expect(stats['unknownSubscriptionAgreementCount'], 1);
      final rows = (stats['subscriptionList'] as List)
          .cast<Map<String, dynamic>>();
      expect(
        rows.singleWhere((row) => row['value'] == 0)['billingCycle'],
        'monthly',
      );
      expect(rows.where((row) => row['value'] == null), hasLength(1));
    },
  );
}
