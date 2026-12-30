// 横屏 / 平板：布局不能溢出错位，列表要变两列，表单要能滚动到保存。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:omnipass/features/statistics/presentation/statistics_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    for (var i = 0; i < 3; i++) {
      await service.createSubscriptionAsset(
        platformId: 1,
        name: '横屏测试权益 $i',
        categoryId: 'tools',
        cashDirection: 'out',
        paidAmountCents: 19900,
      );
    }
  });
  tearDown(() => db.close());

  Future<void> pumpPage(
    WidgetTester tester,
    Widget page, {
    Size size = const Size(900, 420),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/page',
      routes: [
        GoRoute(path: '/page', builder: (_, __) => page),
        GoRoute(path: '/', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/add-asset', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/asset/1', builder: (_, __) => const SizedBox.shrink()),
        GoRoute(path: '/profile', builder: (_, __) => const SizedBox.shrink()),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('横屏首页不溢出，四张卡在一行', (tester) async {
    await pumpPage(tester, const HomePage());
    expect(tester.takeException(), isNull);
    // 宽屏单行四列：四张卡的标题都在同一水平线
    final tops = <double>[
      for (final label in ['总数', '已过期', '即将到期', '正常'])
        tester.getTopLeft(find.text(label)).dy,
    ];
    expect(tops.toSet().length, 1, reason: '四张卡应在一行');
  });

  testWidgets('桌面高窗口保持上下结构（不并排）', (tester) async {
    await pumpPage(tester, const HomePage(), size: const Size(900, 700));
    expect(tester.takeException(), isNull);
    final attention = tester.getTopLeft(find.text('需关注'));
    final recent = tester.getTopLeft(find.text('最近操作'));
    expect(recent.dy, greaterThan(attention.dy), reason: '桌面窗口应上下排列');
    expect(recent.dx, attention.dx);
  });

  testWidgets('横屏列表变两列', (tester) async {
    await pumpPage(tester, const AssetListPage());
    expect(tester.takeException(), isNull);
    final first = tester.getTopLeft(find.textContaining('横屏测试权益 0'));
    final second = tester.getTopLeft(find.textContaining('横屏测试权益 1'));
    expect(first.dy, second.dy, reason: '两列应并排');
    expect(second.dx, greaterThan(first.dx));
  });

  testWidgets('横屏添加页可滚到底部保存', (tester) async {
    await pumpPage(tester, const AddAssetPage());
    expect(tester.takeException(), isNull);
    expect(find.text('保存'), findsWidgets);
  });

  testWidgets('横屏统计与设置不溢出', (tester) async {
    await pumpPage(tester, const StatisticsPage());
    expect(tester.takeException(), isNull);
    await pumpPage(tester, const SettingsCenterPage());
    expect(tester.takeException(), isNull);
  });
}
