import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/router.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'support/auth_secure_storage_backend.dart';

class _Database extends AppDatabase {
  _Database() : super.test(NativeDatabase.memory());
  User? substituteLogin;
  Completer<void>? closeStarted;
  Completer<void>? closeRelease;
  Future<void>? _closing;
  @override
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    closeStarted?.complete();
    await closeRelease?.future;
    await super.close();
  }

  @override
  Future<User?> getUserByUsername(String username) async =>
      substituteLogin ?? await super.getUserByUsername(username);
}

class _Preferences extends InMemorySharedPreferencesStore {
  _Preferences() : super.withData({'flutter.auto_backup': false});
  String? writeFailure;
  int mutations = 0;

  Future<void> seed(String id) =>
      super.setValue('String', 'flutter.current_user_id', id).then((_) {});

  Future<bool>? failure() {
    mutations++;
    if (writeFailure == 'false') return Future.value(false);
    if (writeFailure == 'throw') {
      return Future.error(StateError('disk unavailable'));
    }
    return null;
  }

  @override
  Future<bool> setValue(String type, String key, Object value) =>
      failure() ?? super.setValue(type, key, value);
  @override
  Future<bool> remove(String key) => failure() ?? super.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Database db;
  late SessionManager session;
  late _Preferences preferences;
  late MockSecureStorageBackend secrets;
  late User user;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = _Preferences();
    SharedPreferencesStorePlatform.instance = preferences;
    secrets = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(secrets);
    db = _Database();
    session = SessionManager(db);
    user = await session.authService.register(
      username: 'cold-account',
      email: 'cold@example.test',
      password: 'secret123',
    );
    await RecoveryCodeService.save(user.username, 'AAAA-BBBB-CCCC-DDDD');
    await preferences.seed(user.id);
    preferences.mutations = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async =>
              call.method == 'pendingNotificationRequests' ? [] : true,
        );
  });

  tearDown(() async {
    preferences.writeFailure = null;
    await session.logout();
    await db.close();
    SecureStorageService.resetBackendForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          null,
        );
  });

  test(
    'password login commits one process lease preserved by manager rebuild',
    () async {
      await expectLater(
        session.login(user.username, 'incorrect'),
        throwsException,
      );
      expect(await session.getCurrentUserId(), isNull);
      await session.login(user.username, 'secret123');
      expect(await session.getCurrentUserId(), user.id);
      final rebuilt = SessionManager(db);
      expect(await rebuilt.getCurrentUserId(), user.id);
      await rebuilt.login(user.username, 'secret123');
      expect(await rebuilt.getCurrentUserId(), user.id);
    },
  );

  test('bare public session save cannot publish a confirmed account', () async {
    await expectLater(
      session.saveUserSession(user.id),
      throwsA(isA<StateError>()),
    );
    expect(await session.getCurrentUserId(), isNull);
    expect(preferences.mutations, 0);
  });

  for (final fault in ['false', 'throw']) {
    test('logout revokes before failed $fault durable removal', () async {
      await session.login(user.username, 'secret123');
      expect(await session.getCurrentUserId(), user.id);
      preferences.writeFailure = fault;
      final logout = session.logout();
      if (fault == 'throw') {
        await expectLater(logout, throwsA(isA<StateError>()));
      } else {
        await logout;
      }
      expect((await preferences.getAll())['flutter.current_user_id'], user.id);
      expect(await session.getCurrentUserId(), isNull);
      expect(await SessionManager(db).isLoggedIn(), isFalse);
      preferences.writeFailure = null;
      await session.login(user.username, 'secret123');
      expect(await session.getCurrentUserId(), user.id);
    });
  }

  test(
    'a failed replacement cannot restore the previously authenticated account',
    () async {
      await session.login(user.username, 'secret123');
      final other = await session.authService.register(
        username: 'other-account',
        email: 'other@example.test',
        password: 'secret123',
      );
      preferences.writeFailure = 'throw';
      await expectLater(
        session.saveUserSession(other.id, password: 'secret123'),
        throwsA(isA<StateError>()),
      );
      expect((await preferences.getAll())['flutter.current_user_id'], user.id);
      expect(
        await session.getCurrentUserId(),
        isNull,
        reason:
            'replacement admission revoked A; durable rollback cannot revive A',
      );
    },
  );

  test('missing-row cleanup revokes even if durable removal fails', () async {
    await session.login(user.username, 'secret123');
    await db.customStatement('DELETE FROM users WHERE id = ?', [user.id]);
    preferences.writeFailure = 'false';
    expect(await session.getCurrentUser(), isNull);
    expect(
      await session.getCurrentUserId(),
      isNull,
      reason: 'missing-row cleanup cannot leave a reusable process lease',
    );
  });

  test(
    'account deletion revokes before secure-storage deletion can fail',
    () async {
      await session.login(user.username, 'secret123');
      secrets.deleteError = StateError('secret deletion unavailable');
      await expectLater(
        session.deleteAccount('secret123'),
        throwsA(isA<StateError>()),
      );
      expect(await session.getCurrentUserId(), isNull);
      expect(
        await session.authService.getUserById(user.id),
        isNotNull,
        reason: 'failed deletion must not pretend account data was removed',
      );
    },
  );

  for (final fault in ['false', 'throw']) {
    test(
      'cold metadata stays denied when every durable write $fault',
      () async {
        preferences.writeFailure = fault;
        secrets.writeError = StateError('secure writes unavailable');
        expect(await session.getCurrentUserId(), isNull);
        expect(await SessionManager(db).getCurrentUser(), isNull);
        expect(
          (await preferences.getAll())['flutter.current_user_id'],
          user.id,
        );
        expect(
          preferences.mutations,
          0,
          reason:
              'denial never depends on persisting a startup token or deletion',
        );
        await expectLater(
          session.login(user.username, 'secret123'),
          throwsA(isA<StateError>()),
        );
        expect(
          await session.getCurrentUserId(),
          isNull,
          reason: 'successful readback of an old identical ID is not a commit',
        );
      },
    );
  }

  testWidgets(
    'production router never mounts Home from cold persisted metadata',
    (tester) async {
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      var observing = true;
      var homeEverMounted = false;
      tester.binding.addPersistentFrameCallback((_) {
        if (observing && find.byType(HomePage).evaluate().isNotEmpty) {
          homeEverMounted = true;
        }
      });
      addTearDown(() {
        observing = false;
      });
      final router = container.read(appRouterProvider);
      // Even a stale UI auth boolean must not override the real service boundary.
      container.read(authStateProvider.notifier).setAuthenticated(true);
      await tester.runAsync(
        () => tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        router.go('/');
        router.refresh();
      });
      for (var frame = 0; frame < 8; frame++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(Duration.zero);
          await tester.pump();
        });
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(homeEverMounted, isFalse);
      expect(router.routeInformationProvider.value.uri.path, '/login');
      expect(find.text('登录后本设备保持登录，可在「登录与隐私」开启「冷启动时要求密码」。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
    },
  );

  test(
    'credential-checked public save binds the verified immutable identity',
    () async {
      final namesake = await session.authService.register(
        username: 'replacement-identity',
        email: 'replacement@example.test',
        password: 'different-password',
      );
      // Deterministic replacement at the second DB await: username lookup now
      // returns another immutable identity with a different valid password.
      db.substituteLogin = namesake;
      await expectLater(
        session.saveUserSession(user.id, password: 'different-password'),
        throwsA(isA<StateError>()),
      );
      expect(await session.getCurrentUserId(), isNull);
      expect(preferences.mutations, 0);
    },
  );

  test(
    'pending password resume still requires explicit recovery acknowledgement',
    () async {
      await expectLater(
        session.register(
          username: 'pending-cold',
          email: 'pending-cold@example.test',
          password: 'secret123',
          confirmRecovery: (_) async => false,
        ),
        throwsA(isA<StateError>()),
      );
      final pending = (await session.authService.getUserByUsername(
        'pending-cold',
      ))!;
      final rebuilt = SessionManager(db);
      expect(await rebuilt.getCurrentUserId(), isNull);
      await expectLater(
        rebuilt.login(
          'pending-cold',
          'incorrect',
          confirmRecovery: (_) async =>
              fail('wrong password cannot expose a recovery code'),
        ),
        throwsException,
      );
      expect(await rebuilt.getCurrentUserId(), isNull);
      final resumed = await rebuilt.login(
        'pending-cold',
        'secret123',
        confirmRecovery: (_) async {
          expect(await rebuilt.getCurrentUserId(), isNull);
          return true;
        },
      );
      expect(resumed.id, pending.id);
      expect(await rebuilt.getCurrentUserId(), pending.id);
      await preferences.seed(user.id);
      expect(
        await rebuilt.getCurrentUserId(),
        isNull,
        reason: 'old confirmed A metadata is not in an ever-authorized ID set',
      );
    },
  );

  testWidgets('ordinary background resume preserves the process lease', (
    tester,
  ) async {
    await tester.runAsync(() => session.login(user.username, 'secret123'));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(
      await tester.runAsync(() => SessionManager(db).getCurrentUserId()),
      user.id,
    );
  });

  for (final fault in ['false', 'throw']) {
    test(
      'maintenance recovery lock revokes before delayed close and $fault removal',
      () async {
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(container.dispose);
        session = container.read(sessionManagerProvider);
        await session.login(user.username, 'secret123');
        db.closeStarted = Completer<void>();
        db.closeRelease = Completer<void>();
        preferences.writeFailure = fault;
        final recovery = container
            .read(backupServiceProvider)
            .lifecycle!
            .onRecoveryFailure!()
            .then<Object?>((_) => null, onError: (Object error) => error);
        String? whileClosing;
        try {
          await db.closeStarted!.future;
          whileClosing = await session.getCurrentUserId();
        } finally {
          db.closeRelease!.complete();
        }
        final error = await recovery;
        if (fault == 'throw') expect(error, isA<StateError>());
        expect(
          whileClosing,
          isNull,
          reason:
              'recovery lock must revoke before waiting on a database close',
        );
        expect(await session.getCurrentUserId(), isNull);
        expect(
          (await preferences.getAll())['flutter.current_user_id'],
          user.id,
        );
      },
    );
  }

  test(
    'old durable ID and recovery hash are not an authentication credential',
    () async {
      expect(await session.getCurrentUserId(), isNull);
      expect(await session.getCurrentUser(), isNull);
      expect(await session.isLoggedIn(), isFalse);
      await expectLater(
        AssetService(
          db,
          currentUserId: session.getCurrentUserId,
        ).getAllAssetsWithPlatform(),
        throwsA(isA<StateError>()),
      );
      expect((await preferences.getAll())['flutter.current_user_id'], user.id);
      expect(
        preferences.mutations,
        0,
        reason: 'cold denial requires no durable cleanup',
      );
      expect(await RecoveryCodeService.hasCode(user.username), isTrue);
    },
  );
}
