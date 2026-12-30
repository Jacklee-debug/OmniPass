import 'dart:async';

import 'package:omnipass/core/security/secure_storage_service.dart';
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
import 'package:omnipass/app/router.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/auth/presentation/login_page.dart';
import 'package:omnipass/features/auth/presentation/register_page.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/features/settings/presentation/settings_page.dart';

import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  late AppDatabase db;
  late ProviderContainer container;
  late SessionManager session;

  late _TrackingPreferences store;
  late String userId;
  final pending = <int, Map<dynamic, dynamic>>{};
  var refuseClear = false;
  Completer<void>? clearStarted;
  Completer<void>? clearRelease;
  var pluginWrites = 0;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    store = _TrackingPreferences(
      await SharedPreferencesStorePlatform.instance.getAll(),
    );
    SharedPreferencesStorePlatform.instance = store;
    pending.clear();
    refuseClear = false;
    pluginWrites = 0;
    clearStarted = null;
    clearRelease = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'initialize':
            case 'requestPermissions':
              return true;
            case 'cancelAll':
              pluginWrites++;
              if (clearRelease != null) {
                clearStarted!.complete();
                await clearRelease!.future;
                clearRelease = null;
              }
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
              pluginWrites++;
              final args = Map<dynamic, dynamic>.from(call.arguments as Map);
              pending[args['id'] as int] = args;
              return null;
            default:
              throw MissingPluginException(call.method);
          }
        });
    await NotificationService.init();
    db = AppDatabase.test(NativeDatabase.memory());
    // Only replace the database: exercise the production manager factory.
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    session = container.read(sessionManagerProvider);

    userId = (await session.authService.register(
      username: 'userA',
      email: 'a@example.test',
      password: 'secret123',
    )).id;
    await NotificationService.syncNow([
      ExpiringAssetRef(
        assetId: 999,
        name: 'previous private reminder',
        expireAt: DateTime.now().add(const Duration(days: 90)),
      ),
    ]);
    expect(pending, isNotEmpty);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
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

  Future<void> show(WidgetTester tester, Widget page) async {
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
          builder: (_, _) => const Scaffold(body: Text('home')),
        ),
        GoRoute(
          path: '/login',
          builder: (_, _) => const Scaffold(body: Text('login')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.runAsync(
      () => tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      ),
    );
    await flush(tester);
  }

  Future<void> register(WidgetTester tester) async {
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'newUser');
    await tester.enterText(fields.at(1), 'new@example.test');
    await tester.enterText(fields.at(3), 'secret123');
    await tester.enterText(fields.at(4), 'secret123');
    await tester.runAsync(() => tester.tap(find.text('注册')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<GoRouter> showRegistration(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = container.read(appRouterProvider);
    await tester.runAsync(
      () => tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      ),
    );
    await flush(tester);
    await tester.runAsync(() => tester.tap(find.text('注册新账号')));
    await flush(tester);
    return router;
  }

  Future<void> boundedDrain(WidgetTester tester) async {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets(
    'unmount during final eligibility read never commits session or notifications',
    (tester) async {
      late _FinalEligibilityBackend backend;
      await tester.runAsync(() async {
        backend = _FinalEligibilityBackend();
      });
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      await showRegistration(tester);
      await register(tester);
      final beforePlugin = pluginWrites;
      await tester.runAsync(() async {
        await tester.tap(find.text('我已保存'));
        await backend.started.future;
      });
      await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.runAsync(() async {
        backend.release.complete();
      });
      await boundedDrain(tester);
      expect(store.sessionWrites, 0);
      expect(pluginWrites, beforePlugin);
      expect(await session.getCurrentUserId(), isNull);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final boundary in [
    'constructor',
    'provider',
    'remove-false',
    'remove-throw',
  ]) {
    testWidgets('stale confirmed session write fails closed after $boundary', (
      tester,
    ) async {
      final router = await showRegistration(tester);
      await tester.runAsync(() async {
        store.sessionWriteStarted = Completer<void>();
        store.sessionWriteRelease = Completer<void>();
      });
      if (boundary.startsWith('remove-')) {
        store.sessionRemoveFault = boundary.substring(7);
      }
      final beforePlugin = pluginWrites;
      late Future<void> failure;
      await tester.runAsync(() async {
        final old = session.register(
          username: 'pending',
          email: 'pending@example.test',
          password: 'secret123',
          confirmRecovery: (_) async => true,
        );
        failure = expectLater(old, throwsA(isA<StateError>()));
        await store.sessionWriteStarted!.future;
      });
      final fresh = boundary == 'constructor'
          ? SessionManager(db)
          : (() {
              container.invalidate(sessionManagerProvider);
              return container.read(sessionManagerProvider);
            })();
      await tester.runAsync(() async {
        store.sessionWriteRelease!.complete();
        await failure;
      });
      expect(await tester.runAsync(() => fresh.isLoggedIn()), isFalse);
      expect(pluginWrites, beforePlugin);
      await tester.runAsync(() async {
        router.refresh();
      });
      await flush(tester);
      expect(find.byType(HomePage), findsNothing);
      expect(router.routeInformationProvider.value.uri.path, isNot('/'));
      final durable = (await store.getAll())['flutter.current_user_id'];
      expect(durable, boundary.startsWith('remove-') ? isNotNull : isNull);
      expect(tester.takeException(), isNull);
      if (boundary.startsWith('remove-')) {
        store.sessionRemoveFault = null;
        await tester.runAsync(
          () => fresh.saveUserSession(userId, password: 'secret123'),
        );
        expect(await tester.runAsync(() => fresh.getCurrentUserId()), userId);
        expect(await tester.runAsync(() => fresh.isLoggedIn()), isTrue);
      }
      debugDefaultTargetPlatformOverride = null;
    });
  }

  test('old compensation preserves B already durable at readback', () async {
    final b = await session.authService.register(
      username: 'accountB',
      email: 'b@example.test',
      password: 'secret123',
    );
    store.sessionWriteStarted = Completer<void>();
    store.sessionWriteRelease = Completer<void>();
    final old = session.register(
      username: 'pending',
      email: 'pending@example.test',
      password: 'secret123',
      confirmRecovery: (_) async => true,
    );
    final failure = expectLater(old, throwsA(isA<StateError>()));
    await store.sessionWriteStarted!.future;
    final fresh = SessionManager(db);
    store.replaceAfterWrite = b.id;
    store.sessionWriteRelease!.complete();
    await failure;
    expect((await store.getAll())['flutter.current_user_id'], b.id);
    expect(
      await fresh.getCurrentUserId(),
      isNull,
      reason: 'preserving B metadata cannot manufacture a process lease',
    );
    expect(store.sessionRemoves, 0);
    await fresh.login(b.username, 'secret123');
    expect(await fresh.getCurrentUserId(), b.id);
  });

  test(
    'in-flight durable old write is never authorized by ordinary read',
    () async {
      store.sessionWriteStarted = Completer<void>();
      store.sessionWriteRelease = Completer<void>();
      store.persistBeforeRelease = true;
      final old = session.register(
        username: 'pending',
        email: 'pending@example.test',
        password: 'secret123',
        confirmRecovery: (_) async => true,
      );
      final failure = expectLater(old, throwsA(isA<StateError>()));
      await store.sessionWriteStarted!.future;
      final fresh = SessionManager(db);
      final observed = await fresh.getCurrentUserId();
      store.sessionWriteRelease!.complete();
      await failure;
      expect(observed, isNull);
      expect(await fresh.isLoggedIn(), isFalse);
    },
  );

  test(
    'expired commit is denied while notification clear is still in flight',
    () async {
      clearStarted = Completer<void>();
      clearRelease = Completer<void>();
      final old = session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
        confirmRecovery: (_) async => true,
      );
      final failure = expectLater(old, throwsA(isA<StateError>()));
      await clearStarted!.future;
      final fresh = SessionManager(db);
      final observed = await fresh.getCurrentUserId();
      clearRelease!.complete();
      await failure;
      expect(observed, isNull);
      expect(await fresh.isLoggedIn(), isFalse);
      expect((await store.getAll())['flutter.current_user_id'], isNull);
    },
  );

  test('failed B write cannot unlock unrevokeable A session', () async {
    final b = await session.authService.register(
      username: 'accountB',
      email: 'b@example.test',
      password: 'secret123',
    );
    store.sessionWriteStarted = Completer<void>();
    store.sessionWriteRelease = Completer<void>();
    store.sessionRemoveFault = 'false';
    final old = session.register(
      username: 'pending',
      email: 'p@example.test',
      password: 'secret123',
      confirmRecovery: (_) async => true,
    );
    final failure = expectLater(old, throwsA(isA<StateError>()));
    await store.sessionWriteStarted!.future;
    final fresh = SessionManager(db);
    store.sessionWriteRelease!.complete();
    await failure;
    expect(await fresh.getCurrentUserId(), isNull);
    store.refuseSessionWrites = true;
    await expectLater(
      fresh.saveUserSession(b.id, password: 'secret123'),
      throwsA(isA<StateError>()),
    );
    expect(await fresh.getCurrentUserId(), isNull);
  });

  for (final boundary in ['set-predicate', 'readback-generation']) {
    test('final commit rechecks $boundary before notifications', () async {
      store.sessionWriteStarted = Completer<void>();
      store.sessionWriteRelease = Completer<void>();
      if (boundary == 'readback-generation') {
        store.readbackStarted = Completer<void>();
        store.readbackRelease = Completer<void>();
      }
      var active = true;
      final beforePlugin = pluginWrites;
      final old = session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
        confirmRecovery: (_) async => true,
        isActive: () => active,
      );
      final failure = expectLater(old, throwsA(isA<StateError>()));
      await store.sessionWriteStarted!.future;
      if (boundary == 'set-predicate') active = false;
      store.sessionWriteRelease!.complete();
      if (boundary == 'readback-generation') {
        await store.readbackStarted!.future;
        SessionManager(db);
        store.readbackRelease!.complete();
      }
      await failure;
      expect(await session.isLoggedIn(), isFalse);
      expect((await store.getAll())['flutter.current_user_id'], isNull);
      expect(pluginWrites, beforePlugin);
    });
  }

  testWidgets(
    'password login resumes pending account with shared confirmation before session commit',
    (tester) async {
      await expectLater(
        session.register(
          username: 'newUser',
          email: 'new@example.test',
          password: 'secret123',
        ),
        throwsA(isA<RegistrationRecoveryRequired>()),
      );
      final account = (await session.authService.getUserByUsername('newUser'))!;
      await show(tester, const LoginPage());
      await tester.enterText(find.byType(TextFormField).at(0), 'newUser');
      await tester.enterText(find.byType(TextFormField).at(1), 'secret123');
      final beforePlugin = pluginWrites;
      final beforeWrites = store.sessionWrites;
      await tester.runAsync(() => tester.tap(find.text('登录')));
      await boundedDrain(tester);
      expect(find.text('请保存你的恢复码'), findsOneWidget);
      expect(await session.getCurrentUserId(), isNull);
      expect(store.sessionWrites, beforeWrites);
      expect(pluginWrites, beforePlugin);
      await tester.runAsync(() => tester.tap(find.text('我已保存')));
      await flush(tester);
      expect(await session.getCurrentUserId(), account.id);
      expect(await RecoveryCodeService.hasCode('newUser'), isTrue);
      expect(find.textContaining('登录失败'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'blocked recovery storage leaves account but zero session or notification writes',
    (tester) async {
      final backend = _DelayedRecoveryBackend();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final router = await showRegistration(tester);
      final beforePlugin = pluginWrites;
      final beforeSessionWrites = store.sessionWrites;
      await register(tester);
      expect(backend.started.isCompleted, isTrue);
      expect(await session.authService.getUserByUsername('newUser'), isNotNull);
      expect(await session.getCurrentUserId(), isNull);
      expect(store.sessionWrites, beforeSessionWrites);
      expect(pluginWrites, beforePlugin);
      await tester.runAsync(() async {
        router.refresh();
      });
      await boundedDrain(tester);
      expect(router.routeInformationProvider.value.uri.path, '/register');
      expect(find.byType(HomePage), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      final oldLease = await SessionNotificationAction.capture(
        operation: (_) async => true,
      );
      await tester.runAsync(
        () => session.saveUserSession(userId, password: 'secret123'),
      );
      expect(await oldLease.isCurrent(), isFalse);
      final beforePluginWrites = pluginWrites;
      await tester.runAsync(() async {
        backend.release.complete();
      });
      await boundedDrain(tester);
      expect(
        find.text('请保存你的恢复码'),
        findsNothing,
        reason:
            'an account replaced during storage await must not expose the old secret',
      );
      expect(await session.getCurrentUserId(), userId);
      expect(container.read(authStateProvider), isFalse);
      expect(pluginWrites, beforePluginWrites);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final boundary in ['same-account', 'constructor', 'provider']) {
    testWidgets(
      'recovery save await after $boundary does not display old secret or revoke session',
      (tester) async {
        final backend = _DelayedRecoveryBackend();
        SecureStorageService.setBackendForTesting(backend);
        addTearDown(SecureStorageService.resetBackendForTesting);
        final router = await showRegistration(tester);
        await register(tester);
        expect(backend.started.isCompleted, isTrue);
        expect(await session.getCurrentUserId(), isNull);
        final lease = await SessionNotificationAction.capture(
          operation: (_) async => true,
        );
        if (boundary == 'same-account') {
          await tester.runAsync(
            () => expectLater(
              session.login('newUser', 'secret123'),
              throwsA(isA<RegistrationRecoveryRequired>()),
            ),
          );
        } else if (boundary == 'constructor') {
          SessionManager(db);
        } else {
          container.invalidate(sessionManagerProvider);
          container.read(sessionManagerProvider);
        }
        expect(await lease.isCurrent(), isFalse);
        final beforePluginWrites = pluginWrites;
        await tester.runAsync(() async {
          backend.release.complete();
        });
        await flush(tester);
        expect(find.text('请保存你的恢复码'), findsNothing);
        expect(await session.getCurrentUserId(), isNull);
        expect(container.read(authStateProvider), isFalse);
        expect(pluginWrites, beforePluginWrites);
        await tester.runAsync(() async {
          router.refresh();
        });
        await flush(tester);
        expect(find.byType(HomePage), findsNothing);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets('real router refresh cannot bypass recovery acknowledgment', (
    tester,
  ) async {
    final router = await showRegistration(tester);
    await register(tester);
    expect(find.text('请保存你的恢复码'), findsOneWidget);
    final beforePrefs = await store.getAll();
    final beforeWrites = store.writes;
    final beforePluginWrites = pluginWrites;
    await tester.runAsync(() async {
      router.refresh();
    });
    await boundedDrain(tester);
    expect(
      router.routeInformationProvider.value.uri.path,
      '/register',
      reason: 'persisted registration session is not yet acknowledged',
    );
    expect(find.text('请保存你的恢复码'), findsOneWidget);
    expect(find.byType(HomePage), findsNothing);
    expect(container.read(authStateProvider), isFalse);
    expect(await store.getAll(), beforePrefs);
    expect(store.writes, beforeWrites);
    expect(pluginWrites, beforePluginWrites);
    await tester.runAsync(() => tester.tap(find.text('我已保存')));
    await flush(tester);
    expect(router.routeInformationProvider.value.uri.path, '/');
    expect(find.byType(HomePage), findsOneWidget);
    expect(container.read(authStateProvider), isTrue);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'unmount before confirmation never starts a blocked session write',
    (tester) async {
      await showRegistration(tester);
      store.sessionWriteStarted = Completer<void>();
      store.sessionWriteRelease = Completer<void>();
      await register(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(store.sessionWriteStarted!.isCompleted, isFalse);
      expect(await session.getCurrentUserId(), isNull);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
      store.sessionWriteRelease!.complete();
      await boundedDrain(tester);
      await (await SharedPreferences.getInstance()).reload();
      expect(await session.getCurrentUserId(), isNull);
      expect(store.sessionWrites, 0);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final fault in ['false', 'throw']) {
    testWidgets(
      'current-user removal $fault is never needed by abandoned registration',
      (tester) async {
        final router = await showRegistration(tester);
        store.sessionRemoveFault = fault;
        final beforePlugin = pluginWrites;
        await register(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(
          await session.authService.getUserByUsername('newUser'),
          isNotNull,
        );
        expect(store.sessionWrites, 0);
        final dialogContext = tester.element(find.byType(AlertDialog));
        await tester.runAsync(() async {
          Navigator.of(dialogContext).pop(null);
        });
        await flush(tester);
        await (await SharedPreferences.getInstance()).reload();
        expect(await session.getCurrentUserId(), isNull);
        expect(store.sessionRemoves, 0);
        expect(pluginWrites, beforePlugin);
        expect(find.text('注册'), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        await tester.runAsync(() async {
          router.refresh();
        });
        await flush(tester);
        expect(find.byType(HomePage), findsNothing);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final result in <bool?>[null, false]) {
    testWidgets(
      'recovery result $result leaves account unauthenticated without locking router',
      (tester) async {
        final router = await showRegistration(tester);
        await register(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        final dialogContext = tester.element(find.byType(AlertDialog));
        await tester.runAsync(() async {
          Navigator.of(dialogContext).pop(result);
        });
        await flush(tester);
        expect(container.read(authStateProvider), isFalse);
        await tester.runAsync(() async {
          router.refresh();
        });
        await flush(tester);
        expect(
          find.byType(HomePage),
          findsNothing,
          reason:
              'a non-true result cannot be converted into authentication by refresh',
        );
        expect(router.routeInformationProvider.value.uri.path, '/register');
        expect(await session.getCurrentUserId(), isNull);
        await tester.runAsync(() async {
          router.go('/login');
        });
        await flush(tester);
        expect(find.byType(LoginPage), findsOneWidget);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'protected deep link during blocked recovery never mounts home or writes session',
    (tester) async {
      final backend = _DelayedRecoveryBackend();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final router = await showRegistration(tester);
      final beforePlugin = pluginWrites;
      await register(tester);
      expect(backend.started.isCompleted, isTrue);
      await tester.runAsync(() async {
        router.go('/profile');
        router.refresh();
      });
      await boundedDrain(tester);
      await boundedDrain(tester);
      expect(router.routeInformationProvider.value.uri.path, '/login');
      await tester.runAsync(() async {
        backend.release.complete();
      });
      await flush(tester);
      expect(find.byType(HomePage), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      await (await SharedPreferences.getInstance()).reload();
      expect(await session.getCurrentUserId(), isNull);
      expect(store.sessionWrites, 0);
      expect(pluginWrites, beforePlugin);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'recovery storage failure leaves account unauthenticated and resets loading',
    (tester) async {
      final backend = _DelayedRecoveryBackend();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final router = await showRegistration(tester);
      await register(tester);
      expect(backend.started.isCompleted, isTrue);
      await tester.runAsync(() async {
        backend.release.completeError(StateError('storage unavailable'));
      });
      await flush(tester);
      expect(find.textContaining('注册失败'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(await session.getCurrentUserId(), isNull);
      expect(container.read(authStateProvider), isFalse);
      await tester.runAsync(() async {
        router.go('/login');
        router.refresh();
      });
      await flush(tester);
      expect(find.byType(LoginPage), findsOneWidget);
      await tester.runAsync(
        () => session.saveUserSession(userId, password: 'secret123'),
      );
      await tester.runAsync(() async {
        router.refresh();
      });
      await flush(tester);
      expect(find.byType(HomePage), findsOneWidget);
      expect(await session.getCurrentUserId(), userId);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final phase in ['storage', 'dialog']) {
    testWidgets('unmount during recovery $phase cannot persist a session', (
      tester,
    ) async {
      final backend = _DelayedRecoveryBackend();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final router = await showRegistration(tester);
      await register(tester);
      expect(backend.started.isCompleted, isTrue);
      if (phase == 'dialog') {
        await tester.runAsync(() async {
          backend.release.complete();
        });
        await boundedDrain(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
      }
      await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
      await boundedDrain(tester);
      expect(await session.getCurrentUserId(), isNull);
      expect(container.read(authStateProvider), isFalse);
      if (phase == 'storage') {
        await tester.runAsync(() async {
          backend.release.complete();
        });
        await boundedDrain(tester);
      }
      expect(find.byType(AlertDialog), findsNothing);
      await tester.runAsync(() async {
        router.go('/login');
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );
      });
      await flush(tester);
      expect(find.byType(LoginPage), findsOneWidget);
      await tester.runAsync(
        () => session.saveUserSession(userId, password: 'secret123'),
      );
      await tester.runAsync(() async {
        router.refresh();
      });
      await flush(tester);
      expect(find.byType(HomePage), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  for (final boundary in [
    'switch-B',
    'same-account',
    'constructor',
    'provider',
  ]) {
    testWidgets(
      'old recovery confirmation after $boundary neither blocks nor alters valid session',
      (tester) async {
        final router = await showRegistration(tester);
        await register(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        final oldConfirm = tester
            .widget<TextButton>(find.widgetWithText(TextButton, '我已保存'))
            .onPressed!;
        expect(await session.getCurrentUserId(), isNull);
        final oldLease = await SessionNotificationAction.capture(
          operation: (_) async => true,
        );
        SessionManager active = session;
        if (boundary == 'switch-B') {
          await tester.runAsync(
            () => session.saveUserSession(userId, password: 'secret123'),
          );
        } else if (boundary == 'same-account') {
          await tester.runAsync(
            () => expectLater(
              session.login('newUser', 'secret123'),
              throwsA(isA<RegistrationRecoveryRequired>()),
            ),
          );
        } else if (boundary == 'constructor') {
          active = SessionManager(db);
        } else {
          container.invalidate(sessionManagerProvider);
          active = container.read(sessionManagerProvider);
        }
        expect(await oldLease.isCurrent(), isFalse);
        final expectedId = boundary == 'switch-B' ? userId : null;
        final beforePrefs = await store.getAll();
        final beforeWrites = store.writes;
        final beforePluginWrites = pluginWrites;
        await tester.runAsync(() async {
          oldConfirm();
        });
        await flush(tester);
        expect(
          container.read(authStateProvider),
          isFalse,
          reason: 'an expired true result is not a new-session acknowledgement',
        );
        expect(await active.getCurrentUserId(), expectedId);
        expect(await store.getAll(), beforePrefs);
        expect(store.writes, beforeWrites);
        expect(pluginWrites, beforePluginWrites);
        await tester.runAsync(() async {
          router.refresh();
        });
        await flush(tester);
        expect(
          router.routeInformationProvider.value.uri.path,
          boundary == 'switch-B' ? '/' : '/register',
        );
        expect(
          find.byType(HomePage),
          boundary == 'switch-B' ? findsOneWidget : findsNothing,
        );
        expect(await active.getCurrentUserId(), expectedId);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  for (final boundary in [
    'switch-B',
    'same-account',
    'constructor',
    'provider',
  ]) {
    testWidgets(
      'expired recovery flow cannot authorize on $boundary router refresh',
      (tester) async {
        final router = await showRegistration(tester);
        await register(tester);
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(await session.getCurrentUserId(), isNull);
        final lease = await SessionNotificationAction.capture(
          operation: (_) async => true,
        );
        if (boundary == 'switch-B') {
          await tester.runAsync(
            () => session.saveUserSession(userId, password: 'secret123'),
          );
        } else if (boundary == 'same-account') {
          await tester.runAsync(
            () => expectLater(
              session.login('newUser', 'secret123'),
              throwsA(isA<RegistrationRecoveryRequired>()),
            ),
          );
        } else if (boundary == 'constructor') {
          SessionManager(db);
        } else {
          container.invalidate(sessionManagerProvider);
          container.read(sessionManagerProvider);
        }
        expect(await lease.isCurrent(), isFalse);
        final beforeSessionId = await session.getCurrentUserId();
        await tester.runAsync(() async {
          router.refresh();
        });
        await boundedDrain(tester);
        expect(
          router.routeInformationProvider.value.uri.path,
          boundary == 'switch-B' ? '/' : '/register',
        );
        expect(
          find.byType(HomePage),
          boundary == 'switch-B' ? findsOneWidget : findsNothing,
        );
        expect(find.byType(AlertDialog), findsNothing);
        expect(container.read(authStateProvider), isFalse);
        expect(await session.getCurrentUserId(), beforeSessionId);
        expect(beforeSessionId, boundary == 'switch-B' ? userId : null);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'real router restores valid session and retains authenticated and login guards',
    (tester) async {
      await tester.runAsync(
        () => session.saveUserSession(userId, password: 'secret123'),
      );
      tester.view.physicalSize = const Size(1600, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = container.read(appRouterProvider);
      expect(container.read(authStateProvider), isFalse);
      await tester.runAsync(
        () => tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        ),
      );
      await flush(tester);
      expect(
        find.byType(HomePage),
        findsOneWidget,
        reason:
            'persisted valid sessions must restore even when auth notifier is false',
      );
      for (final path in ['/register', '/login', '/forgot-password']) {
        await tester.runAsync(() async {
          router.go(path);
          router.refresh();
        });
        await flush(tester);
        expect(router.routeInformationProvider.value.uri.path, '/');
        expect(find.byType(HomePage), findsOneWidget);
        expect(find.byType(RegisterPage), findsNothing);
      }
      await tester.runAsync(() => session.logout());
      await tester.runAsync(() async {
        router.go('/profile');
        router.refresh();
      });
      await flush(tester);
      expect(router.routeInformationProvider.value.uri.path, '/login');
      expect(find.byType(LoginPage), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'production router keeps recovery dialog until saved then routes home with retryable failure',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = container.read(appRouterProvider);
      final authChanges = <bool>[];
      final subscription = container.listen<bool>(authStateProvider, (_, next) {
        authChanges.add(next);
      });
      addTearDown(subscription.close);
      await tester.runAsync(
        () => tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        ),
      );
      await flush(tester);
      expect(find.byType(LoginPage), findsOneWidget);
      await tester.runAsync(() => tester.tap(find.text('注册新账号')));
      await flush(tester);
      expect(router.routeInformationProvider.value.uri.path, '/register');
      expect(find.byType(RegisterPage), findsOneWidget);
      refuseClear = true;
      await register(tester);
      // The registering page intentionally keeps its progress spinner beneath
      // the modal, so use bounded pumps rather than pumpAndSettle here.
      await tester.runAsync(() async {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(await RecoveryCodeService.hasCode('newUser'), isTrue);
      final registeredId = (await session.authService.getUserByUsername(
        'newUser',
      ))!.id;
      expect(await session.getCurrentUserId(), isNull);
      expect(store.sessionWrites, 0);
      expect(registeredId, isNot(userId));
      expect(
        find.text('请保存你的恢复码'),
        findsOneWidget,
        reason:
            'production redirect must not remove the one-time recovery dialog',
      );
      expect(
        container.read(authStateProvider),
        isFalse,
        reason: 'router refresh must wait for recovery acknowledgment',
      );
      expect(authChanges, isEmpty);
      expect(router.routeInformationProvider.value.uri.path, '/register');
      expect(find.byType(HomePage), findsNothing);
      final code = tester
          .widgetList<Text>(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(Text),
            ),
          )
          .map((text) => text.data)
          .whereType<String>()
          .singleWhere(
            (text) =>
                RegExp(r'^[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}$').hasMatch(text),
          );
      expect(await RecoveryCodeService.verify('newUser', code), isTrue);
      // A router/frame drain alone must not dismiss the one-time secret.
      await tester.runAsync(() => tester.pump());
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(code), findsOneWidget);
      await tester.runAsync(() => tester.tap(find.text('我已保存')));
      await flush(tester);
      expect(authChanges, [true]);
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(find.byType(HomePage), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(await session.getCurrentUserId(), registeredId);
      expect(find.textContaining('旧提醒可能仍在排程'), findsOneWidget);
      // Home's automatic failure may supersede the registration snackbar;
      // both use the same session-scoped notification-only retry contract.
      final retry = find.text('重试提醒').evaluate().isNotEmpty
          ? find.text('重试提醒')
          : find.text('重试清理');
      expect(retry, findsOneWidget);
      refuseClear = false;
      await tester.runAsync(() => tester.tap(retry));
      await flush(tester);
      expect(pending, isEmpty);
      expect(await session.getCurrentUserId(), registeredId);
      expect(find.textContaining('注册失败'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'production recovery dialog ignores system back until explicit saved acknowledgment',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final router = container.read(appRouterProvider);
      await tester.runAsync(
        () => tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        ),
      );
      await flush(tester);
      await tester.runAsync(() => tester.tap(find.text('注册新账号')));
      await flush(tester);
      await register(tester);
      expect(find.text('请保存你的恢复码'), findsOneWidget);
      await tester.runAsync(() => tester.binding.handlePopRoute());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      });
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text('请保存你的恢复码'),
        findsOneWidget,
        reason: 'back is not a saved acknowledgment',
      );
      expect(container.read(authStateProvider), isFalse);
      expect(router.routeInformationProvider.value.uri.path, '/register');
      await tester.runAsync(() => tester.tap(find.text('我已保存')));
      await flush(tester);
      expect(container.read(authStateProvider), isTrue);
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(find.byType(HomePage), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  test(
    'rebuilt manager supports register login same-A re-login and logout',
    () async {
      container.invalidate(sessionManagerProvider);
      final rebuilt = container.read(sessionManagerProvider);
      final registered = await rebuilt.register(
        username: 'freshUser',
        email: 'fresh@example.test',
        password: 'secret123',
        confirmRecovery: (_) async => true,
      );
      expect(await rebuilt.getCurrentUserId(), registered.id);
      expect(rebuilt.sessionNotificationsCleared, isTrue);
      expect(await rebuilt.sessionNotificationAction!.isCurrent(), isTrue);
      expect(await rebuilt.logout(), isTrue);
      expect(await rebuilt.getCurrentUserId(), isNull);
      expect((await rebuilt.login('userA', 'secret123')).id, userId);
      final firstLogin = rebuilt.sessionNotificationAction!;
      expect(await firstLogin.isCurrent(), isTrue);
      expect(await firstLogin.run(), isTrue);
      expect((await rebuilt.login('userA', 'secret123')).id, userId);
      expect(await firstLogin.isCurrent(), isFalse);
      expect(await rebuilt.sessionNotificationAction!.isCurrent(), isTrue);
      expect(await rebuilt.sessionNotificationAction!.run(), isTrue);
      expect(await rebuilt.getCurrentUserId(), userId);
      expect(await rebuilt.logout(), isTrue);
      expect(await rebuilt.getCurrentUserId(), isNull);
    },
  );

  for (final boundary in ['constructor', 'provider']) {
    for (final origin in ['login', 'register', 'home', 'logout']) {
      testWidgets(
        '$boundary rebuild alone expires old $origin retry with zero writes',
        (tester) async {
          refuseClear = true;
          if (origin == 'home' || origin == 'logout') {
            await tester.runAsync(
              () => session.saveUserSession(userId, password: 'secret123'),
            );
            await show(
              tester,
              origin == 'home' ? const HomePage() : const SettingsPage(),
            );
            if (origin == 'home') {
              // 首页自动排程失败后会隔 800ms 自动重试一次，等这一轮走完再看横幅。
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 1000)),
              );
              await flush(tester);
            }
            if (origin == 'logout') {
              await tester.runAsync(() => tester.tap(find.text('退出登录')));
              await tester.pumpAndSettle();
              await tester.runAsync(() => tester.tap(find.text('确定')));
              await flush(tester);
            }
          } else if (origin == 'login') {
            await show(tester, const LoginPage());
            await tester.enterText(find.byType(TextFormField).at(0), 'userA');
            await tester.enterText(
              find.byType(TextFormField).at(1),
              'secret123',
            );
            await tester.runAsync(() => tester.tap(find.text('登录')));
            await flush(tester);
          } else {
            await show(tester, const RegisterPage());
            await register(tester);
            expect(find.text('请保存你的恢复码'), findsOneWidget);
            await tester.runAsync(() => tester.tap(find.text('我已保存')));
            await flush(tester);
          }
          final retry = origin == 'home' ? '重试提醒' : '重试清理';
          expect(find.text(retry), findsOneWidget);
          final beforePending = Map<int, Map<dynamic, dynamic>>.from(pending);
          final beforePrefs = await store.getAll();
          final beforeWrites = store.writes;
          final beforePluginWrites = pluginWrites;
          final beforeId = await session.getCurrentUserId();
          final oldAction = session.sessionNotificationAction;
          late SessionManager rebuilt;
          // No saveUserSession/logout/login after reconstruction.
          if (boundary == 'provider') {
            container.invalidate(sessionManagerProvider);
            rebuilt = container.read(sessionManagerProvider);
          } else {
            rebuilt = SessionManager(db);
          }
          expect(rebuilt, isNot(same(session)));
          expect(
            store.writes,
            beforeWrites,
            reason: 'construction is read-only',
          );
          expect(
            pluginWrites,
            beforePluginWrites,
            reason: 'construction is synchronous invalidation only',
          );
          // Click the actual surviving snackbar before inspecting its lease.
          await tester.runAsync(() => tester.tap(find.text(retry)));
          await flush(tester);
          expect(
            pluginWrites,
            beforePluginWrites,
            reason: 'expired retry cannot cancel or schedule',
          );
          expect(
            store.writes,
            beforeWrites,
            reason: 'expired retry cannot set/remove/clear preferences',
          );
          expect(await store.getAll(), beforePrefs);
          expect(await rebuilt.getCurrentUserId(), beforeId);
          expect(pending, beforePending);
          expect(find.text('会话已变更，此重试已失效；请在当前账户重新操作'), findsOneWidget);
          expect(find.text(retry), findsNothing);
          if (origin == 'login' || origin == 'register') {
            expect(await oldAction!.isCurrent(), isFalse);
          }
          expect(tester.takeException(), isNull);
          debugDefaultTargetPlatformOverride = null;
        },
      );
    }
  }
}

class _FinalEligibilityBackend implements SecureStorageBackend {
  final data = <String, String>{};
  final started = Completer<void>();
  final release = Completer<void>();
  bool armed = false;
  @override
  Future<String?> read(String key) async {
    if (armed && key.startsWith('registration_pending:')) {
      armed = false;
      started.complete();
      await release.future;
    }
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    data.remove(key);
    if (key.startsWith('registration_pending:')) armed = true;
  }

  @override
  Future<void> deleteAll() async {
    data.clear();
  }
}

class _DelayedRecoveryBackend implements SecureStorageBackend {
  final data = <String, String>{};
  final started = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async {
    if (key == 'recovery_code_hash:newUser') {
      started.complete();
      await release.future;
    }
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    data.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    data.clear();
  }
}

class _TrackingPreferences extends InMemorySharedPreferencesStore {
  _TrackingPreferences(super.values) : super.withData();
  int writes = 0;
  int sessionWrites = 0;
  int sessionRemoves = 0;
  String? sessionRemoveFault;
  Completer<void>? sessionWriteStarted;
  Completer<void>? sessionWriteRelease;
  bool persistBeforeRelease = false;
  bool refuseSessionWrites = false;
  String? replaceAfterWrite;
  Completer<void>? readbackStarted;
  Completer<void>? readbackRelease;
  bool readbackArmed = false;

  @override
  Future<Map<String, Object>> getAll() async {
    if (readbackArmed) {
      readbackArmed = false;
      readbackStarted!.complete();
      await readbackRelease!.future;
    }
    return super.getAll();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    writes++;
    if (key == 'flutter.current_user_id') sessionWrites++;
    if (key == 'flutter.current_user_id' && refuseSessionWrites) return false;
    if (key == 'flutter.current_user_id' && sessionWriteRelease != null) {
      if (persistBeforeRelease) await super.setValue(valueType, key, value);
      sessionWriteStarted!.complete();
      await sessionWriteRelease!.future;
      sessionWriteRelease = null;
      await super.setValue(valueType, key, value);
      if (replaceAfterWrite != null) {
        await super.setValue(valueType, key, replaceAfterWrite!);
      }
      if (readbackRelease != null) readbackArmed = true;
      return true;
    }
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    writes++;
    if (key == 'flutter.current_user_id') {
      sessionRemoves++;
      if (sessionRemoveFault == 'false') return false;
      if (sessionRemoveFault == 'throw') throw StateError('remove failed');
    }
    return super.remove(key);
  }

  @override
  Future<bool> clear() async {
    writes++;
    return super.clear();
  }
}
