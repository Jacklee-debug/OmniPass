// 字号收敛后的窄屏检查：320 宽下关键页面不得溢出。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/auth/presentation/login_page.dart';
import 'package:omnipass/features/auth/presentation/register_page.dart';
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

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
    SharedPreferences.setMockInitialValues({'auto_backup': false});
  });
  tearDown(() => db.close());

  Future<void> pumpAt(WidgetTester tester, Widget page, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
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
    expect(tester.takeException(), isNull, reason: '${page.runtimeType} 窄屏溢出');
  }

  for (final size in const [Size(320, 640), Size(360, 740), Size(414, 896)]) {
    testWidgets('登录页 $size 无溢出', (tester) async {
      await pumpAt(tester, const LoginPage(), size);
    });
    testWidgets('注册页 $size 无溢出', (tester) async {
      await pumpAt(tester, const RegisterPage(), size);
    });
    testWidgets('添加权益页 $size 无溢出', (tester) async {
      await pumpAt(tester, const AddAssetPage(), size);
    });
  }
}
