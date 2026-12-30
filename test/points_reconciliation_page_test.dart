import 'support/authenticated_fixture.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'A10 actual detail entry opens explicit confirmation and saves absolute current',
    (tester) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({'current_user_id': 'A'});
      FlutterSecureStorage.setMockInitialValues({});
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      MacOSFlutterLocalNotificationsPlugin.registerWith();
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      var failedCancels = 0;
      var failNotifications = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'initialize') return true;
            if (call.method == 'cancelAll' && failNotifications) {
              failedCancels++;
              throw PlatformException(code: 'synthetic-notification-failure');
            }
            if (call.method == 'pendingNotificationRequests') {
              return <dynamic>[];
            }
            return null;
          });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      await NotificationService.init();
      // Metadata-only fixtures no longer authorize default notification callers.
      // Authenticate normally before arming the notification-only failure.
      await tester.runAsync(() async {
        expect(await SessionManager(db).saveFixtureSession(db, 'A'), isTrue);
      });
      failNotifications = true;
      final service = AssetService(db, currentUserId: () async => 'A');
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'source',
        initialPoints: 100,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'zero',
        unit: '分',
        baseline: 12,
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              assetServiceProvider.overrideWithValue(service),
            ],
            child: MaterialApp(home: AssetDetailPage(assetId: id)),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('历史积分显式对账'), findsOneWidget);
      await tester.runAsync(() => tester.tap(find.text('历史积分显式对账')));
      await tester.pumpAndSettle();
      expect(find.textContaining('不会自动恢复'), findsOneWidget);
      await tester.enterText(find.byKey(ValueKey('current-$item')), '80');
      await tester.tap(find.byKey(ValueKey('confirm-$item')));
      await tester.tap(find.text('确认采用绝对值'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('明确确认保存'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect((await service.getItem(item))!.current, 80);
      expect((await service.getItem(item))!.baseline, 12);
      for (var i = 0; i < 5; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
      }
      await tester.pump();
      expect(find.textContaining('对账已保存'), findsOneWidget);
      expect(failedCancels, greaterThan(0));
      expect(find.textContaining('提醒更新失败'), findsOneWidget);
      expect(find.text('80 分'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      final cancellations = failedCancels;
      SessionNotificationAction.invalidate();
      await tester.runAsync(() async {
        await tester.tap(find.text('重试提醒'));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      });
      await tester.pumpAndSettle();
      expect(failedCancels, cancellations);
      expect(find.textContaining('此重试已失效'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
