import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/theme.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/features/asset/presentation/equity_layout.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Session extends SessionManager {
  _Session(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'layout';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    SharedPreferences.setMockInitialValues({'auto_backup_enabled': false});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'layout');
  });
  tearDown(() => db.close());

  Future<void> show(
    WidgetTester t,
    Widget page,
    Size size, {
    double scale = 1,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetViewInsets);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, __) => page),
        for (final path in ['/add-asset', '/notifications'])
          GoRoute(
            path: path,
            builder: (_, __) => Scaffold(body: Text(path)),
          ),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_Session(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp.router(
          routerConfig: router,
          theme: AppTheme.lightTheme,
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(
              ctx,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  // 末尾留白对中段无效。整个滚动视口都应在操作按钮下方。
  Future<void> checkScroll(WidgetTester t, Finder list) async {
    final icon = find.byIcon(Icons.add);
    final button = find.ancestor(
      of: icon,
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    );
    final scroll = t
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)).first,
        )
        .position;
    expect(scroll.maxScrollExtent, greaterThan(0));
    for (final part in [0.0, .5, 1.0]) {
      scroll.jumpTo(scroll.maxScrollExtent * part);
      await t.pumpAndSettle();
      final action = t.getRect(button);
      expect(action.bottom, lessThanOrEqualTo(t.getRect(list).top));
      expect(action.overlaps(t.getRect(find.byType(TextField).first)), isFalse);
      expect(icon.hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    }
  }

  for (final size in [const Size(360, 804), const Size(1100, 660)]) {
    testWidgets('商户新增不遮挡滚动列表，含桌面双栏 $size', (t) async {
      await show(t, MerchantManagePage(embedded: size.width > 900), size);
      await checkScroll(t, find.byType(ListView));
      await t.tap(find.text('新增商户'));
      await t.pumpAndSettle();
      expect(find.text('商户名称'), findsOneWidget);
    });

    testWidgets('权益新增不遮挡单列或双列，滚动后仍可打开 $size', (t) async {
      for (var i = 0; i < 19; i++) {
        await service.createSubscriptionAsset(platformId: 1, name: '会员 $i');
      }
      await show(t, const AssetListPage(), size);
      await checkScroll(t, find.byType(ListView));
      expect(find.byType(Card).last.hitTestable(), findsOneWidget);
      await t.tap(find.byIcon(Icons.add));
      await t.pumpAndSettle();
      expect(find.text('/add-asset'), findsOneWidget);
    });
  }

  testWidgets('窄屏大字号搜索商户时，新增、编辑、删除互不遮挡', (t) async {
    await service.insertMerchant(
      MerchantsCompanion.insert(name: '自建商户', category: 'custom'),
    );
    await show(t, const MerchantManagePage(), const Size(320, 640), scale: 1.3);
    await t.enterText(find.byType(TextField), '自建商户');
    t.view.viewInsets = const FakeViewPadding(bottom: 286);
    await t.pumpAndSettle();
    expect(find.byTooltip('新增商户').hitTestable(), findsOneWidget);
    expect(find.byTooltip('编辑商户').hitTestable(), findsOneWidget);
    expect(find.byTooltip('删除商户').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('窄屏大字号无匹配时保留新增、清除筛选及清空搜索', (t) async {
    await service.createSubscriptionAsset(platformId: 1, name: '会员');
    await show(t, const AssetListPage(), const Size(320, 640), scale: 1.3);
    await t.enterText(find.byType(TextField), '无匹配');
    t.view.viewInsets = const FakeViewPadding(bottom: 286);
    await t.pumpAndSettle();
    expect(find.byTooltip('添加权益').hitTestable(), findsOneWidget);
    expect(find.byTooltip('清空搜索').hitTestable(), findsOneWidget);
    await t.tap(find.text('清除筛选'));
    await t.pumpAndSettle();
    expect(find.text('会员').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('空列表在小屏键盘弹出后仍可添加第一条权益', (t) async {
    await show(t, const AssetListPage(), const Size(320, 640), scale: 1.3);
    await t.showKeyboard(find.byType(TextField));
    t.view.viewInsets = const FakeViewPadding(bottom: 286);
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('添加第一条权益'));
    await t.pumpAndSettle();
    expect(find.text('添加第一条权益').hitTestable(), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('桌面双列放大字号后状态和日期仍在卡片内', (t) async {
    await service.createStoredValueAsset(
      platformId: 1,
      name: '示例预付卡',
      initialBalance: 100,
      effectiveUntil: DateTime.now().add(const Duration(days: 42)),
    );
    await show(t, const AssetListPage(), const Size(1000, 680), scale: 1.5);
    expect(
      t
          .getRect(find.byType(Card))
          .contains(t.getBottomLeft(find.textContaining('到期:'))),
      isTrue,
    );
    expect(t.takeException(), isNull);
  });

  for (final sheet in [false, true]) {
    testWidgets('键盘不遮挡${sheet ? '条目' : '权益'}保存按钮，按钮也不盖住表单', (t) async {
      await show(
        t,
        sheet
            ? EquitySheet(
                title: '条目',
                action: '保存',
                save: () {},
                child: const SizedBox(height: 980, child: TextField()),
              )
            : const AddAssetPage(),
        const Size(360, 780),
      );
      t.view.viewInsets = const FakeViewPadding(bottom: 320);
      await t.pumpAndSettle();
      final save = find.byKey(ValueKey(sheet ? 'equity-submit' : 'save-asset'));
      expect(save.hitTestable(), findsOneWidget);
      final rect = t.getRect(save);
      expect(rect.bottom, lessThanOrEqualTo(460));
      final form = find.byType(SingleChildScrollView).first;
      expect(t.getRect(form).bottom, lessThanOrEqualTo(rect.top));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('通知角标所在位置也能打开通知', (t) async {
    await service.createSubscriptionAsset(
      platformId: 1,
      name: '到期提醒',
      currentPeriodEnd: DateTime.now().add(const Duration(days: 1)),
    );
    await show(t, const HomePage(), const Size(360, 804));
    final count = find.descendant(
      of: find.byType(AppBar),
      matching: find.text('1'),
    );
    await t.tapAt(t.getCenter(count));
    await t.pumpAndSettle();
    expect(find.text('/notifications'), findsOneWidget);
  });
}
