import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/router.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Platform store injection is intentionally test-only; keep production deps unchanged.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

// Pause the real SQLite result at the database seam used by AuthService.
class _LookupDatabase extends AppDatabase {
  _LookupDatabase() : super.test(NativeDatabase.memory());
  Completer<void>? lookupStarted;
  Completer<void>? lookupRelease;
  bool holdLookup = false;
  int lookups = 0;

  void pauseLookup() {
    lookupStarted = Completer<void>();
    lookupRelease = Completer<void>();
    holdLookup = true;
  }

  @override
  Future<User?> getUserById(String id) async {
    lookups++;
    final result = await super.getUserById(id);
    if (holdLookup) {
      holdLookup = false;
      lookupStarted!.complete();
      await lookupRelease!.future;
    }
    return result;
  }
}

class _Preferences extends InMemorySharedPreferencesStore {
  _Preferences() : super.withData({'flutter.auto_backup': false});
  Completer<void>? setStarted;
  Completer<void>? setRelease;
  bool refuseRemove = false;
  int removes = 0;

  void pauseSet() {
    setStarted = Completer<void>();
    setRelease = Completer<void>();
  }

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key == 'flutter.current_user_id' && setRelease != null) {
      setStarted!.complete();
      await setRelease!.future;
      setRelease = null;
    }
    return super.setValue(type, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    if (key == 'flutter.current_user_id') {
      removes++;
      if (refuseRemove) return false;
    }
    return super.remove(key);
  }
}

class _Storage implements SecureStorageBackend {
  final values = <String, String>{};
  String? heldKey;
  Completer<void>? readStarted;
  Completer<void>? readRelease;

  void pauseRead(String key) {
    heldKey = key;
    readStarted = Completer<void>();
    readRelease = Completer<void>();
  }

