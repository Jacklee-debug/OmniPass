import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/app.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/router.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
import 'package:omnipass/features/settings/presentation/item_names_manage.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/authenticated_fixture.dart';

class _PageSession extends SessionManager {
  _PageSession(super.db);
  @override
  Future<String?> getCurrentUserId() async => 'AAA';
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<User?> getCurrentUser() async => User(
    id: 'AAA',
    username: 'demo',
    displayName: '小林',
    email: 'demo@example.test',
    passwordHash: '',
    createdAt: DateTime(2025),
    updatedAt: DateTime(2025),
  );
}

class _Backup extends BackupService {
  @override
  Future<DateTime?> lastBackupTime() async => null;
  @override
  Future<String> getBackupDirPath() async => '/sample';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late SessionManager session;
  late AssetService assets;
  late EquityCatalogService catalog;
  late ProviderContainer container;
  Future<void> init({bool authenticate = false}) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'auto_backup_enabled': false});
    SessionManager.resetProcessStateForTesting();
    db = AppDatabase.test(NativeDatabase.memory());
    session = authenticate ? SessionManager(db) : _PageSession(db);
    if (authenticate) await session.saveFixtureSession(db, 'AAA');
    assets = AssetService(db, currentUserId: session.getCurrentUserId);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionManagerProvider.overrideWithValue(session),
        assetServiceProvider.overrideWithValue(assets),
        backupServiceProvider.overrideWithValue(_Backup()),
      ],
    );
    container.read(authStateProvider.notifier).setAuthenticated(true);
    catalog = container.read(catalogServiceProvider);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  }

  Future<void> frames(WidgetTester t) async {
    for (int i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 120));
    }
  }

  Future<void> open(WidgetTester t, String path) async {
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const OmniPassApp(),
      ),
    );
    await frames(t);
    container.read(appRouterProvider).go(path);
    await frames(t);
  }

  void size(WidgetTester t, double width) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width, 800);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
  }

  testWidgets('完整路由中 A 搜索后退出，B 搜索框与结果一致', (t) async {
    await init(authenticate: true);
    await assets.createStoredValueAsset(platformId: 1, name: 'A-card');
    await open(t, '/assets');
    expect(find.text('A-card'), findsWidgets);
    await t.enterText(find.byType(TextField).first, 'needle-A');
    await frames(t);
    expect(find.text('没有符合筛选条件的权益'), findsOneWidget);
    await session.logout();
    container.read(authStateProvider.notifier).setAuthenticated(false);
    final router = container.read(appRouterProvider);
    router.go('/login');
    await frames(t);
    expect(find.byType(AssetListPage), findsNothing);
    await session.saveFixtureSession(db, 'BBB');
    await assets.createStoredValueAsset(platformId: 1, name: 'B-card');
    container.read(authStateProvider.notifier).setAuthenticated(true);
    await frames(t);
    router.go('/assets');
    await frames(t);
    expect(
      t.widget<TextField>(find.byType(TextField).first).controller!.text,
      isEmpty,
    );
    expect(await assets.getAllAssetsWithPlatform(), hasLength(1));
    expect(find.text('B-card'), findsWidgets);
    expect(find.text('没有符合筛选条件的权益'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await frames(t);
  });
  for (final width in [360.0, 1280.0]) {
    testWidgets('宽 $width 预置商户不暴露不可用的编辑删除操作', (t) async {
      await init();
      size(t, width);
      final m = (await assets.getAllMerchants()).firstWhere(
        (x) => x.userId == null,
      );
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: MerchantManagePage()),
        ),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, m.name);
      await t.pumpAndSettle();
      expect(find.text(m.name), findsWidgets);
      expect(find.byTooltip('编辑商户'), findsNothing);
      expect(find.byTooltip('删除商户'), findsNothing);
      expect(find.text('编辑商户与模板'), findsNothing);
      expect(await assets.softDeleteMerchant(m.id), isFalse);
      expect((await assets.getAllMerchants()).any((x) => x.id == m.id), isTrue);
    });
  }
  testWidgets('放大字号跨断点保留外观页面并能返回', (t) async {
    await init();
    size(t, 800);
    await open(t, '/settings');
    await t.tap(find.text('外观与统计'));
    await frames(t);
    expect(find.text('默认图表类型'), findsOneWidget);
    await t.tap(find.text('大'));
    await frames(t);
    expect(container.read(textScaleProvider), 1.15);
    expect(find.text('默认图表类型'), findsOneWidget);
    await t.pageBack();
    await frames(t);
    expect(find.text('条目名称'), findsOneWidget);
  });
  testWidgets('窄屏打开新目标后恢复宽屏仍选中最后的目标', (t) async {
    await init();
    size(t, 800);
    await open(t, '/settings');
    await t.tap(find.text('登录与隐私'));
    await frames(t);
    t.view.physicalSize = const Size(740, 800);
    await frames(t);
    await t.pageBack();
    await frames(t);
    await t.tap(find.text('条目名称'));
    await frames(t);
    await t.pageBack();
    await frames(t);
    t.view.physicalSize = const Size(800, 800);
    await frames(t);
    expect(find.byType(ItemNamesManagePage), findsOneWidget);
  });
  testWidgets('内置同名建议只显示一次，移除旧个人副本不影响内置名称', (t) async {
    await init();
    size(t, 320);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('custom_item_names/v2/AAA', 'balance=储值余额');
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (ctx, b) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(2)),
            child: b!,
          ),
          home: const ItemNamesManagePage(),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('储值余额'), findsOneWidget);
    final remove = find.byTooltip('移除名称建议').first;
    await t.ensureVisible(remove);
    await t.pumpAndSettle();
    await t.tap(remove);
    await t.pumpAndSettle();
    expect(await catalog.customItemNames('balance'), isEmpty);
    expect(find.text('储值余额'), findsOneWidget);
    await catalog.addCustomItemName('balance', ' 储值余额 ');
    expect(await catalog.customItemNames('balance'), isEmpty);
    expect(
      (await catalog.itemNamesFor('balance')).where((x) => x == '储值余额'),
      hasLength(1),
    );
  });
}
