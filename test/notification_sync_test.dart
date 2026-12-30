import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/services/reminder_service.dart';
import 'package:omnipass/services/notification_service.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _RemovalFaultStore extends InMemorySharedPreferencesStore {
  _RemovalFaultStore() : super.withData({});
  String? fault;
  var failedRemovals = 0;

  @override
  Future<bool> remove(String key) async {
    if (key == 'flutter.reminder_planned' && fault != null) {
      failedRemovals++;
      if (fault == 'throw') throw StateError('synthetic removal failure');
      return false;
    }
    return super.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('injected platform queue across real sync rounds', () {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final pending = <int, Map<dynamic, dynamic>>{};
    final calls = <String>[];
    var refuseClear = false;
    setUp(() async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      MacOSFlutterLocalNotificationsPlugin.registerWith();
      SharedPreferences.setMockInitialValues({});
      pending.clear();
      calls.clear();
      refuseClear = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            switch (call.method) {
              case 'initialize':
              case 'requestPermissions':
                return true;
              case 'cancelAll':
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
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    final expiry = DateTime.now().add(const Duration(days: 90));
    final a = ExpiringAssetRef(assetId: 1, name: 'A', expireAt: expiry);
    final b = ExpiringAssetRef(assetId: 2, name: 'B', expireAt: expiry);
    test(
      'add delete renew disable rebuilds queue and discards historical dedup',
      () async {
        // 老版本去重记录不能阻止本轮清空后的完整重建。
        await ReminderService().markPlanned(
          1,
          expiry,
          DateTime(expiry.year, expiry.month, expiry.day - 30, 9),
        );
        await NotificationService.syncNow([a]);
        expect(pending, hasLength(5));
        expect(await ReminderService().getPlannedFireAts(), isEmpty);
        await NotificationService.syncNow([a, b]);
        expect(pending, hasLength(10));
        expect(
          pending.values.where((p) => (p['body'] as String).contains('「A」')),
          hasLength(5),
        );
        await NotificationService.syncNow([b]);
        expect(pending, hasLength(5));
        expect(
          pending.values.every((p) => (p['body'] as String).contains('「B」')),
          isTrue,
        );
        final oldDates = pending.values
            .map((p) => p['scheduledDateTime'])
            .toSet();
        await NotificationService.syncNow([
          ExpiringAssetRef(
            assetId: 2,
            name: 'B',
            expireAt: expiry.add(const Duration(days: 365)),
            autoRenew: true,
          ),
        ]);
        expect(pending, hasLength(1));
        expect(pending.values.single['body'], contains('自动续费'));
        expect(
          oldDates,
          isNot(contains(pending.values.single['scheduledDateTime'])),
        );
        await ReminderService().setEnabled(false);
        await NotificationService.syncNow([a, b]);
        expect(pending, isEmpty);
        expect(await ReminderService().getPlannedFireAts(), isEmpty);
        expect(calls.where((c) => c == 'cancelAll'), hasLength(5));
        expect(calls, contains('pendingNotificationRequests'));
      },
    );
    for (final fault in ['false', 'throw']) {
      test('planned metadata removal $fault is reported and cleanup retry recovers', () async {
        final store = _RemovalFaultStore();
        SharedPreferencesStorePlatform.instance = store;
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('reminder_planned', ['retained=1']);
        await prefs.setString('unrelated', 'preserve');
        store.fault = fault;
        expect(await NotificationService.clearSession(), isFalse);
        expect(store.failedRemovals, 1, reason: 'must hit the persistence fault');
        // SharedPreferences optimistically updates its cache even on false.
        // Read the distinct persisted mock backing, not that cache.
        expect((await store.getAll())['flutter.reminder_planned'], ['retained=1']);
        expect((await store.getAll())['flutter.unrelated'], 'preserve');
        store.fault = null;
        expect(await NotificationService.clearSession(), isTrue);
        expect((await store.getAll()).containsKey('flutter.reminder_planned'), isFalse);
        expect((await store.getAll())['flutter.unrelated'], 'preserve');
      });
    }
    test('planned metadata removal false stops rebuild before scheduling and can retry', () async {
      final store = _RemovalFaultStore();
      SharedPreferencesStorePlatform.instance = store;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('reminder_planned', ['retained=1']);
      store.fault = 'false';
      calls.clear();
      expect(await NotificationService.syncNow([a]), isFalse);
      expect(store.failedRemovals, 1);
      expect(calls, isNot(contains('zonedSchedule')));
      expect(calls, isNot(contains('requestPermissions')));
      expect((await store.getAll())['flutter.reminder_planned'], ['retained=1']);
      store.fault = null;
      expect(await NotificationService.syncNow([a]), isTrue);
      expect(pending, hasLength(5));
      expect((await store.getAll()).containsKey('flutter.reminder_planned'), isFalse);
    });
    test(
      'unverified clear never overwrites existing queue with reused ids',
      () async {
        await NotificationService.syncNow([a]);
        final oldQueue = Map<int, Map<dynamic, dynamic>>.from(pending);
        calls.clear();
        refuseClear = true;
        await expectLater(
          NotificationService.syncNow([b]),
          completion(isFalse),
        );
        expect(pending, oldQueue);
        expect(calls, isNot(contains('zonedSchedule')));
        expect(calls, contains('pendingNotificationRequests'));
        refuseClear = false;
        await expectLater(NotificationService.syncNow([b]), completion(isTrue));
        expect(
          pending.values.every((p) => (p['body'] as String).contains('「B」')),
          isTrue,
        );
      },
    );
  });
  test('automatic renewal survives the final scheduled plan', () {
    final plans = buildReminderPlans(
      assets: [
        ExpiringAssetRef(
          assetId: 1,
          name: 'auto',
          expireAt: DateTime(2026, 12, 1),
          autoRenew: true,
        ),
      ],
      days: 30,
      now: DateTime(2026, 10, 4, 10),
      plannedFireAts: {},
    );
    expect(plans, hasLength(1));
    expect(plans.single.autoRenew, isTrue);
  });
}