  @override
  Future<String?> read(String key) async {
    if (key == heldKey) {
      heldKey = null;
      readStarted!.complete();
      await readRelease!.future;
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    values.clear();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _LookupDatabase db;
  late _Preferences preferences;
  late _Storage storage;
  late SessionManager session;
  int pluginWrites = 0;
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = _Preferences();
    SharedPreferencesStorePlatform.instance = preferences;
    storage = _Storage();
    SecureStorageService.setBackendForTesting(storage);
    db = _LookupDatabase();
    session = SessionManager(db);
    pluginWrites = 0;
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'initialize' ||
              call.method == 'requestPermissions') {
            return true;
          }
          if (call.method == 'pendingNotificationRequests') {
            return <Map<String, Object?>>[];
          }
          if (call.method == 'cancelAll' || call.method == 'zonedSchedule') {
            pluginWrites++;
            return null;
          }
          throw MissingPluginException(call.method);
        });
    await NotificationService.init();
  });

  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<User> account(String name) => session.authService.register(
    username: name,
    email: '$name@example.test',
    password: 'fixture-password',
  );

  Future<void> expireSameAccountWrite(
    String id,
    void Function() rebuild,
  ) async {
    preferences.pauseSet();
    preferences.refuseRemove = true;
    final saving = session.saveUserSession(id, password: 'fixture-password');
    final failure = expectLater(saving, throwsA(isA<StateError>()));
    await preferences.setStarted!.future;
    rebuild();
    preferences.setRelease!.complete();
    await failure;
    expect((await preferences.getAll())['flutter.current_user_id'], id);
    expect(await session.getCurrentUserId(), isNull);
  }

  test(
    'database lookup rejects A after rebuild and failed A revocation',
    () async {
      final a = await account('lookup-a');
      await session.saveUserSession(a.id, password: 'fixture-password');
      db.pauseLookup();
      final lookup = session.getCurrentUser();
      await db.lookupStarted!.future;
      await expireSameAccountWrite(a.id, () {
        session = SessionManager(db);
      });
      final removes = preferences.removes;
      final writes = pluginWrites;
      db.lookupRelease!.complete();
      expect(await lookup, isNull);
      expect(preferences.removes, removes);
      expect(pluginWrites, writes);
    },
  );

  test(
    'missing A lookup cannot invalidate an admitted replacement B',
    () async {
      final a = await account('missing-a');
      final b = await account('replacement-b');
      await session.saveUserSession(a.id, password: 'fixture-password');
      await db.customStatement('DELETE FROM users WHERE id = ?', [a.id]);
      db.pauseLookup();
      final lookup = session.getCurrentUser();
      await db.lookupStarted!.future;
      preferences.pauseSet();
      final replacement = session.saveUserSession(
        b.id,
        password: 'fixture-password',
      );
      final replacementResult = replacement.then<Object>(
        (value) => value,
        onError: (Object error) => error,
      );
      await preferences.setStarted!.future;
      db.lookupRelease!.complete();
      // Flush getter continuations while B's uncancellable set is held.
      await Future<void>.delayed(Duration.zero);
      preferences.setRelease!.complete();
      expect(
        await replacementResult,
        isA<bool>(),
        reason: 'A missing-row cleanup must not invalidate the new B write',
      );
      expect(await lookup, isNull);
      expect((await preferences.getAll())['flutter.current_user_id'], b.id);
      expect(await session.getCurrentUserId(), b.id);
      expect(preferences.removes, 0);
      expect(pluginWrites, 2); // Only the two successful session publications.
    },
  );

  test(
    'ordinary authenticated getter keeps the current user and notifications',
    () async {
      final a = await account('ordinary-a');
      await session.saveUserSession(a.id, password: 'fixture-password');
      final writes = pluginWrites;
      expect((await session.getCurrentUser())?.id, a.id);
      expect(await session.isLoggedIn(), true);
      expect(preferences.removes, 0);
      expect(pluginWrites, writes);
    },
  );

  for (final transition in ['rebuild', 'same A login', 'A to B to A']) {
    test(
      'database snapshot expires on $transition even with the same final ID',
      () async {
        final a = await account('generation-a');
        final b = await account('generation-b');
        await session.saveUserSession(a.id, password: 'fixture-password');
        db.pauseLookup();
        final lookup = session.getCurrentUser();
        await db.lookupStarted!.future;
        switch (transition) {
          case 'rebuild':
            session = SessionManager(db);
          case 'same A login':
            await session.login(a.username, 'fixture-password');
          case 'A to B to A':
            await session.saveUserSession(b.id, password: 'fixture-password');
            await session.saveUserSession(a.id, password: 'fixture-password');
        }
        final writes = pluginWrites;
        db.lookupRelease!.complete();
        expect(await lookup, isNull);
        expect((await preferences.getAll())['flutter.current_user_id'], a.id);
        expect((await session.getCurrentUser())?.id, a.id);
        expect(preferences.removes, 0);
        expect(pluginWrites, writes);
      },
    );
  }

  for (final missing in [false, true]) {
    test(
      'old ${missing ? "missing" : "present"} A lookup cannot log out committed B',
      () async {
        final a = await account('old-a');
        final b = await account('new-b');
        await session.saveUserSession(a.id, password: 'fixture-password');
        if (missing) {
          await db.customStatement('DELETE FROM users WHERE id = ?', [a.id]);
        }
        db.pauseLookup();
        final lookup = session.getCurrentUser();
        await db.lookupStarted!.future;
        await session.saveUserSession(b.id, password: 'fixture-password');
        final writes = pluginWrites;
        db.lookupRelease!.complete();
        expect(await lookup, isNull);
        expect((await preferences.getAll())['flutter.current_user_id'], b.id);
        expect((await session.getCurrentUser())?.id, b.id);
        expect(preferences.removes, 0);
        expect(pluginWrites, writes);
      },
    );
  }

  test(
    'final eligibility reload rejects externally replaced account identity',
    () async {
      final a = await account('external-a');
      final b = await account('external-b');
      await session.saveUserSession(a.id, password: 'fixture-password');
      db.pauseLookup();
      final lookup = session.getCurrentUser();
      await db.lookupStarted!.future;
      // No SessionManager transition: persisted identity revalidation must catch it.
      await preferences.setValue('String', 'flutter.current_user_id', b.id);
      final writes = pluginWrites;
      db.lookupRelease!.complete();
      expect(await lookup, isNull);
      expect(
        await session.getCurrentUser(),
        isNull,
        reason: 'external B metadata is not password verification',
      );
      await session.login(b.username, 'fixture-password');
      expect((await session.getCurrentUser())?.id, b.id);
      expect(preferences.removes, 0);
      expect(pluginWrites, writes + 1); // B's real login, no stale cleanup.
    },
  );

  for (final phase in ['initial', 'final']) {
    test('generation is fenced across the $phase identity await', () async {
      final a = await account('identity-a');
      await session.saveUserSession(a.id, password: 'fixture-password');
      if (phase == 'initial') {
        storage.pauseRead('registration_pending:${a.id}');
      } else {
        db.pauseLookup();
      }
      final lookup = session.getCurrentUser();
      if (phase == 'final') {
        await db.lookupStarted!.future;
        storage.pauseRead('registration_pending:${a.id}');
        db.lookupRelease!.complete();
      }
      await storage.readStarted!.future;
      final lookups = db.lookups;
      final writes = pluginWrites;
      session = SessionManager(db);
      storage.readRelease!.complete();
      expect(await lookup, isNull);
      expect(
        db.lookups,
        lookups,
        reason: 'initial invalidation must reject before any DB query',
      );
      expect((await preferences.getAll())['flutter.current_user_id'], a.id);
      expect(preferences.removes, 0);
      expect(pluginWrites, writes);
    });
  }

  test(
    'pending state introduced during DB await denies the old user',
    () async {
      final a = await account('pending-a');
      await session.saveUserSession(a.id, password: 'fixture-password');
      db.pauseLookup();
      final lookup = session.getCurrentUser();
      await db.lookupStarted!.future;
      await storage.write('registration_pending:${a.id}', 'pending');
      final writes = pluginWrites;
      db.lookupRelease!.complete();
      expect(await lookup, isNull);
      expect(preferences.removes, 0);
      expect(pluginWrites, writes);
    },
  );

  testWidgets(
    'production router never mounts Home for expired database lookup',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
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
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      session = container.read(sessionManagerProvider);
      final router = container.read(appRouterProvider);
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
        final a = await account('router-a');
        await session.saveUserSession(a.id, password: 'fixture-password');
        db.pauseLookup();
        router.go('/');
        await db.lookupStarted!.future;
        await expireSameAccountWrite(a.id, () {
          container.invalidate(sessionManagerProvider);
          session = container.read(sessionManagerProvider);
        });
        db.lookupRelease!.complete();
      });
      // Pump each frame, including the one that could briefly mount Home before
      // Home's own authentication check sends it back to login.
      for (var frame = 0; frame < 12; frame++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        });
        await tester.pump(const Duration(milliseconds: 100));
      }
      final exception = tester.takeException();
      await tester.runAsync(() => tester.pumpWidget(const SizedBox.shrink()));
      expect(
        homeEverMounted,
        false,
        reason: 'Final /login is insufficient: Home must never have mounted',
      );
      expect(router.routeInformationProvider.value.uri.path, '/login');
      expect(exception, isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
