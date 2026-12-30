@Tags(['golden'])
library;

// 渲染快照：把关键页面按真实尺寸渲染成 PNG，供人工/AI 目视验收。
// 固定业务日期与订阅样本，避免运行日期改变截图。
//
// 这些用例带 golden 标签，默认不进全量门禁：本机字体抗锯齿在不同运行之间
// 有 0.02%–0.05% 的像素抖动，会让 gate 变成随机红。需要目视验收时单独跑：
//   flutter test test/visual_acceptance_test.dart --no-pub
// 更新基准：
//   flutter test test/visual_acceptance_test.dart --no-pub --update-goldens
//
// 生成（会写入 test/goldens/）：
//   flutter test test/visual_acceptance_test.dart --no-pub --update-goldens
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/theme.dart';
import 'package:omnipass/features/asset/presentation/item_editor.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/features/auth/presentation/login_page.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/settings/presentation/catalog_reference_page.dart';
import 'package:omnipass/features/statistics/presentation/statistics_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoggedOut extends SessionManager {
  _LoggedOut(super.db);
  @override
  Future<bool> isLoggedIn() async => false;
  @override
  Future<String?> getCurrentUserId() async => null;
}

class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

Future<void> _loadSystemFont() async {
  final icons = FontLoader('MaterialIcons')
    ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
  await icons.load();
  for (final path in const [
    '/System/Library/Fonts/PingFang.ttc',
    '/System/Library/Fonts/STHeiti Light.ttc',
  ]) {
    final file = File(path);
    if (!file.existsSync()) continue;
    try {
      final bytes = await file.readAsBytes();
      final loader = FontLoader('PingFang SC')
        ..addFont(Future.value(ByteData.view(bytes.buffer)));
      await loader.load();
      return;
    } catch (_) {
      // 换下一个候选
    }
  }
}

