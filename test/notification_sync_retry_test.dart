import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final pending = <int, Map<String, dynamic>>{};
  final attempts = <int>[];
  late FutureOr<void> Function(int id) schedule;
  late bool Function() failQueueQuery;
  var cancels = 0;
  late Directory root;

  Future<bool> sync({Duration? retryDelay = Duration.zero}) =>
      NotificationService.syncNow([
        ExpiringAssetRef(
          assetId: 1,
          name: 'fixture',
          expireAt: DateTime.now().add(const Duration(days: 90)),
        ),
      ], retryDelay: retryDelay);

  setUp(() async {
    root = await Directory.systemTemp.createTemp(
      'omnipass-notification-retry-',
    );
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    SharedPreferences.setMockInitialValues({});
    pending.clear();
    attempts.clear();
    cancels = 0;
    schedule = (_) {};
    failQueueQuery = () => false;
    messenger.setMockMethodCallHandler(plugin, (call) async {
      switch (call.method) {
        case 'initialize':
        case 'requestPermissions':
          return true;
        case 'cancelAll':
          cancels++;
          pending.clear();
          return null;
        case 'pendingNotificationRequests':
          if (failQueueQuery()) throw PlatformException(code: 'query_failed');
          return pending.values.toList();
        case 'zonedSchedule':
          final args = call.arguments as Map;
          final id = args['id'] as int;
          attempts.add(id);
          await schedule(id);
          pending[id] = {
            'id': id,
            'title': args['title'],
            'body': args['body'],
            'payload': '',
          };
          return null;
        default:
          throw MissingPluginException(call.method);
      }
    });
    await NotificationService.init();
  });

  tearDown(() async {
    await NotificationService.readRecentSyncFailures();
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(plugin, null);
    messenger.setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test('first-pass success does not retry', () async {
    expect(await sync(), isTrue);
    expect(cancels, 1);
    expect(attempts, hasLength(5));
    expect(pending, hasLength(5));
  });

  test('automatic retry uses only the failed plan ID', () async {
    schedule = (_) {
      if (attempts.length == 1) {
        throw PlatformException(code: 'schedule_failed');
      }
    };
    // Re-entering setup would fail after clearing first-pass coverage.
    failQueueQuery = () => cancels == 2;
    expect(await sync(), isTrue);
    expect(cancels, 1);
    expect(attempts, hasLength(6));
    expect(attempts.last, attempts.first);
    expect(pending, hasLength(5));
  });

  test(
    'persistent failure leaves four first-pass reminders installed',
    () async {
      schedule = (id) {
        if (id == attempts.first) {
          throw PlatformException(code: 'schedule_failed');
        }
      };
      failQueueQuery = () => cancels == 2;
      expect(await sync(), isFalse);
      expect(cancels, 1);
      expect(attempts, hasLength(6));
      expect(attempts.last, attempts.first);
      expect(pending.keys, unorderedEquals(attempts.skip(1).take(4)));
    },
  );

  test('setup failure still permits one full retry', () async {
    failQueueQuery = () => cancels == 1;
    expect(await sync(), isTrue);
    expect(cancels, 2);
    expect(pending, hasLength(5));
  });

  test('new round during delay invalidates older retry IDs', () async {
    final firstPass = Completer<void>();
    schedule = (_) {
      if (attempts.length == 1) {
        throw PlatformException(code: 'schedule_failed');
      }
      if (attempts.length == 5) firstPass.complete();
    };
    final first = sync(retryDelay: const Duration(milliseconds: 100));
    await firstPass.future;
    await Future<void>.delayed(Duration.zero);
    expect(await sync(retryDelay: null), isTrue);
    expect(await first, isFalse);
    expect(cancels, 2);
    expect(attempts, hasLength(10));
    expect(pending, hasLength(5));
  });

  test(
    'session cleanup supersedes a retry waiting after partial success',
    () async {
      final firstPass = Completer<void>();
      schedule = (_) {
        if (attempts.length == 1) {
          throw PlatformException(code: 'schedule_failed');
        }
        if (attempts.length == 5) firstPass.complete();
      };
      final first = sync(retryDelay: const Duration(milliseconds: 100));
      await firstPass.future;
      await Future<void>.delayed(Duration.zero);
      expect(await NotificationService.clearSession(), isTrue);
      expect(await first, isFalse);
      expect(cancels, 2);
      expect(attempts, hasLength(5));
      expect(pending, isEmpty);
    },
  );
}
