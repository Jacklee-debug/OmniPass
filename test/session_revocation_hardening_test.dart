import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// Durable backing with deterministic session-write fault injection.
class _TrackingPreferences extends InMemorySharedPreferencesStore {
  _TrackingPreferences() : super.withData({'flutter.auto_backup': false});

  Completer<void>? setStarted;
  Completer<void>? setRelease;
  String? setFault;
  String? replaceAfterSet;
  String? removeFault;
  int sessionRemoves = 0;

  void pauseSessionSet() {
    setStarted = Completer<void>();
    setRelease = Completer<void>();
  }

  /// An external/preference-backing rollback outside the session manager.
  Future<void> externalRollback(String userId) =>
      super.setValue('String', 'flutter.current_user_id', userId);

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key == 'flutter.current_user_id') {
      if (setFault == 'throw') throw StateError('session set failed');
      if (setRelease != null) {
        setStarted!.complete();
        await setRelease!.future;
        setRelease = null;
      }
      final result = await super.setValue(type, key, value);
      if (replaceAfterSet != null) {
        await super.setValue(type, key, replaceAfterSet!);
        replaceAfterSet = null;
      }
      return result;
    }
    return super.setValue(type, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    if (key == 'flutter.current_user_id') {
      sessionRemoves++;
      if (removeFault == 'false') return false;
      if (removeFault == 'throw') throw StateError('session remove failed');
    }
    return super.remove(key);
  }
}

class _MemorySecureStorage implements SecureStorageBackend {
  final values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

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
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');

