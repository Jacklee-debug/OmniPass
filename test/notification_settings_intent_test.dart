import 'dart:async';
import 'dart:convert';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _HeldReminderStore extends InMemorySharedPreferencesStore {
  _HeldReminderStore(super.data) : super.withData();
  final entered = Completer<void>();
  final release = Completer<void>();
  bool holdNext = true;
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    final result = await super.setValue(type, key, value);
    if (holdNext && key == 'flutter.expiry_reminder_enabled') {
      holdNext = false;
      entered.complete();
      await release.future;
    }
    return result;
  }
}

class _FailCaptureStore extends InMemorySharedPreferencesStore {
  _FailCaptureStore(super.data) : super.withData();
  int failures = 0;
  bool failNextRead = true;
  @override
  Future<Map<String, Object>> getAll() async {
    if (failNextRead) {
      failNextRead = false;
      failures++;
      throw StateError('synthetic notification capture reload failure');
    }
    return super.getAll();
  }
}

// Real production settings page and services; memory database/platform mocks only.
// This is one regression draft, not executed evidence or an alternate product.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  late AppDatabase db;
  late SessionManager session;
  late AssetService service;
  late String owner;
  final pending = <int, Map<dynamic, dynamic>>{};
  var refuseClear = false;
  var cancels = 0;
  var schedules = 0;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    pending.clear();
    refuseClear = false;
    cancels = 0;
    schedules = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'initialize':
        case 'requestPermissions':
          return true;
        case 'cancelAll':
          cancels++;
          if (!refuseClear) pending.clear();
          return null;
        case 'pendingNotificationRequests':
          return pending.values.map((p) => {
            'id': p['id'], 'title': p['title'], 'body': p['body'], 'payload': '',
          }).toList();
        case 'zonedSchedule':
          schedules++;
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
    final user = await session.authService.register(
      username: 'intent-owner', email: 'intent@example.test', password: 'fixture-password',
    );
    owner = user.id;
    await session.saveUserSession(owner, password: 'fixture-password');
    service = AssetService(db, currentUserId: session.getCurrentUserId);
    await service.createStoredValueAsset(
      platformId: 1, name: 'current private reminder', initialBalance: 10,
      effectiveUntil: DateTime.now().add(const Duration(days: 90)),
    );
  });

  tearDown(() async {
    await db.close();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await tester.pump();
      });
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('notification capture failure preserves the saved setting without an unbound retry', (tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => tester.pumpWidget(
      ProviderScope(overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionManagerProvider.overrideWithValue(session),
        assetServiceProvider.overrideWithValue(service),
      ], child: const MaterialApp(home: SettingsCenterPage())),
    ));
    await settle(tester);
    await tester.runAsync(() => tester.tap(find.text('通知设置')));
    await settle(tester);
    final store = await tester.runAsync(() async =>
      _FailCaptureStore(await SharedPreferencesStorePlatform.instance.getAll()));
    SharedPreferencesStorePlatform.instance = store!;
    final beforeCancels = cancels;
    await tester.runAsync(() => tester.tap(find.byType(SwitchListTile).first));
    await settle(tester);
    final backing = await store.getAll();
    expect(store.failures, 1, reason: 'capture reload fault must actually fire');
    expect(backing['flutter.expiry_reminder_enabled'], isFalse,
      reason: 'best-effort notification capture must not block the setting write');
    expect(cancels, beforeCancels);
    expect(find.textContaining('到期提醒设置已关闭'), findsOneWidget);
    expect(find.text('重试清理'), findsNothing,
      reason: 'no retry may be generated from an unknown captured owner');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('settings intent stays obsolete across a held preference write', (tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() => tester.pumpWidget(
      ProviderScope(overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionManagerProvider.overrideWithValue(session),
        assetServiceProvider.overrideWithValue(service),
      ], child: const MaterialApp(home: SettingsCenterPage())),
    ));
    await settle(tester);
    await tester.runAsync(() => tester.tap(find.text('通知设置')));
    await settle(tester);
    final store = await tester.runAsync(() async =>
      _HeldReminderStore(await SharedPreferencesStorePlatform.instance.getAll()));
    SharedPreferencesStorePlatform.instance = store!;
    await tester.runAsync(() => tester.tap(find.byType(SwitchListTile).first));
    await tester.runAsync(() => store.entered.future.timeout(const Duration(seconds: 2)));
    await tester.runAsync(() => session.saveUserSession(owner, password: 'fixture-password'));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('expiry_reminder_enabled', true);
    expect(await tester.runAsync(() => NotificationService.syncFor(service)), isTrue);
    expect(pending, isNotEmpty);
    final beforePending = jsonEncode(pending.values.toList());
    final beforeCancels = cancels;
    final beforeSchedules = schedules;
    await tester.runAsync(() async { store.release.complete(); });
    await settle(tester);
    expect(cancels, beforeCancels,
      reason: 'a pre-await intent cannot acquire the replacement session after persistence');
    expect(schedules, beforeSchedules);
    expect(jsonEncode(pending.values.toList()), beforePending);
    expect(await session.getCurrentUserId(), owner);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('old settings retry cannot acquire a same-account replacement session', (tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    expect(await tester.runAsync(() => NotificationService.syncFor(service)), isTrue);
    expect(pending, isNotEmpty);
    await tester.runAsync(() => tester.pumpWidget(
      ProviderScope(overrides: [
        appDatabaseProvider.overrideWithValue(db),
        sessionManagerProvider.overrideWithValue(session),
        assetServiceProvider.overrideWithValue(service),
      ], child: const MaterialApp(home: SettingsCenterPage())),
    ));
    await settle(tester);
    await tester.runAsync(() => tester.tap(find.text('通知设置')));
    await settle(tester);
    refuseClear = true;
    await tester.runAsync(() => tester.tap(find.byType(SwitchListTile).first));
    await settle(tester);
    expect(find.text('重试清理'), findsOneWidget,
      reason: 'precondition: actual settings action exposed failed notification retry');

    refuseClear = false;
    await tester.runAsync(() => session.saveUserSession(owner, password: 'fixture-password'));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('expiry_reminder_enabled', true);
    expect(await tester.runAsync(() => NotificationService.syncFor(service)), isTrue);
    expect(pending, isNotEmpty);
    final beforePending = jsonEncode(pending.values.toList());
    final beforeCancels = cancels;
    final beforeSchedules = schedules;
    final beforePrefs = {for (final key in prefs.getKeys()) key: prefs.get(key)};
    await tester.runAsync(() => tester.tap(find.text('重试清理')));
    await settle(tester);

    expect(cancels, beforeCancels,
      reason: 'obsolete settings intent must not cancel the replacement session reminders');
    expect(schedules, beforeSchedules,
      reason: 'obsolete settings intent must not dispatch new schedules');
    expect(jsonEncode(pending.values.toList()), beforePending);
    expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, beforePrefs);
    expect(await session.getCurrentUserId(), owner);
    expect(find.text('会话已变更，此重试已失效；请在当前账户重新操作'), findsOneWidget);
    expect(find.text('重试清理'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    debugDefaultTargetPlatformOverride = null;
  });
}
