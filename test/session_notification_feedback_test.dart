import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/auth/presentation/login_page.dart';
import 'package:omnipass/features/auth/presentation/register_page.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/settings/presentation/settings_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  late AppDatabase db;
  late SessionManager session;
  late AssetService service;
  final pending = <int, Map<dynamic, dynamic>>{};
  var refuseClear = false;
  var cancelCalls = 0;
  late String bId;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    pending.clear();
    refuseClear = false;
    cancelCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'initialize':
            case 'requestPermissions':
              return true;
            case 'cancelAll':
              cancelCalls++;
              if (!refuseClear) pending.clear();
              return null;
            case 'pendingNotificationRequests':
              return pending.values
                  .map(
                    (p) => {
                      'id': p['id'],
                      'title': p['title'],
                      'body': p['body'],
                      'payload': '',
                    },
                  )
                  .toList();
            case 'zonedSchedule':
              final args = Map<dynamic, dynamic>.from(call.arguments as Map);
              pending[args['id'] as int] = args;
              return null;
            default:
              throw MissingPluginException(call.method);
          }
        });
    await NotificationService.init();
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    final b = await session.authService.register(
      username: 'userB',
      email: 'b@example.test',
      password: 'secret123',
    );
    bId = b.id;
    service = AssetService(db, currentUserId: session.getCurrentUserId);
    // Stale system reminder from a previous account, not fabricated app state.
    await NotificationService.syncNow([
      ExpiringAssetRef(
        assetId: 999,
        name: 'A private asset',
        expireAt: DateTime.now().add(const Duration(days: 90)),
      ),
    ]);
    expect(pending, isNotEmpty);
  });
  tearDown(() async {
    await db.close();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // Route builders can mount HomePage, which starts a process-static queue.
      // Mount in the real zone too, not just the preceding login tap.
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    });
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  /// 首页自动排程现在失败后会隔 800ms 自动再试一次；测试要等这一轮走完
  /// 才看得到失败横幅或「重试提醒」。
  Future<void> settleAutoRetry(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1000)),
    );
    await flush(tester);
  }

  Future<GoRouter> show(
    WidgetTester tester,
    Widget page, {
    bool realHome = false,
  }) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/page',
      routes: [
        GoRoute(path: '/page', builder: (_, _) => page),
        GoRoute(
          path: '/',
          builder: (_, _) => realHome
              ? const HomePage()
              : const Scaffold(body: Text('home destination')),
        ),
        GoRoute(
          path: '/login',
          builder: (_, _) => const Scaffold(body: Text('login destination')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.runAsync(
      () => tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            sessionManagerProvider.overrideWithValue(session),
            assetServiceProvider.overrideWithValue(service),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      ),
    );
    await flush(tester);
    return router;
  }

  testWidgets(
    'real login to home route keeps B authenticated while automatic cleanup failure remains visible',
    (tester) async {
      final router = await show(tester, const LoginPage(), realHome: true);
      await tester.enterText(find.byType(TextFormField).at(0), 'userB');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret123');
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('登录')));
      await flush(tester);
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(find.byType(HomePage), findsOneWidget);
      expect(await session.getCurrentUserId(), bId);
      expect(pending, isNotEmpty);
      expect(find.textContaining('旧提醒可能仍在排程'), findsOneWidget);
      expect(find.textContaining('登录失败'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final origin in ['login', 'register', 'home']) {
    testWidgets(
      '$origin retry cannot borrow a later same-account session for side effects',
      (tester) async {
        String? signedInId;
        if (origin == 'home') {
          refuseClear = true;
          await tester.runAsync(
            () => session.saveUserSession(bId, password: 'secret123'),
          );
          await show(tester, const HomePage());
          await settleAutoRetry(tester);
          signedInId = bId;
        } else if (origin == 'login') {
          await show(tester, const LoginPage());
          await tester.enterText(find.byType(TextFormField).at(0), 'userB');
          await tester.enterText(find.byType(TextFormField).at(1), 'secret123');
          refuseClear = true;
          await tester.runAsync(() => tester.tap(find.text('登录')));
          await flush(tester);
          signedInId = bId;
        } else {
          await show(tester, const RegisterPage());
          final fields = find.byType(TextFormField);
          await tester.enterText(fields.at(0), 'newUser');
          await tester.enterText(fields.at(1), 'new@example.test');
          await tester.enterText(fields.at(3), 'secret123');
          await tester.enterText(fields.at(4), 'secret123');
          refuseClear = true;
          await tester.runAsync(() => tester.tap(find.text('注册')));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 500)),
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(find.text('请保存你的恢复码'), findsOneWidget);
          expect(await session.getCurrentUserId(), isNull);
          await tester.runAsync(() => tester.tap(find.text('我已保存')));
          await flush(tester);
          signedInId = await session.getCurrentUserId();
        }
        final retryLabel = origin == 'home' ? '重试提醒' : '重试清理';
        expect(find.text(retryLabel), findsOneWidget);
        refuseClear = false;
        final next = SessionManager(db);
        await tester.runAsync(
          () => next.saveUserSession(signedInId!, password: 'secret123'),
        );
        final currentService = AssetService(
          db,
          currentUserId: next.getCurrentUserId,
        );
        await currentService.createStoredValueAsset(
          platformId: 1,
          name: 'new session legitimate asset',
          initialBalance: 20,
          effectiveUntil: DateTime.now().add(const Duration(days: 90)),
        );
        await tester.runAsync(
          () => NotificationService.syncFor(currentService),
        );
        final before = Map<int, Map<dynamic, dynamic>>.from(pending);
        final cancelsBefore = cancelCalls;
        await tester.runAsync(() => tester.tap(find.text(retryLabel)));
        await flush(tester);
        expect(await next.getCurrentUserId(), signedInId);
        expect(pending, before);
        expect(cancelCalls, cancelsBefore);
        expect(find.text('会话已变更，此重试已失效；请在当前账户重新操作'), findsOneWidget);
        expect(find.text(retryLabel), findsNothing);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final sameAccount in [false, true]) {
    testWidgets(
      'old logout retry expires after ${sameAccount ? 'same-account re-login' : 'account replacement'} without touching new session or reminders',
      (tester) async {
        await tester.runAsync(
          () => session.saveUserSession(bId, password: 'secret123'),
        );
        await service.createStoredValueAsset(
          platformId: 1,
          name: 'B legitimate asset',
          initialBalance: 20,
          effectiveUntil: DateTime.now().add(const Duration(days: 90)),
        );
        await tester.runAsync(() => NotificationService.syncFor(service));
        await show(tester, const SettingsPage());
        refuseClear = true;
        await tester.runAsync(() => tester.tap(find.text('退出登录')));
        await tester.pumpAndSettle();
        await tester.runAsync(() => tester.tap(find.text('确定')));
        await flush(tester);
        expect(await session.getCurrentUserId(), isNull);
        expect(find.text('重试清理'), findsOneWidget);
        refuseClear = false;
        final newSession = SessionManager(db);
        final newId = sameAccount
            ? bId
            : (await session.authService.register(
                username: 'userC',
                email: 'c@example.test',
                password: 'secret123',
              )).id;
        await tester.runAsync(
          () => newSession.saveUserSession(newId, password: 'secret123'),
        );
        final currentService = AssetService(
          db,
          currentUserId: newSession.getCurrentUserId,
        );
        if (!sameAccount) {
          await currentService.createStoredValueAsset(
            platformId: 1,
            name: 'C legitimate asset',
            initialBalance: 30,
            effectiveUntil: DateTime.now().add(const Duration(days: 90)),
          );
        }
        await tester.runAsync(
          () => NotificationService.syncFor(currentService),
        );
        final before = Map<int, Map<dynamic, dynamic>>.from(pending);
        expect(before, isNotEmpty);
        final cancelsBefore = cancelCalls;
        await tester.runAsync(() => tester.tap(find.text('重试清理')));
        await flush(tester);
        expect(await newSession.getCurrentUserId(), newId);
        expect(pending, before);
        expect(cancelCalls, cancelsBefore);
        expect(find.text('会话已变更，此重试已失效；请在当前账户重新操作'), findsOneWidget);
        expect(find.text('重试清理'), findsNothing);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'home automatically exposes sync failure and retry rebuilds only B reminders',
    (tester) async {
      refuseClear = true;
      expect(
        await tester.runAsync(
          () => session.saveUserSession(bId, password: 'secret123'),
        ),
        isFalse,
      );
      await service.createStoredValueAsset(
        platformId: 1,
        name: 'B legitimate asset',
        initialBalance: 20,
        effectiveUntil: DateTime.now().add(const Duration(days: 90)),
      );
      await show(tester, const HomePage());
      await settleAutoRetry(tester);
      expect(await session.getCurrentUserId(), bId);
      expect(find.textContaining('提醒更新失败'), findsOneWidget);
      expect(find.text('重试提醒'), findsOneWidget);
      refuseClear = false;
      await tester.runAsync(() => tester.tap(find.text('重试提醒')));
      await flush(tester);
      expect(pending, isNotEmpty);
      expect(
        pending.values.every(
          (p) => (p['body'] as String).contains('B legitimate asset'),
        ),
        isTrue,
      );
      expect(await session.getCurrentUserId(), bId);
      expect(find.text('提醒已更新'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'registration preserves new login and recovery flow while cleanup failure is retryable',
    (tester) async {
      final router = await show(tester, const RegisterPage());
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'newUser');
      await tester.enterText(fields.at(1), 'new@example.test');
      await tester.enterText(fields.at(2), 'New User');
      await tester.enterText(fields.at(3), 'secret123');
      await tester.enterText(fields.at(4), 'secret123');
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('注册')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('请保存你的恢复码'), findsOneWidget);
      final newId = (await session.authService.getUserByUsername(
        'newUser',
      ))!.id;
      expect(await session.getCurrentUserId(), isNull);
      expect(
        cancelCalls,
        1,
        reason: 'only the setup reminder sync has cleared notifications',
      );
      expect(newId, isNot(bId));
      await tester.runAsync(() => tester.tap(find.text('我已保存')));
      await flush(tester);
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(find.textContaining('注册成功，但通知清理失败'), findsOneWidget);
      expect(find.textContaining('注册失败'), findsNothing);
      refuseClear = false;
      await tester.runAsync(() => tester.tap(find.text('重试清理')));
      await flush(tester);
      expect(pending, isEmpty);
      expect(await session.getCurrentUserId(), newId);
      expect(find.text('通知已清理'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'login cleanup retry preserves B reminders already rebuilt by home in the same session',
    (tester) async {
      await show(tester, const LoginPage());
      await tester.enterText(find.byType(TextFormField).at(0), 'userB');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret123');
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('登录')));
      await flush(tester);
      expect(find.text('重试清理'), findsOneWidget);
      await service.createStoredValueAsset(
        platformId: 1,
        name: 'B legitimate asset',
        initialBalance: 20,
        effectiveUntil: DateTime.now().add(const Duration(days: 90)),
      );
      refuseClear = false;
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      expect(pending, isNotEmpty);
      await tester.runAsync(() => tester.tap(find.text('重试清理')));
      await flush(tester);
      expect(await session.getCurrentUserId(), bId);
      expect(pending, isNotEmpty);
      expect(
        pending.values.every(
          (p) => (p['body'] as String).contains('B legitimate asset'),
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'login succeeds as B while refused A cleanup is visible and retryable',
    (tester) async {
      final router = await show(tester, const LoginPage());
      await tester.enterText(find.byType(TextFormField).at(0), 'userB');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret123');
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('登录')));
      await flush(tester);
      expect(await session.getCurrentUserId(), bId);
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(pending, isNotEmpty);
      expect(find.textContaining('登录成功，但通知清理失败'), findsOneWidget);
      expect(find.text('重试清理'), findsOneWidget);
      refuseClear = false;
      await tester.runAsync(() => tester.tap(find.text('重试清理')));
      await flush(tester);
      expect(pending, isEmpty);
      expect(await session.getCurrentUserId(), bId);
      expect(find.text('通知已清理'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