// The test engine has no system fallback for independently styled controls.
// Apply the same loaded typeface to buttons and list tiles as to the text theme.
ThemeData _equityTheme() {
  const family = 'PingFang SC';
  final theme = AppTheme.lightTheme;
  ButtonStyle button(ButtonStyle? style) {
    final original = style?.textStyle?.resolve({});
    return (style ?? const ButtonStyle()).copyWith(
      textStyle: WidgetStatePropertyAll(
        (original ?? const TextStyle()).copyWith(fontFamily: family),
      ),
    );
  }

  return theme.copyWith(
    textTheme: theme.textTheme.apply(fontFamily: family),
    primaryTextTheme: theme.primaryTextTheme.apply(fontFamily: family),
    appBarTheme: theme.appBarTheme.copyWith(
      titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(
        fontFamily: family,
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: button(theme.elevatedButtonTheme.style),
    ),
    textButtonTheme: TextButtonThemeData(
      style: button(theme.textButtonTheme.style),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: button(theme.outlinedButtonTheme.style),
    ),
    listTileTheme: theme.listTileTheme.copyWith(
      titleTextStyle: theme.listTileTheme.titleTextStyle?.copyWith(
        fontFamily: family,
      ),
      subtitleTextStyle: theme.listTileTheme.subtitleTextStyle?.copyWith(
        fontFamily: family,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadSystemFont);
  final businessClock = Clock.fixed(DateTime(2026, 11, 7, 12));
  late AppDatabase db;
  late AssetService service;

  setUp(
    () => withClock(businessClock, () async {
      db = AppDatabase.test(NativeDatabase.memory());
      service = AssetService(db, currentUserId: () async => 'A');
      SharedPreferences.setMockInitialValues({'auto_backup': false});
      await service.createSubscriptionAsset(
        platformId: 1,
        name: 'ChatGPT 软件订阅',
        categoryId: 'tools',
        cashDirection: 'out',
        paidAmountCents: 19900,
        paidCurrency: 'USD',
        paidBaseCents: 144275,
        fxRateMicros: 7250000,
        agreedPriceCents: 19900,
      );
      await service.createSubscriptionAsset(
        platformId: 1,
        name: '云资源',
        categoryId: 'tools',
      );
    }),
  );
  tearDown(() => db.close());

  Future<void> shot(
    WidgetTester tester,
    Widget page,
    String name, {
    Size size = const Size(420, 900),
    SessionManager? session,
    Future<void> Function()? interact,
  }) => withClock(businessClock, () async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final equity =
        page is AddAssetPage ||
        page is AssetListPage ||
        page is AssetDetailPage ||
        page is ItemEditor ||
        page is MerchantManagePage;
    if (equity) {
      // SQLite defaults and DateTime.now() bypass the injected business clock.
      // Freeze both the asset dates and the visible transaction timestamps.
      final stamp = businessClock.now().millisecondsSinceEpoch ~/ 1000;
      await db.customStatement(
        'UPDATE asset_base SET created_at=?, acquired_at=?',
        [stamp, stamp],
      );
      await db.customStatement('UPDATE transaction_ledger SET tx_time=?', [
        stamp,
      ]);
    }
    final router = GoRouter(
      initialLocation: '/page',
      routes: [
        GoRoute(path: '/page', builder: (_, __) => page),
        GoRoute(path: '/', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/login', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/register', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(
          path: '/forgot-password',
          builder: (_, __) => const SizedBox.shrink(),
        ),
        GoRoute(
          path: '/add-asset',
          builder: (_, __) => const SizedBox.shrink(),
        ),
        GoRoute(path: '/profile', builder: (_, __) => const SizedBox.shrink()),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(session ?? _LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          debugShowCheckedModeBanner: !equity,
          theme: equity ? _equityTheme() : ThemeData(fontFamily: 'PingFang SC'),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    await interact?.call();
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/$name.png'),
    );
  });

  testWidgets('登录页（手机宽）', (tester) async {
    await shot(
      tester,
      const LoginPage(),
      'login_mobile',
      session: _LoggedOut(db),
    );
  });

  testWidgets('登录页（桌面宽，左品牌右表单）', (tester) async {
    await shot(
      tester,
      const LoginPage(),
      'login_desktop',
      size: const Size(1280, 800),
      session: _LoggedOut(db),
    );
  });

  testWidgets('首页', (tester) async {
    await shot(tester, const HomePage(), 'home');
  });

  testWidgets('权益列表', (tester) async {
    await shot(tester, const AssetListPage(), 'list');
  });

  testWidgets('添加权益', (tester) async {
    await shot(tester, const AddAssetPage(), 'add');
  });

  testWidgets('添加权益（宽屏两栏）', (tester) async {
    await shot(
      tester,
      const AddAssetPage(),
      'add_wide',
      size: const Size(1000, 820),
    );
  });

  testWidgets('统计', (tester) async {
    await shot(tester, const StatisticsPage(), 'stats');
  });

  testWidgets('首页（横屏 900x420）', (tester) async {
    await shot(
      tester,
      const HomePage(),
      'home_landscape',
      size: const Size(900, 420),
    );
  });

  testWidgets('权益列表（横屏 900x420，两列）', (tester) async {
    await shot(
      tester,
      const AssetListPage(),
      'list_landscape',
      size: const Size(900, 420),
    );
  });

  testWidgets('分类清单（商户类型）', (tester) async {
    await shot(tester, const CatalogReferencePage(), 'catalog');
  });

  testWidgets('详情', (tester) async {
    final assets = await db.getAllAssets(userId: 'A');
    await shot(tester, AssetDetailPage(assetId: assets.first.id), 'detail');
  });

  Future<int> deepseekFixture() async {
    final merchant = await service.insertMerchant(
      MerchantsCompanion.insert(name: 'Deepseek', category: 'custom'),
    );
    final id = await service.createStoredValueAsset(
      platformId: merchant,
      name: 'Deepseek',
      subCategory: '储值预存卡',
      categoryId: 'tools',
      initialBalance: 0,
    );
    await service.addItem(
      assetId: id,
      itemType: 'balance',
      name: 'API余额',
      unit: '元',
      current: 125,
    );
    return id;
  }

  testWidgets('次数条目桌面和手机', (tester) async {
    for (final width in [390, 1000]) {
      await shot(
        tester,
        ItemEditor(
          title: '青禾私教课',
          subtitle: '青禾健身 · 次卡',
          initial: ItemInput(
            type: 'times',
            name: '私教课',
            current: '8',
            baseline: '12',
            end: DateTime(2027, 6, 30),
          ),
        ),
        'item_$width',
        size: Size(width.toDouble(), width == 390 ? 1100 : 820),
      );
    }
  });

  for (final mobile in [false, true]) {
    testWidgets('订阅内独立加购额度预览 mobile=$mobile', (tester) async {
      final merchant = await service.insertMerchant(
        MerchantsCompanion.insert(name: 'OpenAI', category: 'custom'),
      );
      final id = await service.createSubscriptionAsset(
        platformId: merchant,
        name: 'ChatGPT Plus',
        subCategory: '软件订阅',
        currentPeriodEnd: DateTime(2030, 1, 28),
      );
      await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'Plus 服务期',
        unit: '期',
        expiresAt: DateTime(2030, 1, 28),
      );
      await service.addItem(
        assetId: id,
        itemType: 'usage_quota',
        name: '加购额度',
        unit: 'Credits',
        current: 40,
      );
      await shot(
        tester,
        AssetDetailPage(assetId: id),
        mobile ? 'quota_change_phone' : 'quota_change',
        size: mobile ? const Size(360, 800) : const Size(1040, 840),
        interact: () async {
          await tester.ensureVisible(find.widgetWithText(TextButton, '加购额度'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(TextButton, '加购额度'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('change-quantity')),
            '50',
          );
          await tester.pump();
          await tester.ensureVisible(find.text('确认本次实付'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('确认本次实付'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const ValueKey('change-paid')),
            '20.00',
          );
          FocusManager.instance.primaryFocus?.unfocus();
        },
      );
    });

    testWidgets('商户列表与新增入口 mobile=$mobile', (tester) async {
      await shot(
        tester,
        MerchantManagePage(embedded: !mobile),
        mobile ? 'merchant_list_phone' : 'merchant_list',
        size: mobile ? const Size(360, 804) : const Size(1100, 660),
      );
    });
    testWidgets('商户建议条目与单位 mobile=$mobile', (tester) async {
      await shot(
        tester,
        const MerchantManagePage(),
        mobile ? 'merchant_template_phone' : 'merchant_template',
        size: mobile ? const Size(360, 800) : const Size(1040, 840),
        interact: () async {
          await tester.tap(find.text('新增商户'));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.widgetWithText(TextField, '商户名称'),
            'OpenAI',
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.widgetWithText(ActionChip, '软件订阅'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(ActionChip, '软件订阅'));
          FocusManager.instance.primaryFocus?.unfocus();
        },
      );
    });
  }
  for (final edit in [false, true]) {
    testWidgets('Deepseek手机同侧布局 edit=$edit', (tester) async {
      final id = await deepseekFixture();
      await shot(
        tester,
        edit ? AddAssetPage(assetId: id) : AssetDetailPage(assetId: id),
        edit ? 'deepseek_edit_phone' : 'deepseek_detail_phone',
        size: const Size(360, 800),
      );
      expect(find.text('储值预存卡'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('Deepseek预付余额详情的类型与计量一致', (tester) async {
    final id = await deepseekFixture();
    await shot(
      tester,
      AssetDetailPage(assetId: id),
      'deepseek_detail',
      size: const Size(900, 700),
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('asset-variety-label')))
          .data,
      '储值预存卡',
    );
    expect(find.text('可用余额'), findsOneWidget);
    expect(find.text('积分余额'), findsNothing);
    expect(find.byKey(const ValueKey('points-reconcile-entry')), findsNothing);
  });

  testWidgets('Deepseek编辑页保留类型并推荐相关权益', (tester) async {
    final id = await deepseekFixture();
    await shot(
      tester,
      AddAssetPage(assetId: id),
      'deepseek_edit',
      size: const Size(900, 700),
    );
    expect(find.text('储值预存卡'), findsWidgets);
    expect(find.text('订阅信息'), findsNothing);
  });
}
