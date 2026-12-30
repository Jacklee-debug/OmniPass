import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/features/auth/presentation/login_page.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
import 'package:omnipass/features/settings/presentation/equity_catalog_manage.dart';
import 'package:omnipass/features/statistics/presentation/statistics_page.dart';
import 'package:omnipass/services/auth_service.dart';
import 'package:omnipass/services/session_manager.dart';

class _MemSecureStorage implements SecureStorageBackend {
  final Map<String, String> values = {};
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> deleteAll() async => values.clear();
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;

  setUp(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    SecureStorageService.setBackendForTesting(_MemSecureStorage());
    final dir = await Directory.systemTemp.createTemp('omnipass-smoke-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProviderChannel, (call) async {
          if (call.method == 'getApplicationDocumentsDirectory') {
            return dir.path;
          }
          throw MissingPluginException('Unsupported path_provider call');
        });
    db = AppDatabase.test(NativeDatabase.memory());
    final user = await AuthService(db).register(
      username: 'tester',
      email: 'tester@example.test',
      password: 'test-only-123',
    );
    SharedPreferences.setMockInitialValues({});
    await SessionManager(db).login(user.username, 'test-only-123');
  });

  tearDown(() async {
    SecureStorageService.resetBackendForTesting();
    await db.close();
  });

  Widget wrap(String location) {
    final router = GoRouter(
      initialLocation: location,
      routes: [
        GoRoute(path: '/', builder: (_, __) => const HomePage()),
        GoRoute(path: '/login', builder: (_, __) => const LoginPage()),
        GoRoute(path: '/assets', builder: (_, __) => const AssetListPage()),
        GoRoute(
          path: '/statistics',
          builder: (_, __) => const StatisticsPage(),
        ),
        GoRoute(path: '/add-asset', builder: (_, __) => const AddAssetPage()),
        GoRoute(
          path: '/platform-manage',
          builder: (_, __) => const MerchantManagePage(),
        ),
      ],
    );
    return ProviderScope(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
      child: MaterialApp.router(routerConfig: router),
    );
  }

  Future<void> pumpPage(WidgetTester tester, String location) async {
    await tester.runAsync(() => tester.pumpWidget(wrap(location)));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  }

  testWidgets('登录页渲染', (tester) async {
    // 登录页在已登录态会重定向，用未登录态验证渲染
    SharedPreferences.setMockInitialValues({});
    await pumpPage(tester, '/login');
    expect(find.textContaining('登录'), findsWidgets);
  });

  testWidgets('首页渲染', (tester) async {
    await pumpPage(tester, '/');
    expect(find.text('OmniPass'), findsWidgets);
  });

  testWidgets('权益页渲染', (tester) async {
    await pumpPage(tester, '/assets');
    expect(find.text('权益'), findsWidgets);
  });

  testWidgets('统计页渲染', (tester) async {
    await pumpPage(tester, '/statistics');
    expect(find.text('数据统计'), findsWidgets);
  });

  testWidgets('商户管理页渲染', (tester) async {
    await pumpPage(tester, '/platform-manage');
    expect(find.text('商户管理'), findsWidgets);
  });

  testWidgets('权益类型页渲染', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: EquityVarietyPage())),
    );
    await tester.pumpAndSettle();
    expect(find.text('权益类型'), findsOneWidget);
  });

  testWidgets('条目类型页渲染', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: EquityTypeDocPage()));
    await tester.pumpAndSettle();
    expect(find.text('信用额度'), findsOneWidget);
  });

  testWidgets('添加权益页渲染', (tester) async {
    await pumpPage(tester, '/add-asset');
    expect(find.text('添加权益'), findsWidgets);
    expect(find.textContaining('会话已变更'), findsNothing);
  });
}
