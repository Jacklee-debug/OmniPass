// 主 Tab：左右滑动切换，端点不越界，底栏点按同样生效。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/app.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/router.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/shell/main_shell.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

class _RouteSession extends _LoggedIn {
  _RouteSession(super.db);

  @override
  Future<User?> getCurrentUser() async => User(
    id: 'A',
    username: 'demo',
    email: 'demo@example.test',
    passwordHash: '',
    createdAt: DateTime(2025),
    updatedAt: DateTime(2025),
  );
}

class _RouteBackup extends BackupService {
  @override
  Future<DateTime?> lastBackupTime() async => null;

  @override
  Future<String> getBackupDirPath() async => '/demo';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late AssetService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: MainShell()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pumpAndSettle();
  }

  double pageOf(WidgetTester tester) =>
      tester.widget<PageView>(find.byType(PageView)).controller!.page!;

  Future<ProviderContainer> openAccount(WidgetTester tester) async {
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionManagerProvider.overrideWithValue(_RouteSession(db)),
        assetServiceProvider.overrideWithValue(service),
        backupServiceProvider.overrideWithValue(_RouteBackup()),
      ],
    );
    addTearDown(scope.dispose);
    final router = scope.read(appRouterProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: scope, child: const OmniPassApp()),
    );
    await tester.pumpAndSettle();
    expect(pageOf(tester), 0);
    router.go('/settings');
    await tester.pumpAndSettle();
    expect(router.routerDelegate.currentConfiguration.uri.path, '/settings');
    expect(pageOf(tester), 3);
    expect(find.text('商户与模板'), findsOneWidget);
    return scope;
  }

  testWidgets('首页直达账户路由再返回，头像与底栏仍同步', (tester) async {
    final scope = await openAccount(tester);
    scope.read(appRouterProvider).go('/');
    await tester.pumpAndSettle();
    expect(pageOf(tester), 0);
    await tester.tap(find.byTooltip('我的账户'));
    await tester.pumpAndSettle();
    expect(pageOf(tester), 3);
    expect(
      tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
          .currentIndex,
      3,
    );
  });

  testWidgets(
    '桌面账户从浅色切至深色再切回，过渡帧可正常绘制',
    (tester) async {
      final scope = await openAccount(tester);
      await tester.tap(find.text('外观与统计'));
      await tester.pumpAndSettle();
      for (final mode in [ThemeMode.dark, ThemeMode.light]) {
        await tester.tap(find.text(mode == ThemeMode.dark ? '深色' : '浅色'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(scope.read(themeModeProvider), mode);
        expect(pageOf(tester), 3);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('向左滑依次切换，向右滑回到首页', (tester) async {
    await pumpShell(tester);
    expect(pageOf(tester), 0);

    await tester.fling(find.byType(PageView), const Offset(-320, 0), 1200);
    await tester.pumpAndSettle();
    expect(pageOf(tester), 1, reason: '向左滑到权益');

    await tester.fling(find.byType(PageView), const Offset(-320, 0), 1200);
    await tester.pumpAndSettle();
    expect(pageOf(tester), 2, reason: '再向左到统计');

    await tester.fling(find.byType(PageView), const Offset(320, 0), 1200);
    await tester.pumpAndSettle();
    expect(pageOf(tester), 1, reason: '向右回到权益');
  });

  testWidgets('首页再往右不越界', (tester) async {
    await pumpShell(tester);
    await tester.fling(find.byType(PageView), const Offset(320, 0), 1200);
    await tester.pumpAndSettle();
    expect(pageOf(tester), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('底栏点按仍然可用，且与滑动共用同一控制器', (tester) async {
    await pumpShell(tester);
    await tester.tap(find.text('统计'));
    await tester.pumpAndSettle();
    expect(pageOf(tester), 2);
    expect(
      tester.widget<BottomNavigationBar>(find.byType(BottomNavigationBar))
          .currentIndex,
      2,
    );
  });
}
