import 'dart:async';
import 'dart:io';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/trust_lifecycle.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'support/auth_secure_storage_backend.dart';

class _Prefs extends InMemorySharedPreferencesStore {
  _Prefs() : super.withData({});
  final mutations = <String>[];
  @override
  Future<bool> remove(String key) {
    mutations.add('remove:$key');
    return super.remove(key);
  }

  @override
  Future<bool> setValue(String type, String key, Object value) {
    mutations.add('set:$key');
    return super.setValue(type, key, value);
  }
}

class _LastFacts extends QueryInterceptor {
  bool armed = false;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (armed && statement.contains('asset_items')) {
      armed = false;
      entered.complete();
      await release.future;
    }
    return rows;
  }
}

class _CollectedFacts extends AssetService {
  _CollectedFacts(super.db, {required super.currentUserId});
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<List<AssetWithPlatform>> getAllAssetsWithPlatform() async {
    final facts = await super.getAllAssetsWithPlatform();
    entered.complete();
    await release.future;
    return facts;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late SessionManager manager;
  late _Prefs prefs;
  late _LastFacts facts;
  late String userId;
  var armed = false;
  final pluginCalls = <String>[];
  Future<void> Function(String)? hook;
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = _Prefs();
    SharedPreferencesStorePlatform.instance = prefs;
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    facts = _LastFacts();
    db = AppDatabase.test(NativeDatabase.memory().interceptWith(facts));
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    hook = null;
    pluginCalls.clear();
    armed = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'cancelAll') armed = true;
          if (call.method != 'initialize') pluginCalls.add(call.method);
          await hook?.call(call.method);
          if (call.method == 'pendingNotificationRequests') {
            return <Map<String, Object?>>[];
          }
          if (call.method == 'initialize' ||
              call.method == 'requestPermissions') {
            return true;
          }
          return null;
        });
    await NotificationService.init();
    manager = SessionManager(db);
    final user = await manager.authService.register(
      username: 'cycle2-user',
      email: 'cycle2@example.test',
      password: 'test-password',
    );
    userId = user.id;
  });
  tearDown(() async {
    await manager.logout();
    await db.close();
    SecureStorageService.resetBackendForTesting();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'private trust fixture notification body is exact production source',
    () {
      final production = File(
        'lib/services/notification_service.dart',
      ).readAsStringSync();
      final fixture = File(
        'test/support/private_session_notifications.dart',
      ).readAsStringSync();
      expect(
        fixture.substring(fixture.indexOf('/// 一条到期提醒')),
        production.substring(production.indexOf('/// 一条到期提醒')),
      );
    },
  );

  for (final veto in [false, true]) {
    test(
      'RF2 residual prefs and constant resolver never create a process lease veto=$veto',
      () async {
        final p = await SharedPreferences.getInstance();
        await p.setString('current_user_id', userId);
        var reads = 0;
        final bp = pluginCalls.length, bf = prefs.mutations.length;
        expect(
          await NotificationService.syncFor(
            AssetService(
              db,
              currentUserId: () async {
                reads++;
                return userId;
              },
            ),
            requireCurrent: veto ? () => true : null,
          ),
          isFalse,
        );
        expect(reads, 0);
        expect(pluginCalls.length, bp);
        expect(prefs.mutations.length, bf);
        expect(await manager.getCurrentUserId(), isNull);
      },
    );
  }

  for (final transition in ['rebuild', 'same-account', 'ABA', 'restore']) {
    test(
      'RF2 public default caller collection $transition has no stale writes',
      () async {
        await manager.login('cycle2-user', 'test-password');
        await db.insertAsset(
          AssetBaseCompanion(
            userId: Value(userId),
            platformId: const Value(1),
            assetType: const Value('stored_value'),
            name: const Value('private fact'),
            effectiveUntil: Value(DateTime.now().add(const Duration(days: 90))),
          ),
        );
        final afterQuery = transition == 'same-account' || transition == 'ABA';
        final service = _CollectedFacts(
          db,
          currentUserId: manager.getCurrentUserId,
        );
        facts.armed = !afterQuery;
        final pending = NotificationService.syncFor(
          afterQuery
              ? service
              : AssetService(db, currentUserId: manager.getCurrentUserId),
        );
        await (afterQuery ? service.entered.future : facts.entered.future)
            .timeout(const Duration(seconds: 3));
        if (transition == 'rebuild') SessionManager(db);
        if (transition == 'same-account') {
          await manager.login('cycle2-user', 'test-password');
        }
        if (transition == 'ABA') {
          await manager.authService.register(
            username: 'cycle2-other',
            email: 'b@example.test',
            password: 'test-password',
          );
          await manager.login('cycle2-other', 'test-password');
          await manager.login('cycle2-user', 'test-password');
        }
        if (transition == 'restore') await TrustLifecycle.beginRestore();
        final bp = pluginCalls.length, bf = prefs.mutations.length;
        if (afterQuery) {
          service.release.complete();
        } else {
          // The service continuation must not introduce a second hold.
          service.release.complete();
          facts.release.complete();
        }
        expect(await pending, isFalse);
        expect(pluginCalls.length, bp);
        expect(prefs.mutations.length, bf);
      },
    );
  }

  for (final seam in [
    'cancelAll',
    'pendingNotificationRequests',
    'requestPermissions',
    'zonedSchedule',
  ]) {
    test('RF2 public default caller fences each $seam completion', () async {
      await manager.login('cycle2-user', 'test-password');
      await db.insertAsset(
        AssetBaseCompanion(
          userId: Value(userId),
          platformId: const Value(1),
          assetType: const Value('stored_value'),
          name: const Value('private fact'),
          effectiveUntil: Value(DateTime.now().add(const Duration(days: 90))),
        ),
      );
      var fired = false;
      int? bp, bf;
      hook = (method) async {
        if (!fired && method == seam) {
          fired = true;
          SessionManager(db);
          bp = pluginCalls.length;
          bf = prefs.mutations.length;
        }
      };
      expect(
        await NotificationService.syncFor(
          AssetService(db, currentUserId: manager.getCurrentUserId),
        ),
        isFalse,
      );
      expect(fired, isTrue);
      // An invocation admitted before reconstruction is not retroactively zero.
      expect(pluginCalls.length, bp);
      expect(prefs.mutations.length, bf);
    });
  }

  test(
    'RF2 reentrant true additional veto cannot undo authoritative denial',
    () async {
      await manager.login('cycle2-user', 'test-password');
      final bp = pluginCalls.length, bf = prefs.mutations.length;
      var fired = false;
      expect(
        await NotificationService.syncFor(
          AssetService(db, currentUserId: manager.getCurrentUserId),
          requireCurrent: () {
            fired = true;
            SessionManager(db);
            return true;
          },
        ),
        isFalse,
      );
      expect(fired, isTrue);
      expect(pluginCalls.length, bp);
      expect(prefs.mutations.length, bf);
    },
  );

  test(
    'RF1 public default caller fences nested clearPlanned preferences await',
    () async {
      await manager.login('cycle2-user', 'test-password');
      final p = await SharedPreferences.getInstance();
      await p.setStringList('reminder_planned', ['sentinel']);
      var fired = false;
      int? bp, bf;
      Future<void>? denial;
      final result = await runZoned(
        () => NotificationService.syncFor(
          AssetService(db, currentUserId: manager.getCurrentUserId),
        ),
        zoneSpecification: ZoneSpecification(
          scheduleMicrotask: (self, parent, zone, task) {
            if (!fired &&
                StackTrace.current.toString().contains(
                  'ReminderService.clearPlanned',
                )) {
              fired = true;
              parent.scheduleMicrotask(zone, () {
                denial = TrustLifecycle.beginRestore();
                bp = pluginCalls.length;
                bf = prefs.mutations.length;
                task();
              });
            } else {
              parent.scheduleMicrotask(zone, task);
            }
          },
        ),
      );
      await denial;
      expect(fired, isTrue);
      expect(result, isFalse);
      expect(pluginCalls.length, bp);
      expect(prefs.mutations.length, bf);
      expect((await prefs.getAll())['flutter.reminder_planned'], ['sentinel']);
    },
  );

  test('logout retry fences the actual nested clearPlanned continuation', () async {
    await manager.logout();
    final p = await SharedPreferences.getInstance();
    await p.setStringList('reminder_planned', ['cleanup-sentinel']);
    final action = NotificationService.captureCleanupAction();
    var fired = false;
    int? bp, bf;
    final result = await runZoned(
      () => action.run().then<Object?>((value) => value,
          onError: (Object error) => error),
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask: (self, parent, zone, task) {
          if (!fired && StackTrace.current.toString().contains('ReminderService.clearPlanned')) {
            fired = true;
            parent.scheduleMicrotask(zone, () {
              SessionNotificationAction.invalidate();
              bp = pluginCalls.length;
              bf = prefs.mutations.length;
              task();
            });
          } else {
            parent.scheduleMicrotask(zone, task);
          }
        },
      ),
    );
    expect(fired, isTrue, reason: 'must reach the nested helper continuation');
    expect(result, isA<ExpiredNotificationAction>());
    expect(pluginCalls.length, bp);
    expect(prefs.mutations.length, bf);
    expect((await prefs.getAll())['flutter.reminder_planned'], ['cleanup-sentinel']);
  });

  test('logout retry invalidated while queued dispatches no later writes', () async {
    await manager.logout();
    final p = await SharedPreferences.getInstance();
    await p.setStringList('reminder_planned', ['queue-sentinel']);
    final entered = Completer<void>(), release = Completer<void>();
    hook = (method) async {
      if (method == 'cancelAll' && !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    final first = NotificationService.captureCleanupAction().run().then<Object?>(
      (value) => value, onError: (Object error) => error);
    await entered.future;
    final second = NotificationService.captureCleanupAction().run().then<Object?>(
      (value) => value, onError: (Object error) => error);
    // run() has an owner await before enqueue; drain those microtasks before revocation.
    await Future<void>.delayed(Duration.zero);
    SessionNotificationAction.invalidate();
    final bp = pluginCalls.length, bf = prefs.mutations.length;
    release.complete();
    expect(await first, isA<ExpiredNotificationAction>());
    expect(await second, isA<ExpiredNotificationAction>());
    expect(pluginCalls.length, bp);
    expect(prefs.mutations.length, bf);
    expect((await prefs.getAll())['flutter.reminder_planned'], ['queue-sentinel']);
  });

  for (final entry in ['login', 'save', 'registration']) {
    test(
      'RF3 public $entry final callback true cannot publish after reconstruction',
      () async {
        armed = false;
        var fired = false;
        bool active() {
          if (armed && !fired) {
            fired = true;
            SessionManager(db);
          }
          return true;
        }

        Future<Object?> attempt() async {
          if (entry == 'save') {
            return manager.saveUserSession(
              userId,
              password: 'test-password',
              isActive: active,
            );
          }
          if (entry == 'registration') {
            return manager.register(
              username: 'cycle2-register',
              email: 'r@example.test',
              password: 'test-password',
              confirmRecovery: (_) async => true,
              isActive: active,
            );
          }
          return manager.login(
            'cycle2-user',
            'test-password',
            isActive: active,
          );
        }

        final result = await attempt().then<Object?>(
          (x) => x,
          onError: (Object e) => e,
        );
        expect(fired, isTrue);
        expect(result, isA<StateError>());
        expect(await manager.getCurrentUserId(), isNull);
      },
    );
  }

  test(
    'RF3 generation listener reconstruction cannot rebaseline admitted password login',
    () async {
      var fired = false;
      void listener() {
        if (!fired) {
          fired = true;
          SessionManager(db);
        }
      }

      SessionNotificationAction.generationChanges.addListener(listener);
      Object? result;
      try {
        result = await manager
            .login('cycle2-user', 'test-password')
            .then<Object?>((x) => x, onError: (Object e) => e);
      } finally {
        SessionNotificationAction.generationChanges.removeListener(listener);
      }
      expect(fired, isTrue);
      expect(result, isA<StateError>());
      expect(await manager.getCurrentUserId(), isNull);
    },
  );

  test(
    'RF3 no-transition true callback and correct credentials still publish',
    () async {
      expect(
        await manager.login(
          'cycle2-user',
          'test-password',
          isActive: () => true,
        ),
        isA<User>(),
      );
      expect(await manager.getCurrentUserId(), userId);
      expect(await manager.sessionNotificationAction!.run(), isTrue);
      expect(await manager.logout(), isTrue);
    },
  );

  test('RF3 wrong password with true callback never publishes', () async {
    await expectLater(
      manager.login('cycle2-user', 'wrong-password', isActive: () => true),
      throwsA(anything),
    );
    expect(await manager.getCurrentUserId(), isNull);
  });
}
