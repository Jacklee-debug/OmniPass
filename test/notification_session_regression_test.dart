import 'support/authenticated_fixture.dart';
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/reminder_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PausedAssetService extends AssetService {
  _PausedAssetService(
    super.db, {
    required super.currentUserId,
    this.rejectOnRelease = false,
  });

  final bool rejectOnRelease;
  final collected = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<AssetWithPlatform>> getAllAssetsWithPlatform() async {
    final assets = await super.getAllAssetsWithPlatform();
    collected.complete();
    await release.future;
    if (rejectOnRelease) throw const ExpiredBusinessIntent();
    return assets;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final pending = <int, Map<dynamic, dynamic>>{};
  late AppDatabase db;
  late SessionManager session;
  var refuseClear = false;
  var throwCancel = false;
  Completer<void>? scheduleEntered;
  Completer<void>? releaseSchedule;
  var scheduleCalls = 0;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'current_user_id': 'A'});
    pending.clear();
    refuseClear = false;
    throwCancel = false;
    scheduleEntered = null;
    releaseSchedule = null;
    scheduleCalls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'initialize':
            case 'requestPermissions':
              return true;
            case 'cancelAll':
              if (throwCancel) throw PlatformException(code: 'cancel-failed');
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
              scheduleCalls++;
              if (scheduleEntered != null) {
                scheduleEntered!.complete();
                scheduleEntered = null;
                await releaseSchedule!.future;
              }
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
    await session.saveFixtureSession(db, 'A');
    for (final user in ['A', 'B']) {
      await db.insertAsset(
        AssetBaseCompanion(
          userId: Value(user),
          name: Value('$user asset'),
          platformId: const Value(1),
          assetType: const Value('stored_value'),
          effectiveUntil: Value(DateTime.now().add(const Duration(days: 90))),
        ),
      );
    }
  });

  tearDown(() async {
    await db.close();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('账户清空成功后撤销旧排程，保留另一账户权益', () async {
    final svc = AssetService(db, currentUserId: session.getCurrentUserId);
    await NotificationService.syncFor(svc);
    expect(pending, isNotEmpty);
    final lease = SessionNotificationAction.captureBusinessLease();
    expect(
      await session.authService.clearUserDataIfCurrent(
        userId: 'A',
        sessionLease: lease,
      ),
      isTrue,
    );
    expect(await svc.getAllAssetsWithPlatform(), isEmpty);
    expect(await db.getAllAssets(userId: 'B'), hasLength(1));
    expect(pending, isEmpty);
    expect(await ReminderService().getPlannedFireAts(), isEmpty);
  });

  test('清空已提交而通知取消失败时单独返回失败，不重复删除', () async {
    final svc = AssetService(db, currentUserId: session.getCurrentUserId);
    await NotificationService.syncFor(svc);
    expect(pending, isNotEmpty);
    final old = await NotificationService.captureActionFor(svc);
    refuseClear = true;
    expect(
      await session.authService.clearUserDataIfCurrent(
        userId: 'A',
        sessionLease: SessionNotificationAction.captureBusinessLease(),
      ),
      isFalse,
    );
    expect(await db.getAllAssets(userId: 'A'), isEmpty);
    refuseClear = false;
    expect(await old.run(), isTrue);
    expect(pending, isEmpty);
    await session.logout();
    await session.saveFixtureSession(db, 'B');
    await NotificationService.syncFor(
      AssetService(db, currentUserId: session.getCurrentUserId),
    );
    final before = pending.keys.toSet();
    expect(before, isNotEmpty);
    await expectLater(old.run(), throwsA(isA<ExpiredNotificationAction>()));
    expect(pending.keys.toSet(), before);
  });

  test(
    'logout clears scheduled notifications and invalidates in-flight collection',
    () async {
      await NotificationService.syncFor(
        AssetService(db, currentUserId: () async => 'A'),
      );
      expect(pending, isNotEmpty);
      final a = _PausedAssetService(db, currentUserId: () async => 'A');
      final oldSync = NotificationService.syncFor(a);
      await a.collected.future;
      final expiry = DateTime.now().add(const Duration(days: 90));
      await ReminderService().markPlanned(1, expiry, expiry);
      expect(await session.logout(), isTrue);
      // Release even on RED so no asynchronous database work escapes the test.
      final afterLogout = Map<int, Map<dynamic, dynamic>>.from(pending);
      a.release.complete();
      expect(await oldSync, isFalse);
      expect(await session.getCurrentUserId(), isNull);
      expect(await ReminderService().getPlannedFireAts(), isEmpty);
      expect(afterLogout, isEmpty);
      expect(pending, isEmpty);
    },
  );

  test(
    'late A collection cannot replace B notifications after account switch',
    () async {
      var aReads = 0;
      final a = _PausedAssetService(
        db,
        currentUserId: () async {
          aReads++;
          return 'A';
        },
      );
      final b = AssetService(db, currentUserId: () async => 'B');
      final oldSync = NotificationService.syncFor(a);
      await a.collected.future;
      final readsBeforeRevocation = aReads;
      await session.saveFixtureSession(db, 'B');
      await NotificationService.syncFor(b);
      expect(pending, isNotEmpty);
      a.release.complete();
      expect(await oldSync, isFalse);
      expect(
        pending.values.every((p) => (p['body'] as String).contains('B asset')),
        isTrue,
      );
      expect(
        aReads,
        readsBeforeRevocation,
        reason: 'invalidated collection must stop before reading children',
      );
    },
  );

  test('expired reads cancel the notification sync without throwing', () async {
    final service = _PausedAssetService(
      db,
      currentUserId: () async => 'A',
      rejectOnRelease: true,
    );
    final sync = NotificationService.syncFor(service);
    await service.collected.future;
    await session.logout();
    service.release.complete();
    expect(await sync, isFalse);
    expect(pending, isEmpty);
  });

  test(
    'logout waits for in-flight platform write then cancels it without scheduling more',
    () async {
      final entered = Completer<void>();
      scheduleEntered = entered;
      releaseSchedule = Completer<void>();
      final oldSync = NotificationService.syncFor(
        AssetService(db, currentUserId: () async => 'A'),
      );
      await entered.future;
      var logoutFinished = false;
      final logout = session.logout().then((result) {
        logoutFinished = true;
        return result;
      });
      await Future<void>.delayed(Duration.zero);
      expect(logoutFinished, isFalse);
      releaseSchedule!.complete();
      expect(await oldSync, isFalse);
      expect(await logout, isTrue);
      expect(scheduleCalls, 1);
      expect(pending, isEmpty);
    },
  );

  for (final failure in ['refused clear', 'platform exception']) {
    test(
      'logout reports $failure but still removes session and permits retry',
      () async {
        final service = AssetService(db, currentUserId: () async => 'A');
        expect(await NotificationService.syncFor(service), isTrue);
        refuseClear = failure == 'refused clear';
        throwCancel = failure == 'platform exception';
        expect(await session.logout(), isFalse);
        expect(await session.getCurrentUserId(), isNull);
        expect(pending, isNotEmpty);
        refuseClear = false;
        throwCancel = false;
        expect(await session.logout(), isTrue);
        expect(pending, isEmpty);
      },
    );
  }

  test(
    'same-account re-login does not revive a previous session collection',
    () async {
      final a = _PausedAssetService(db, currentUserId: () async => 'A');
      final oldSync = NotificationService.syncFor(a);
      await a.collected.future;
      await session.logout();
      await session.saveFixtureSession(db, 'A');
      a.release.complete();
      expect(await oldSync, isFalse);
      expect(pending, isEmpty);
    },
  );

  test(
    'changing account clears old notifications before any new sync',
    () async {
      await NotificationService.syncFor(
        AssetService(db, currentUserId: () async => 'A'),
      );
      expect(pending, isNotEmpty);
      expect(await session.saveFixtureSession(db, 'B'), isTrue);
      expect(await session.getCurrentUserId(), 'B');
      expect(pending, isEmpty);
    },
  );

  test(
    'account identity rejects old collection even without a session callback',
    () async {
      final a = _PausedAssetService(db, currentUserId: () async => 'A');
      final oldSync = NotificationService.syncFor(a);
      await a.collected.future;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('current_user_id', 'B');
      a.release.complete();
      expect(await oldSync, isFalse);
      expect(pending, isEmpty);
    },
  );

  test(
    'switch reports failed notification cleanup without losing new session',
    () async {
      await NotificationService.syncFor(
        AssetService(db, currentUserId: () async => 'A'),
      );
      refuseClear = true;
      expect(await session.saveFixtureSession(db, 'B'), isFalse);
      expect(await session.getCurrentUserId(), 'B');
      expect(pending, isNotEmpty);
    },
  );

  test(
    'a newer sync supersedes a collecting request in the same session',
    () async {
      final a = _PausedAssetService(db, currentUserId: () async => 'A');
      final oldSync = NotificationService.syncFor(a);
      await a.collected.future;
      await NotificationService.syncFor(
        AssetService(db, currentUserId: () async => 'A'),
      );
      final currentQueue = Map<int, Map<dynamic, dynamic>>.from(pending);
      a.release.complete();
      expect(await oldSync, isFalse);
      expect(pending, currentQueue);
    },
  );
}