  late AppDatabase db;
  late SessionManager session;
  late _TrackingPreferences store;
  int pluginWrites = 0;
  Completer<void>? clearStarted;
  Completer<void>? clearRelease;
  var pendingNotifications = <Map<String, Object?>>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    store = _TrackingPreferences();
    SharedPreferencesStorePlatform.instance = store;
    SecureStorageService.setBackendForTesting(_MemorySecureStorage());
    db = AppDatabase.test(NativeDatabase.memory());
    session = SessionManager(db);
    pluginWrites = 0;
    clearStarted = null;
    clearRelease = null;
    pendingNotifications = <Map<String, Object?>>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'initialize':
            case 'requestPermissions':
              return true;
            case 'pendingNotificationRequests':
              return pendingNotifications;
            case 'cancelAll':
              pluginWrites++;
              if (clearRelease != null) {
                clearStarted!.complete();
                await clearRelease!.future;
                clearRelease = null;
              }
              return null;
            case 'zonedSchedule':
              pluginWrites++;
              return null;
            default:
              throw MissingPluginException(call.method);
          }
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
    password: 'secret123',
  );

  /// A old expired write whose compensation cannot remove the durable value:
  /// the account ID gets a process denial record and stays durable.
  Future<String> latchAccount() async {
    final a = await account('accountA');
    store.pauseSessionSet();
    store.removeFault = 'false';
    final stale = session.saveUserSession(a.id, password: 'secret123');
    final failure = expectLater(stale, throwsA(isA<StateError>()));
    await store.setStarted!.future;
    SessionManager(db); // expire the old generation mid-write
    store.setRelease!.complete();
    await failure;
    store.removeFault = null;
    expect((await store.getAll())['flutter.current_user_id'], a.id);
    expect(await session.getCurrentUserId(), isNull);
    return a.id;
  }

  test(
    'another account final commit preserves the older account denial record',
    () async {
      final a = await latchAccount();
      final b = await account('accountB');
      expect(
        pluginWrites,
        0,
        reason: "A's error path performs no notification mutations",
      );
      expect(
        await session.saveUserSession(b.id, password: 'secret123'),
        isTrue,
      );
      expect(pluginWrites, 1);
      expect(
        await session.getCurrentUserId(),
        b.id,
        reason: "A's failed write must not lock or delete B's session",
      );
      await store.externalRollback(a);
      expect(
        await session.getCurrentUserId(),
        isNull,
        reason: "B's success must not release A's per-account denial record",
      );
      expect(await session.isLoggedIn(), isFalse);
    },
  );

  test(
    'expired same-account commit cannot release its denial record',
    () async {
      final a = await latchAccount();
      clearStarted = Completer<void>();
      clearRelease = Completer<void>();
      var active = true;
      final retry = session.saveUserSession(
        a,
        password: 'secret123',
        isActive: () => active,
      );
      final failure = expectLater(retry, throwsA(isA<StateError>()));
      await clearStarted!.future;
      active = false;
      expect(
        await session.getCurrentUserId(),
        isNull,
        reason: 'release requires the final valid commit, not early progress',
      );
      clearRelease!.complete();
      await failure;
      await store.externalRollback(a);
      expect(
        await session.getCurrentUserId(),
        isNull,
        reason:
            'a failed same-account commit cannot lift the record, even when '
            'its compensation removed the durable value',
      );
      expect(await session.isLoggedIn(), isFalse);
    },
  );

  test(
    'B expiring during notification cleanup cannot release A after external rollback',
    () async {
      final a = await latchAccount();
      final b = await account('accountB');
      clearStarted = Completer<void>();
      clearRelease = Completer<void>();
      final commit = session.saveUserSession(b.id, password: 'secret123');
      final failure = expectLater(commit, throwsA(isA<StateError>()));
      await clearStarted!.future;
      // External preference rollback to A while B's cleanup is still running.
      await store.externalRollback(a);
      SessionManager(db); // expire B's generation
      clearRelease!.complete();
      await failure;
      expect(
        await session.getCurrentUserId(),
        isNull,
        reason: 'B expiry during cleanup can never release A record',
      );
    },
  );

  test('B readback rollback to A cannot release A', () async {
    final a = await latchAccount();
    final b = await account('accountB');
    store.replaceAfterSet = a;
    await expectLater(
      session.saveUserSession(b.id, password: 'secret123'),
      throwsA(isA<StateError>()),
    );
    await store.externalRollback(a);
    expect(
      await session.getCurrentUserId(),
      isNull,
      reason: 'a B readback failure can never release A record',
    );
  });

  test('B failing session write cannot release A', () async {
    final a = await latchAccount();
    final b = await account('accountB');
    store.setFault = 'throw';
    await expectLater(
      session.saveUserSession(b.id, password: 'secret123'),
      throwsA(isA<StateError>()),
    );
    await store.externalRollback(a);
    expect(
      await session.getCurrentUserId(),
      isNull,
      reason: 'a B write failure can never release A record',
    );
  });

  test(
    'same-account password re-login final commit releases its record',
    () async {
      final a = await latchAccount();
      final user = await session.login('accountA', 'secret123');
      expect(user.id, a);
      expect(await session.getCurrentUserId(), a);
      expect(await session.isLoggedIn(), isTrue);
    },
  );

  test('manager rebuild alone cannot release a denial record', () async {
    final a = await latchAccount();
    SessionManager(db);
    SessionManager(db);
    expect(await session.getCurrentUserId(), isNull);
    await store.externalRollback(a);
    expect(await session.getCurrentUserId(), isNull);
  });

  test('A compensation error never deletes or locks a durable B', () async {
    final a = await account('accountA');
    final b = await account('accountB');
    store.pauseSessionSet();
    store.removeFault = 'false';
    final stale = session.saveUserSession(a.id, password: 'secret123');
    final failure = expectLater(stale, throwsA(isA<StateError>()));
    await store.setStarted!.future;
    store.replaceAfterSet = b.id; // external replacement lands with A's write
    SessionManager(db);
    store.setRelease!.complete();
    await failure;
    expect((await store.getAll())['flutter.current_user_id'], b.id);
    expect(store.sessionRemoves, 0);
    expect(
      await session.getCurrentUserId(),
      isNull,
      reason: 'external B metadata has no credential-verified process lease',
    );
    store.removeFault = null;
    await session.login(b.username, 'secret123');
    expect(await session.getCurrentUserId(), b.id);
    expect(await session.isLoggedIn(), isTrue);
  });

  test(
    'notification cleanup failure status never blocks the committed session',
    () async {
      final b = await account('accountB');
      pendingNotifications = [
        {'id': 1, 'title': 'stale', 'body': '', 'payload': ''},
      ];
      // cancelAll cannot verify an empty queue, so clearSession reports false.
      expect(
        await session.saveUserSession(b.id, password: 'secret123'),
        isFalse,
      );
      expect(
        await session.getCurrentUserId(),
        b.id,
        reason: 'clearSession false is not an authentication failure',
      );
      expect(await session.isLoggedIn(), isTrue);
      expect(session.sessionNotificationsCleared, isFalse);
    },
  );
}
