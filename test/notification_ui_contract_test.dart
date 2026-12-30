import 'dart:async';

import 'support/catalog_write.dart';
import 'package:drift/native.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/app/theme.dart';
import 'package:omnipass/core/utils/date_utils.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:omnipass/features/settings/presentation/settings_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/core/security/capture_guard.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/core/widgets/app_dropdown.dart';

class _DelayedTypeCatalog extends EquityCatalogService {
  Completer<void>? selectionGate;
  Completer<void>? varietiesGate;
  bool failNextSelection = false;

  @override
  Future<List<String>> varietiesForMerchant(
    String merchantName,
    String? categoryName, {
    int? merchantId,
    Map<int, String> knownMerchants = const {},
    String? fallbackSceneId,
    bool recommendationsOnly = false,
  }) async {
    await varietiesGate?.future;
    return super.varietiesForMerchant(
      merchantName,
      categoryName,
      merchantId: merchantId,
      knownMerchants: knownMerchants,
      fallbackSceneId: fallbackSceneId,
      recommendationsOnly: recommendationsOnly,
    );
  }

  @override
  Future<String?> learnedSceneOf(String merchantName) async {
    await selectionGate?.future;
    if (failNextSelection) {
      failNextSelection = false;
      throw StateError('fixture type lookup failed');
    }
    return super.learnedSceneOf(merchantName);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  late AppDatabase db;
  late AssetService service;
  late SessionManager session;
  final pending = <int, Map<dynamic, dynamic>>{};
  var refuseClear = false;
  var failSchedule = false;
  var invalidateDuringPending = false;
  var schedules = 0;

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    MacOSFlutterLocalNotificationsPlugin.registerWith();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'current_user_id': 'A',
      'auto_backup': false,
    });
    pending.clear();
    refuseClear = false;
    failSchedule = false;
    invalidateDuringPending = false;
    schedules = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'initialize':
            case 'requestPermissions':
              return true;
            case 'cancelAll':
              if (!refuseClear) pending.clear();
              return null;
            case 'pendingNotificationRequests':
              if (invalidateDuringPending) {
                invalidateDuringPending = false;
                SessionNotificationAction.invalidate();
              }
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
              schedules++;
              if (failSchedule && schedules == 2) {
                throw PlatformException(code: 'schedule-denied');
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
    await db
        .into(db.users)
        .insert(
          UsersCompanion.insert(
            id: 'A',
            username: 'fixture',
            email: 'fixture@example.test',
            passwordHash: SessionManager(
              db,
            ).authService.hashPassword('fixture-password'),
          ),
        );
    session = SessionManager(db);
    await session.saveUserSession('A', password: 'fixture-password');
    service = AssetService(db, currentUserId: session.getCurrentUserId);
    await service.insertMerchant(
      MerchantsCompanion.insert(name: '测试商户', category: 'custom'),
    );
  });
  tearDown(() async {
    await db.close();
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> flush(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  Future<GoRouter> show(
    WidgetTester tester,
    Widget page, {
    EquityCatalogService? catalog,
  }) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/page',
      routes: [
        GoRoute(path: '/page', builder: (_, _) => page),
        GoRoute(
          path: '/asset/:id',
          builder: (_, state) =>
              AssetDetailPage(assetId: int.parse(state.pathParameters['id']!)),
        ),
        GoRoute(
          path: '/login',
          builder: (_, _) => const Scaffold(body: Text('login destination')),
        ),
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('saved destination')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
          sessionManagerProvider.overrideWithValue(session),
          if (catalog != null)
            catalogServiceProvider.overrideWithValue(catalog),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await flush(tester);
    return router;
  }

  Future<void> expandTypes(WidgetTester tester) async {
    final button = find.byKey(const ValueKey('show-all-varieties'));
    if (button.evaluate().isNotEmpty) {
      await tester.ensureVisible(button);
      await tester.tap(button);
      await flush(tester);
    }
  }

  Future<void> confirmLegacyConversion(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('确认转换旧权益'), findsOneWidget);
    await tester.runAsync(() => tester.tap(find.text('确认转换')));
    await flush(tester);
  }

  Future<int> asset() => service.createStoredValueAsset(
    platformId: 1,
    name: 'fixture',
    initialBalance: 10,
    effectiveUntil: DateTime.now().add(const Duration(days: 90)),
  );

  testWidgets(
    'Deepseek legacy metadata converts explicitly to prepaid balance and displays the saved variety',
    (tester) async {
      try {
        final merchant = await service.insertMerchant(
          MerchantsCompanion.insert(name: 'Deepseek', category: 'custom'),
        );
        final id = await service.createPointsAsset(
          platformId: merchant,
          name: 'Deepseek',
          subCategory: '数字资产账户',
          categoryId: 'investing',
          initialPoints: 125,
          pointsUnit: '元',
        );
        final before = (await service.getAssetDetail(id))!;
        await show(tester, AssetDetailPage(assetId: id));
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('asset-variety-label')))
              .data,
          '数字资产账户',
        );
        await tester.tap(find.byTooltip('编辑'));
        await flush(tester);
        final selector = find.byWidgetPredicate(
          (w) =>
              w is AppDropdownFormField<String> &&
              w.decoration?.labelText == '权益类型',
        );
        final choices = tester
            .widget<AppDropdownFormField<String>>(selector)
            .items
            .map((item) => item.value);
        expect(choices, containsAll(['储值预存卡', 'API 额度', '数字资产账户']));
        expect(choices, isNot(contains('股票账户')));
        await tester.tap(selector);
        await flush(tester);
        await tester.tap(find.text('储值预存卡').last);
        await flush(tester);
        await tester.tap(find.text('替换条目'));
        await flush(tester);
        await tester.scrollUntilVisible(
          find.text('权益条目明细'),
          350,
          scrollable: find.byType(Scrollable).first,
        );
        final current = find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '当前余额',
        );
        await tester.ensureVisible(current);
        await tester.enterText(current, '125');
        await tester.runAsync(
          () => tester.tap(find.byKey(const ValueKey('save-asset'))),
        );
        // The save indicator stays animated while conversion confirmation is
        // pending. Render the dialog without waiting for every animation to end.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('确认转换旧权益'), findsOneWidget);
        await tester.runAsync(() => tester.tap(find.text('确认转换')));
        await flush(tester);
        final after = (await service.getAssetDetail(id))!;
        expect(after.asset.id, id);
        expect(after.asset.name, 'Deepseek');
        expect(after.asset.subCategory, '储值预存卡');
        expect(after.asset.categoryId, 'tools');
        expect(after.asset.assetType, 'stored_value');
        expect(after.items.single.itemType, 'balance');
        expect(after.items.single.unit, '元');
        expect(after.items.single.current, 125);
        expect(
          after.transactions
              .where((tx) => tx.txType != 'adjust')
              .map((tx) => tx.toJson())
              .toList(),
          before.transactions.map((tx) => tx.toJson()).toList(),
        );
        expect(await db.getPointsExtension(id, userId: 'A'), isNotNull);
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('asset-variety-label')))
              .data,
          '储值预存卡',
        );
        expect(find.text('可用余额'), findsOneWidget);
        expect(find.text('积分余额'), findsNothing);
        expect(
          find.byKey(const ValueKey('points-reconcile-entry')),
          findsNothing,
        );
        await show(tester, const AssetListPage());
        expect(find.text('Deepseek · 储值预存卡'), findsOneWidget);
        expect(find.text('Deepseek · 投资理财'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'typed balances display item facts and do not offer historical points reconciliation',
    (tester) async {
      try {
        final id = await service.createPointsAsset(
          platformId: 1,
          name: 'typed API',
          subCategory: 'API 额度',
          categoryId: 'tools',
          typedItems: true,
        );
        await service.addItem(
          assetId: id,
          itemType: 'balance',
          name: 'API余额',
          unit: '元',
          current: 80,
        );
        await show(tester, AssetDetailPage(assetId: id));
        expect(
          tester
              .widget<Text>(find.byKey(const ValueKey('asset-variety-label')))
              .data,
          'API 额度',
        );
        expect(find.text('可用余额'), findsOneWidget);
        expect(find.text('积分余额'), findsNothing);
        expect(
          find.byKey(const ValueKey('points-reconcile-entry')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('asset-quantity-card')),
            matching: find.text('80 元'),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'unlabelled legacy subscription keeps its contract during a metadata edit',
    (tester) async {
      try {
        final id = await service.createSubscriptionAsset(
          platformId: 1,
          name: '旧服务',
          agreedPriceCents: 19900,
          paidAmountCents: 17900,
          cashDirection: 'out',
        );
        await service.addItem(
          assetId: id,
          itemType: 'service',
          name: '既有服务期',
          unit: '期',
          current: 0,
        );
        final before = (await service.getAssetDetail(id))!;
        await show(tester, AssetDetailPage(assetId: id));
        await tester.tap(find.byTooltip('编辑'));
        await flush(tester);
        await tester.ensureVisible(find.byKey(const ValueKey('asset-account')));
        await tester.enterText(
          find.byKey(const ValueKey('asset-account')),
          'updated',
        );
        await tester.runAsync(
          () => tester.tap(find.byKey(const ValueKey('save-asset'))),
        );
        await flush(tester);
        final after = (await service.getAssetDetail(id))!;
        expect(after.asset.assetType, 'subscription');
        expect(
          (after.extension as AssetSubscriptionData).agreedPriceCents,
          19900,
        );
        expect(
          after.transactions.map((tx) => tx.toJson()).toList(),
          before.transactions.map((tx) => tx.toJson()).toList(),
        );
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'unknown legacy industry does not acquire financial meaning from its row ID',
    (tester) async {
      try {
        final categories = await service.getAllPlatformCategories();
        final category = categories.firstWhere((item) => item.id == 1);
        await (db.update(
          db.platformCategory,
        )..where((row) => row.id.equals(category.id))).write(
          const PlatformCategoryCompanion(
            name: Value('旧未知行业'),
            defaultAssetCategory: Value(null),
          ),
        );
        await service.insertMerchant(
          MerchantsCompanion.insert(
            name: '陌生商户',
            category: 'custom',
            platformCategoryId: Value(category.id),
          ),
        );
        await show(tester, const AddAssetPage());
        final merchant = find.widgetWithText(
          DropdownButtonFormField<String>,
          '选择商户',
        );
        await tester.tap(merchant);
        await flush(tester);
        await tester.scrollUntilVisible(
          find.text('陌生商户'),
          300,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(find.text('陌生商户').last);
        await flush(tester);
        final choices = tester
            .widget<AppDropdownFormField<String>>(
              find.byWidgetPredicate(
                (w) =>
                    w is AppDropdownFormField<String> &&
                    w.decoration?.labelText == '权益类型',
              ),
            )
            .items
            .map((item) => item.value);
        expect(choices, contains('储值预存卡'));
        expect(choices, isNot(contains('信用卡')));
        expect(choices, isNot(contains('股票账户')));
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'complete editor waits for merchant relationships before enabling fields',
    (tester) async {
      final gate = Completer<void>();
      try {
        final merchant = await service.insertMerchant(
          MerchantsCompanion.insert(name: 'Deepseek', category: 'custom'),
        );
        final id = await service.createStoredValueAsset(
          platformId: merchant,
          name: 'Deepseek',
          subCategory: '储值预存卡',
        );
        final catalog = _DelayedTypeCatalog();
        await show(tester, AssetDetailPage(assetId: id), catalog: catalog);
        catalog.varietiesGate = gate;
        await tester.runAsync(() => tester.tap(find.byTooltip('编辑')));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byKey(const ValueKey('asset-account')), findsNothing);
        gate.complete();
        await flush(tester);
        final field = tester.widget<AppDropdownFormField<String>>(
          find.byWidgetPredicate(
            (w) =>
                w is AppDropdownFormField<String> &&
                w.decoration?.labelText == '权益类型',
          ),
        );
        expect(
          field.items.map((item) => item.value),
          containsAll(['储值预存卡', 'API 额度']),
        );
        expect(tester.takeException(), isNull);
      } finally {
        if (!gate.isCompleted) gate.complete();
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'legacy balance retained across a model change stays visible with its displayed expiry',
    (tester) async {
      try {
        final id = await asset();
        final before = (await service.getAssetDetail(id))!;
        await show(tester, AssetDetailPage(assetId: id));
        await tester.tap(find.byTooltip('编辑'));
        await flush(tester);
        await expandTypes(tester);
        tester
            .widget<AppDropdownFormField<String>>(
              find.byWidgetPredicate(
                (w) =>
                    w is AppDropdownFormField<String> &&
                    w.decoration?.labelText == '权益类型',
              ),
            )
            .onChanged!('软件订阅');
        await flush(tester);
        await tester.tap(find.text('保留现有条目'));
        await flush(tester);
        await tester.runAsync(
          () => tester.tap(find.byKey(const ValueKey('save-asset'))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('确认转换旧权益'), findsOneWidget);
        await tester.runAsync(() => tester.tap(find.text('确认转换')));
        await flush(tester);
        final after = (await service.getAssetDetail(id))!;
        expect(after.asset.assetType, 'subscription');
        expect(after.asset.itemsAuthoritative, isTrue);
        expect(after.items.single.itemType, 'balance');
        expect(after.items.single.unit, '元');
        expect(after.items.single.current, before.asset.remainingValue);
        expect(after.items.single.expiresAt, before.asset.effectiveUntil);
        expect(
          (after.extension as AssetSubscriptionData).currentPeriodEnd,
          before.asset.effectiveUntil,
        );
        expect(
          after.transactions
              .where((tx) => tx.txType != 'adjust')
              .map((tx) => tx.toJson())
              .toList(),
          before.transactions.map((tx) => tx.toJson()).toList(),
        );
        expect(find.text('可用余额'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'disabling reminders keeps preference off but warns and retries refused cancellation',
    (tester) async {
      await asset();
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      await show(tester, const SettingsCenterPage());
      await tester.runAsync(() => tester.tap(find.text('通知设置')));
      await tester.pumpAndSettle();
      refuseClear = true;
      await tester.runAsync(
        () => tester.tap(find.byType(SwitchListTile).first),
      );
      await flush(tester);
      expect(
        (await SharedPreferences.getInstance()).getBool(
          'expiry_reminder_enabled',
        ),
        isFalse,
      );
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile).first).value,
        isFalse,
      );
      expect(pending, isNotEmpty);
      expect(find.textContaining('旧提醒可能仍在排程'), findsOneWidget);
      expect(find.text('重试清理'), findsOneWidget);
      refuseClear = false;
      await tester.runAsync(() => tester.tap(find.text('重试清理')));
      await flush(tester);
      expect(pending, isEmpty);
      expect(find.text('通知已清理'), findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile).first).value,
        isFalse,
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'logout navigates with removed session and visible cleanup failure and retry',
    (tester) async {
      await asset();
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      final router = await show(tester, const SettingsPage());
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('退出登录')));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('确定')));
      await flush(tester);
      expect(await session.getCurrentUserId(), isNull);
      expect(router.routeInformationProvider.value.uri.path, '/login');
      expect(find.textContaining('通知清理失败'), findsOneWidget);
      expect(find.textContaining('旧提醒可能仍在排程'), findsOneWidget);
      expect(find.text('重试清理'), findsOneWidget);
      refuseClear = false;
      await tester.runAsync(() => tester.tap(find.text('重试清理')));
      await flush(tester);
      expect(pending, isEmpty);
      expect(find.text('通知已清理'), findsOneWidget);
      expect(await session.getCurrentUserId(), isNull);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'settings logout retry preserves planned metadata when its session expires mid-cleanup',
    (tester) async {
      await asset();
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      final router = await show(tester, const SettingsPage());
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('退出登录')));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('确定')));
      await flush(tester);
      expect(router.routeInformationProvider.value.uri.path, '/login');
      expect(find.text('重试清理'), findsOneWidget);
      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('reminder_planned', ['replacement=1']);
      });
      refuseClear = false;
      invalidateDuringPending = true;
      await tester.runAsync(() => tester.tap(find.text('重试清理')));
      await flush(tester);
      expect(invalidateDuringPending, isFalse, reason: 'fault must fire');
      expect(find.textContaining('会话已变更'), findsOneWidget);
      expect(find.text('通知已清理'), findsNothing);
      expect(
        (await SharedPreferences.getInstance()).getStringList(
          'reminder_planned',
        ),
        ['replacement=1'],
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'logout cleanup retry stops nested preference writes after the retry lease is invalidated',
    (tester) async {
      Object? failure;
      await tester.runAsync(() async {
        expect(await session.logout(), isTrue);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList('reminder_planned', ['stale=1']);
        final cleanup = NotificationService.captureCleanupAction();
        invalidateDuringPending = true;
        try {
          await cleanup.run();
        } catch (error) {
          failure = error;
        }
        expect(invalidateDuringPending, isFalse, reason: 'fault must fire');
        expect(failure, isA<ExpiredNotificationAction>());
        expect(prefs.getStringList('reminder_planned'), ['stale=1']);
      });
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'item deletion confirmation is bound to the opening session and expires after same-account re-login',
    (tester) async {
      final id = await asset();
      final itemId = await service.addItem(
        assetId: id,
        itemType: 'membership',
        name: 'session-bound item',
        expiresAt: DateTime.now().add(const Duration(days: 90)),
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.runAsync(
        () => tester.tap(find.byKey(ValueKey('delete-item-$itemId'))),
      );
      await tester.pump();
      expect(find.text('删除后不再显示该条目及余额，已发生的流水和实付会保留。'), findsOneWidget);

      final current = await tester.runAsync(() => session.getCurrentUserId());
      await tester.runAsync(
        () => session.saveUserSession(current!, password: 'fixture-password'),
      );
      await tester.runAsync(() => tester.tap(find.text('删除').last));
      await flush(tester);

      expect(await service.getItems(id), hasLength(1));
      expect(await service.getItem(itemId), isNotNull);
      expect(find.text('会话已变更，此删除操作已失效；请重新打开并确认'), findsOneWidget);
      expect(find.text('条目已删除'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'item deletion displays only the session-expired error when the binding is stale',
    (tester) async {
      final id = await asset();
      final item = await service.addItem(
        assetId: id,
        itemType: 'membership',
        name: 'wrong error target',
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.runAsync(
        () => tester.tap(find.byIcon(Icons.delete_outline).first),
      );
      await tester.pump();
      await tester.runAsync(
        () => session.saveUserSession('A', password: 'fixture-password'),
      );
      await tester.runAsync(() => tester.tap(find.text('删除').last));
      await flush(tester);
      expect(await service.getItem(item), isNotNull);
      expect(find.text('会话已变更，此删除操作已失效；请重新打开并确认'), findsOneWidget);
      expect(find.textContaining('条目不存在或不属于当前账户'), findsNothing);
      expect(find.textContaining('请先登录后再访问权益'), findsNothing);
      expect(find.textContaining('添加失败'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'marking points expired displays only the session-expired error when the binding is stale',
    (tester) async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'wrong points error target',
        initialPoints: 50,
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.runAsync(() => tester.tap(find.byTooltip('标记为过期')));
      await tester.pump();
      await tester.runAsync(
        () => session.saveUserSession('A', password: 'fixture-password'),
      );
      await tester.runAsync(() => tester.tap(find.text('标记过期')));
      await flush(tester);
      expect(
        (await service.getPointsBatchesForAsset(id)).single.status,
        'active',
      );
      expect(find.textContaining('会话已变更，此作废操作已失效'), findsOneWidget);
      expect(find.textContaining('条目权益请按条目操作'), findsNothing);
      expect(find.textContaining('请先登录后再访问权益'), findsNothing);
      expect(find.textContaining('操作失败'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'points domain StateError is not mislabeled as an expired session',
    (tester) async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'domain error classification',
        initialPoints: 50,
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.runAsync(() => tester.tap(find.byTooltip('标记为过期')));
      await tester.pump();
      expect(find.textContaining('过期后不可再用'), findsOneWidget);
      final epoch = SessionNotificationAction.commitEpoch.value;
      // A legitimate same-session change makes old batch mutation unavailable.
      // The real service throws its domain StateError; no synthetic service body.
      await tester.runAsync(
        () => service.addItem(
          assetId: id,
          itemType: 'points',
          name: 'new authoritative item',
          baseline: 50,
          current: 50,
        ),
      );
      final beforeAsset = await db.getAssetById(id, userId: 'A');
      final beforeBatches = await db.select(db.pointsBatch).get();
      final beforeItems = await service.getItems(id);
      final beforeSchedules = schedules;
      final beforePending = Map<int, Map<dynamic, dynamic>>.of(pending);
      expect(SessionNotificationAction.commitEpoch.value, epoch);
      await tester.runAsync(() => tester.tap(find.text('标记过期')));
      await flush(tester);
      expect(
        find.textContaining('操作失败: Bad state: 条目权益请按条目操作'),
        findsOneWidget,
      );
      expect(find.textContaining('会话已变更，此作废操作已失效'), findsNothing);
      expect(find.textContaining('已标记过期'), findsNothing);
      expect(SessionNotificationAction.commitEpoch.value, epoch);
      expect(await db.getAssetById(id, userId: 'A'), beforeAsset);
      expect(await db.select(db.pointsBatch).get(), beforeBatches);
      expect(await service.getItems(id), beforeItems);
      expect(schedules, beforeSchedules);
      expect(pending, beforePending);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'marking points expired is bound to the opening session and expires after same-account re-login',
    (tester) async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'session-bound points',
        initialPoints: 50,
        effectiveUntil: DateTime.now().add(const Duration(days: 90)),
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.runAsync(() => tester.tap(find.byTooltip('标记为过期')));
      await tester.pump();
      expect(find.textContaining('过期后不可再用'), findsOneWidget);

      final current = await tester.runAsync(() => session.getCurrentUserId());
      await tester.runAsync(
        () => session.saveUserSession(current!, password: 'fixture-password'),
      );
      await tester.runAsync(() => tester.tap(find.text('标记过期')));
      await flush(tester);

      expect(
        (await service.getPointsBatchesForAsset(id)).single.status,
        'active',
      );
      expect(find.textContaining('会话已变更，此作废操作已失效'), findsOneWidget);
      expect(find.textContaining('已标记过期'), findsNothing);
      expect(find.textContaining('操作失败'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'asset renewal preserves saved expiry when scheduling partially fails',
    (tester) async {
      final id = await asset();
      final before = (await service.getAssetDetail(id))!.asset.effectiveUntil!;
      await show(tester, AssetDetailPage(assetId: id));
      failSchedule = true;
      await tester.runAsync(() => tester.tap(find.text('续费')));
      await flush(tester);
      await tester.runAsync(() => tester.tap(find.text('顺延 1 个月')));
      await flush(tester);
      // 月末夹紧：1 月 29 日 +1 个月 = 2 月 28 日（产品语义），
      // 用 DateTime(y, m+1, d) 归一化会在短月得到 3 月 1 日，属于断言写法错误。
      expect(
        (await service.getAssetDetail(id))!.asset.effectiveUntil,
        AppDateUtils.addCalendarMonths(before, 1),
      );
      expect(find.textContaining('提醒更新失败'), findsOneWidget);
      expect(find.textContaining('提醒已更新'), findsNothing);
      expect(find.text('重试提醒'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'asset renewal updates the authoritative service item and contract',
    (tester) async {
      final old = DateTime(2030, 1, 31);
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'renew subscription',
        currentPeriodEnd: old,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'service period',
        expiresAt: old,
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.ensureVisible(find.byKey(ValueKey('renew-asset-$id')));
      await tester.runAsync(
        () => tester.tap(find.byKey(ValueKey('renew-asset-$id'))),
      );
      await flush(tester);
      await tester.runAsync(() => tester.tap(find.text('顺延 1 个月')));
      await flush(tester);
      final expected = DateTime(2030, 2, 28);
      expect((await service.getItem(item))!.expiresAt, expected);
      expect(
        (await db.getSubscriptionExtension(id, userId: 'A'))!.currentPeriodEnd,
        expected,
      );
      expect(
        (await NotificationService.collectRefs(service)).single.expireAt,
        expected,
      );
      expect(find.textContaining('已续至 2030-02-28'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'asset renewal asks which item to extend and leaves the other unchanged',
    (tester) async {
      final old = DateTime(2030, 1, 15);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'multiple deadlines',
      );
      final first = await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'choose first',
        expiresAt: old,
      );
      final second = await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'keep second',
        expiresAt: DateTime(2030, 3, 1),
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.ensureVisible(find.byKey(ValueKey('renew-asset-$id')));
      await tester.runAsync(
        () => tester.tap(find.byKey(ValueKey('renew-asset-$id'))),
      );
      await flush(tester);
      expect(find.text('选择要续期的条目'), findsOneWidget);
      await tester.runAsync(
        () => tester.tap(find.textContaining('choose first ·')),
      );
      await flush(tester);
      await tester.runAsync(() => tester.tap(find.text('顺延 1 个月')));
      await flush(tester);
      expect((await service.getItem(first))!.expiresAt, DateTime(2030, 2, 15));
      expect((await service.getItem(second))!.expiresAt, DateTime(2030, 3, 1));
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'asset edit stays saved when notification cancellation is refused',
    (tester) async {
      final id = await asset();
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      await show(tester, AssetDetailPage(assetId: id));
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.byIcon(Icons.edit_outlined)));
      await flush(tester);
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '备注（可选）',
        ),
        'saved remark',
      );
      await tester.runAsync(() => tester.tap(find.text('保存')));
      await flush(tester);
      expect((await service.getAssetDetail(id))!.asset.remark, 'saved remark');
      expect(find.textContaining('已保存，但提醒更新失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('first entry saves account, phone and email with the asset', (
    tester,
  ) async {
    final router = await show(tester, const AddAssetPage());
    router.go('/');
    await flush(tester);
    router.push<void>('/page');
    await flush(tester);
    final selector = tester.widget<DropdownButton<String>>(
      find.descendant(
        of: find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
        matching: find.byType(DropdownButton<String>),
      ),
    );
    selector.onChanged!('custom');
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '输入商户名称',
      ),
      'contact merchant',
    );
    await flush(tester);
    for (final entry in {
      'asset-account': 'first-account',
      'asset-phone': '13800000000',
      'asset-email': 'first@example.test',
    }.entries) {
      await tester.ensureVisible(find.byKey(ValueKey(entry.key)));
      await tester.enterText(find.byKey(ValueKey(entry.key)), entry.value);
    }
    await tester.runAsync(() => tester.tap(find.text('保存')));
    await flush(tester);
    final saved = (await service.getAllAssetsWithPlatform()).single.asset;
    expect(saved.cardNumber, 'first-account');
    expect(saved.bindingPhone, '13800000000');
    expect(saved.bindingEmail, 'first@example.test');
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'detail opens complete prefilled editor; changing type keeps identity and history',
    (tester) async {
      final id = await asset();
      await service.updateAsset(
        AssetBaseCompanion(
          id: Value(id),
          cardNumber: const Value('old-account'),
          bindingPhone: const Value('123'),
          bindingEmail: const Value('old@example.test'),
          subCategory: const Value('储值预存卡'),
        ),
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'existing balance',
        unit: '元',
        baseline: 10,
        current: 8,
      );
      final history = (await service.getAssetDetail(
        id,
      ))!.transactions.map((tx) => tx.toJson()).toList();
      await show(tester, AssetDetailPage(assetId: id));
      await tester.tap(find.byTooltip('编辑'));
      await flush(tester);
      expect(find.text('编辑权益'), findsOneWidget);
      expect(
        tester
            .widget<TextFormField>(find.byKey(const ValueKey('asset-account')))
            .controller!
            .text,
        'old-account',
      );
      await expandTypes(tester);
      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is AppDropdownFormField<String> &&
              w.decoration?.labelText == '权益类型',
        ),
      );
      await flush(tester);
      await tester.scrollUntilVisible(
        find.text('软件订阅'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text('软件订阅').last);
      await flush(tester);
      expect(tester.takeException(), isNull, reason: 'type choice dialog');
      expect(find.text('切换权益类型'), findsOneWidget);
      await tester.tap(find.text('保留现有条目'));
      await flush(tester);
      expect(
        tester.takeException(),
        isNull,
        reason: 'type changed with old items retained',
      );
      await tester.ensureVisible(find.byKey(const ValueKey('asset-account')));
      await tester.enterText(
        find.byKey(const ValueKey('asset-account')),
        'updated-account',
      );
      await tester.enterText(find.byKey(const ValueKey('asset-phone')), '');
      await tester.enterText(
        find.byKey(const ValueKey('asset-email')),
        'new@example.test',
      );
      await tester.runAsync(() => tester.tap(find.text('保存')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('确认权益变更'), findsOneWidget);
      await tester.runAsync(() => tester.tap(find.text('确认保存')));
      await flush(tester);
      expect(tester.takeException(), isNull, reason: 'saved type edit');
      final after = (await service.getAssetDetail(id))!;
      expect(after.asset.subCategory, '软件订阅');
      expect(after.asset.assetType, 'subscription');
      expect(after.asset.cardNumber, 'updated-account');
      expect(after.asset.bindingPhone, isNull);
      expect(after.asset.bindingEmail, 'new@example.test');
      expect(after.items.single.id, item);
      expect(after.items.single.current, 8);
      expect(after.transactions.map((tx) => tx.toJson()).toList(), history);
      expect(find.text('编辑权益'), findsNothing);
      final typeRow = find
          .ancestor(of: find.text('类型'), matching: find.byType(Row))
          .first;
      await tester.ensureVisible(typeRow);
      await flush(tester);
      expect(
        find.descendant(of: typeRow, matching: find.text('软件订阅')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: typeRow, matching: find.text('储值预存卡')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('saving waits for the chosen type before returning to detail', (
    tester,
  ) async {
    final id = await asset();
    await service.updateAsset(
      AssetBaseCompanion(id: Value(id), subCategory: const Value('储值预存卡')),
    );
    final catalog = _DelayedTypeCatalog();
    await show(tester, AssetDetailPage(assetId: id), catalog: catalog);
    await tester.tap(find.byTooltip('编辑'));
    await flush(tester);
    await expandTypes(tester);
    final gate = Completer<void>();
    catalog.selectionGate = gate;
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is AppDropdownFormField<String> &&
            w.decoration?.labelText == '权益类型',
      ),
    );
    await flush(tester);
    await tester.scrollUntilVisible(
      find.text('软件订阅'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.text('软件订阅').last);
    await flush(tester);
    await tester.tap(find.text('保留现有条目'));
    await flush(tester);
    expect(
      tester
          .widget<ElevatedButton>(find.byKey(const ValueKey('save-asset')))
          .onPressed,
      isNull,
      reason:
          'type lookup has not finished; saving must not write the old type',
    );
    expect((await service.getAssetDetail(id))!.asset.subCategory, '储值预存卡');
    gate.complete();
    await flush(tester);
    await tester.runAsync(
      () => tester.tap(find.byKey(const ValueKey('save-asset'))),
    );
    await confirmLegacyConversion(tester);
    expect((await service.getAssetDetail(id))!.asset.subCategory, '软件订阅');
    final typeRow = find
        .ancestor(of: find.text('类型'), matching: find.byType(Row))
        .first;
    await tester.ensureVisible(typeRow);
    await flush(tester);
    expect(
      find.descendant(of: typeRow, matching: find.text('软件订阅')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'failed type lookup restores the displayed selection and permits retry',
    (tester) async {
      final id = await asset();
      await service.updateAsset(
        AssetBaseCompanion(id: Value(id), subCategory: const Value('储值预存卡')),
      );
      final catalog = _DelayedTypeCatalog();
      await show(tester, AssetDetailPage(assetId: id), catalog: catalog);
      await tester.tap(find.byTooltip('编辑'));
      await flush(tester);
      await expandTypes(tester);
      final typeField = find.byWidgetPredicate(
        (w) =>
            w is AppDropdownFormField<String> &&
            w.decoration?.labelText == '权益类型',
      );
      catalog.failNextSelection = true;
      for (final fails in [true, false]) {
        await tester.tap(typeField);
        await flush(tester);
        await tester.scrollUntilVisible(
          find.text('软件订阅'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(find.text('软件订阅').last);
        await flush(tester);
        await tester.tap(find.text('保留现有条目'));
        await flush(tester);
        final dropdown = tester.widget<DropdownButton<String>>(
          find.descendant(
            of: typeField,
            matching: find.byType(DropdownButton<String>),
          ),
        );
        expect(dropdown.value, fails ? '储值预存卡' : '软件订阅');
        expect(
          tester
              .widget<ElevatedButton>(find.byKey(const ValueKey('save-asset')))
              .onPressed,
          isNotNull,
        );
        expect(tester.takeException(), isNull);
      }
      await tester.runAsync(
        () => tester.tap(find.byKey(const ValueKey('save-asset'))),
      );
      await confirmLegacyConversion(tester);
      expect((await service.getAssetDetail(id))!.asset.subCategory, '软件订阅');
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'leaving during type lookup does not save or update the closed editor',
    (tester) async {
      final id = await asset();
      await service.updateAsset(
        AssetBaseCompanion(id: Value(id), subCategory: const Value('储值预存卡')),
      );
      final before = (await service.getAssetDetail(id))!;
      final catalog = _DelayedTypeCatalog();
      await show(tester, AssetDetailPage(assetId: id), catalog: catalog);
      await tester.tap(find.byTooltip('编辑'));
      await flush(tester);
      await expandTypes(tester);
      final gate = Completer<void>();
      catalog.selectionGate = gate;
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      tester
          .widget<AppDropdownFormField<String>>(
            find.byWidgetPredicate(
              (w) =>
                  w is AppDropdownFormField<String> &&
                  w.decoration?.labelText == '权益类型',
            ),
          )
          .onChanged!('软件订阅');
      await flush(tester);
      await tester.tap(find.text('保留现有条目'));
      await flush(tester);
      await tester.pageBack();
      await flush(tester);
      expect(find.byType(AddAssetPage), findsNothing);
      gate.complete();
      await flush(tester);
      final after = (await service.getAssetDetail(id))!;
      expect(after.asset.toJson(), before.asset.toJson());
      expect(
        after.transactions.map((tx) => tx.toJson()).toList(),
        before.transactions.map((tx) => tx.toJson()).toList(),
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'changing merchant in editor preserves the existing type and quantities',
    (tester) async {
      final id = await asset();
      await service.updateAsset(
        AssetBaseCompanion(
          id: Value(id),
          categoryId: const Value('daily'),
          subCategory: const Value('会员卡'),
        ),
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'saved balance',
        unit: '枚',
        current: 7,
      );
      final merchant = await service.insertMerchant(
        MerchantsCompanion.insert(name: 'new platform', category: 'custom'),
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.tap(find.byTooltip('编辑'));
      await flush(tester);
      expect(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.suffixText == '枚',
        ),
        findsNWidgets(2),
      );
      final selector = tester.widget<DropdownButton<String>>(
        find.descendant(
          of: find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
          matching: find.byType(DropdownButton<String>),
        ),
      );
      selector.onChanged!(merchant.toString());
      await flush(tester);
      await tester.runAsync(() => tester.tap(find.text('保存')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => tester.tap(find.text('确认保存')));
      await flush(tester);
      final after = (await service.getAssetDetail(id))!;
      expect(after.asset.platformId, merchant);
      expect(after.asset.assetType, 'stored_value');
      expect(after.asset.categoryId, 'daily');
      expect(after.asset.subCategory, '会员卡');
      expect(after.items.single.id, item);
      expect(after.items.single.current, 7);
      expect(after.items.single.unit, '枚');
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'old expired subscription edits as a date period without negative service quantities',
    (tester) async {
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'old expired',
        currentPeriodStart: DateTime(2000),
        currentPeriodEnd: DateTime(2001),
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.tap(find.byTooltip('编辑'));
      await flush(tester);
      await tester.enterText(
        find.byKey(const ValueKey('asset-account')),
        'legacy-account',
      );
      await tester.runAsync(() => tester.tap(find.text('保存')));
      await flush(tester);
      final after = (await service.getAssetDetail(id))!;
      expect(after.asset.cardNumber, 'legacy-account');
      expect(after.items, isEmpty);
      expect(after.asset.itemsAuthoritative, isFalse);
      expect(after.asset.effectiveUntil, DateTime(2001));
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'editor hides previous account information immediately when session changes',
    (tester) async {
      final id = await asset();
      await service.updateAsset(
        AssetBaseCompanion(
          id: Value(id),
          cardNumber: const Value('private-account'),
        ),
      );
      await show(tester, AssetDetailPage(assetId: id));
      await tester.tap(find.byTooltip('编辑'));
      await flush(tester);
      expect(find.byKey(const ValueKey('asset-account')), findsOneWidget);
      SessionNotificationAction.invalidate();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('asset-account')), findsNothing);
      expect(find.text('会话已变更，请重新打开编辑'), findsOneWidget);
      expect(find.text('保存'), findsNothing);
      expect(
        (await service.getAssetDetail(id))!.asset.cardNumber,
        'private-account',
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'edit route cannot rebind an old opening intent to a replacement session',
    (tester) async {
      final id = await asset();
      final openingGeneration = SessionNotificationAction.commitEpoch.value;
      SessionNotificationAction.invalidate();
      await show(
        tester,
        AddAssetPage(assetId: id, sessionGeneration: openingGeneration),
      );
      expect(find.byKey(const ValueKey('asset-account')), findsNothing);
      expect(find.text('会话已变更，请重新打开编辑'), findsOneWidget);
      expect(find.text('保存'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('leaving complete editor without saving keeps original profile', (
    tester,
  ) async {
    final id = await asset();
    final before = (await service.getAssetDetail(id))!.asset.toJson();
    await show(tester, AssetDetailPage(assetId: id));
    await tester.tap(find.byTooltip('编辑'));
    await flush(tester);
    await tester.enterText(
      find.byKey(const ValueKey('asset-account')),
      'discard',
    );
    await tester.pageBack();
    await flush(tester);
    expect((await service.getAssetDetail(id))!.asset.toJson(), before);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'status change stays saved when notification cancellation is refused',
    (tester) async {
      final id = await asset();
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      await show(tester, AssetDetailPage(assetId: id));
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('冻结').last));
      await flush(tester);
      expect((await service.getAssetDetail(id))!.asset.status, 'frozen');
      expect(find.textContaining('状态已更新为冻结，但提醒更新失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'item deletion remains committed and warns when cancellation fails',
    (tester) async {
      final id = await asset();
      final item = await service.addItem(
        assetId: id,
        itemType: 'membership',
        name: 'insurance',
        expiresAt: DateTime.now().add(const Duration(days: 90)),
      );
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      await show(tester, AssetDetailPage(assetId: id));
      refuseClear = true;
      await tester.runAsync(
        () => tester.tap(find.byKey(ValueKey('delete-item-$item'))),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('删除').last));
      await flush(tester);
      expect(await service.getItems(id), isEmpty);
      expect(find.textContaining('条目已删除，但提醒更新失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'marking points expired preserves loss and exposes notification failure',
    (tester) async {
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'points',
        initialPoints: 50,
        effectiveUntil: DateTime.now().add(const Duration(days: 90)),
      );
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      await show(tester, AssetDetailPage(assetId: id));
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.byTooltip('标记为过期')));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('标记过期')));
      await flush(tester);
      expect(
        (await service.getPointsBatchesForAsset(id)).single.status,
        'expired',
      );
      expect(find.textContaining('已标记过期，计入损失 50，但提醒更新失败'), findsOneWidget);
      expect(find.textContaining('操作失败'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'deleting the final asset from detail returns to an empty asset list',
    (tester) async {
      final id = await asset();
      final router = await show(tester, const AssetListPage());
      expect(find.text('fixture'), findsOneWidget);
      await tester.runAsync(() => tester.tap(find.text('fixture')));
      await flush(tester);
      expect(find.text('权益详情'), findsOneWidget);
      expect(router.canPop(), isTrue);
      await tester.runAsync(() => tester.tap(find.byTooltip('删除权益')));
      await flush(tester);
      await tester.runAsync(() => tester.tap(find.text('删除').last));
      await flush(tester);
      expect(router.routeInformationProvider.value.uri.path, '/page');
      expect(await service.getAssetDetail(id), isNull);
      expect(find.text('fixture'), findsNothing);
      expect(find.text('暂无权益'), findsOneWidget);
      expect(find.textContaining('加载失败'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'asset deletion navigates without hiding failed notification cleanup',
    (tester) async {
      final id = await asset();
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      final router = await show(tester, AssetDetailPage(assetId: id));
      router.go('/');
      await flush(tester);
      router.push<void>('/page');
      await flush(tester);
      refuseClear = true;
      await tester.runAsync(
        () => tester.tap(find.byIcon(Icons.delete_outline).first),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('删除').last));
      await flush(tester);
      expect(await service.getAssetDetail(id), isNull);
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(find.textContaining('权益已删除，但提醒更新失败'), findsOneWidget);
      expect(find.text('重试提醒'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final icon in [Icons.add, Icons.remove]) {
    testWidgets(
      'reminder days ${icon.codePoint} saves setting separately from failed scheduling',
      (tester) async {
        await asset();
        await show(tester, const SettingsCenterPage());
        await tester.runAsync(() => tester.tap(find.text('通知设置')));
        await tester.pumpAndSettle();
        failSchedule = true;
        await tester.runAsync(() => tester.tap(find.byIcon(icon)));
        await flush(tester);
        expect(
          (await SharedPreferences.getInstance()).getInt('reminder_days'),
          icon == Icons.add ? 31 : 29,
        );
        expect(find.textContaining('提前提醒天数已保存，但提醒更新失败'), findsOneWidget);
        expect(find.text('重试提醒'), findsOneWidget);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'asset creation stays saved and navigates despite notification failure',
    (tester) async {
      await asset();
      expect(
        await tester.runAsync(() => NotificationService.syncFor(service)),
        isTrue,
      );
      final router = await show(tester, const AddAssetPage());
      router.go('/');
      await flush(tester);
      router.push<void>('/page');
      await flush(tester);
      final selector = tester.widget<DropdownButton<String>>(
        find.descendant(
          of: find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
          matching: find.byType(DropdownButton<String>),
        ),
      );
      selector.onChanged!('custom');
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '输入商户名称',
        ),
        'new merchant',
      );
      await flush(tester);
      refuseClear = true;
      await tester.runAsync(() => tester.tap(find.text('保存')));
      await flush(tester);
      expect(await service.getAllAssetsWithPlatform(), hasLength(2));
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(find.textContaining('权益已添加，但提醒更新失败'), findsOneWidget);
      expect(find.textContaining('添加失败'), findsNothing);
      expect(find.text('重试提醒'), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final names in [
    ('  测试商户  ', '测试商户'),
    ('  Test Merchant  ', 'test merchant'),
  ]) {
    testWidgets('custom save reuses whitespace legacy merchant ID ${names.$1}', (
      tester,
    ) async {
      await service.getAllMerchants();
      await db.delete(db.merchants).go();
      // Deliberately bypass the service's trim on insert: this is legacy DB data.
      final merchantId = await db
          .into(db.merchants)
          .insert(
            MerchantsCompanion.insert(
              name: names.$1,
              category: 'custom',
              userId: const Value('A'),
            ),
          );
      await saveCatalogFixture(
        db,
        merchantId,
        names.$1,
        {
          '会员卡': const [EquityItemTemplate(type: 'balance', name: 'ID余额')],
        },
        owner: 'A',
        knownMerchants: {merchantId: names.$1},
      );
      final router = await show(tester, const AddAssetPage());
      router.go('/');
      await flush(tester);
      router.push<void>('/page');
      await flush(tester);
      DropdownButton<String> dropdown(String label) =>
          tester.widget<DropdownButton<String>>(
            find.descendant(
              of: find.widgetWithText(DropdownButtonFormField<String>, label),
              matching: find.byType(DropdownButton<String>),
            ),
          );
      dropdown('选择商户').onChanged!('custom');
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '输入商户名称',
        ),
        names.$2,
      );
      await flush(tester);
      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is AppDropdownFormField<String> &&
              w.decoration?.labelText == '权益类型',
        ),
      );
      await flush(tester);
      await tester.tap(find.text('会员卡').last);
      await flush(tester);
      expect(find.text('ID余额'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextFormField, '当前余额'), '0');
      await tester.runAsync(() => tester.tap(find.text('保存')));
      await flush(tester);
      final saved = await service.getAllAssetsWithPlatform();
      expect(saved, hasLength(1));
      expect(saved.single.asset.platformId, merchantId);
      expect(await service.getAllMerchants(), hasLength(1));
      expect(router.routeInformationProvider.value.uri.path, '/');
      expect(find.textContaining('添加失败'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('capture toggle reports native refusal and supports retry', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const capture = MethodChannel('omnipass/secure_screen');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var refuse = true;
    messenger.setMockMethodCallHandler(capture, (_) async {
      if (refuse) throw PlatformException(code: 'unavailable');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(capture, null));
    await show(tester, const SettingsCenterPage());
    await tester.tap(find.text('安全设置'));
    await flush(tester);
    final toggle = find.widgetWithText(SwitchListTile, '禁止截屏与后台预览');
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    await tester.runAsync(() => tester.tap(toggle));
    await flush(tester);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(find.text('截屏保护设置未能完成，请检查开关状态并重试'), findsOneWidget);
    refuse = false;
    await tester.runAsync(() => tester.tap(toggle));
    await flush(tester);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('macOS capture protection works on a best-effort basis', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const capture = MethodChannel('omnipass/secure_screen');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(capture, (call) async {
      if (call.method == 'supportsCaptureGuard') return true;
      calls++;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(capture, null));
    // 同文件前面的用例可能把开关打开过：先归零，避免顺序依赖。
    await tester.runAsync(() async {
      await CaptureGuard.apply(false);
      SharedPreferences.setMockInitialValues({});
    });
    calls = 0;

    await show(tester, const SettingsCenterPage());
    await tester.tap(find.text('安全设置'));
    await flush(tester);
    final toggle = find.widgetWithText(SwitchListTile, '禁止截屏与后台预览');
    final tile = tester.widget<SwitchListTile>(toggle);
    expect(tile.value, isFalse);
    expect(tile.onChanged, isNotNull, reason: 'macOS 现在支持尽力而为的保护');
    // 文案必须如实说明挡不住系统截图，不能给「万无一失」的错觉。
    expect(find.textContaining('系统截图'), findsOneWidget);
    expect(find.textContaining('仍可能成功'), findsOneWidget);

    await tester.runAsync(() => tester.tap(toggle));
    await flush(tester);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(calls, greaterThan(0));
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'recovery dialog explains code-required accounts and weak legacy matching',
    (tester) async {
      await show(tester, const SettingsCenterPage());
      await tester.runAsync(() => tester.tap(find.text('安全设置')));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('恢复码')));
      await flush(tester);
      expect(find.textContaining('已启用恢复码账户重置密码需提供'), findsOneWidget);
      expect(find.textContaining('本机信息匹配较弱，不证明邮箱所有权'), findsOneWidget);
      expect(find.textContaining('唯一的身份凭据'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('successful points expiry retains the business loss warning', (
    tester,
  ) async {
    final id = await service.createPointsAsset(
      platformId: 1,
      name: 'points',
      initialPoints: 50,
      effectiveUntil: DateTime.now().add(const Duration(days: 90)),
    );
    await show(tester, AssetDetailPage(assetId: id));
    await tester.runAsync(() => tester.tap(find.byTooltip('标记为过期')));
    await tester.pumpAndSettle();
    await tester.runAsync(() => tester.tap(find.text('标记过期')));
    await flush(tester);
    expect(
      tester.widget<SnackBar>(find.byType(SnackBar)).backgroundColor,
      AppTheme.warning,
    );
    expect(find.text('已标记过期，计入损失 50'), findsOneWidget);
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final failure in ['refused cancelAll', 'partial schedule']) {
    testWidgets(
      'item renewal preserves saved date and reports $failure without claiming update',
      (tester) async {
        final id = await asset();
        final oldExpiry = DateTime.now().add(const Duration(days: 90));
        final itemId = await service.addItem(
          assetId: id,
          itemType: 'membership',
          name: 'insurance',
          expiresAt: oldExpiry,
        );
        expect(
          await tester.runAsync(() => NotificationService.syncFor(service)),
          isTrue,
        );
        await show(tester, AssetDetailPage(assetId: id));
        refuseClear = failure == 'refused cancelAll';
        failSchedule = failure == 'partial schedule';
        schedules = 0;
        final renew = find.descendant(
          of: find.byKey(ValueKey('item-row-$itemId')),
          matching: find.text('续费'),
        );
        await tester.ensureVisible(renew);
        await tester.runAsync(() => tester.tap(renew));
        await tester.pumpAndSettle();
        await tester.runAsync(() => tester.tap(find.text('顺延 1 个月')));
        await flush(tester);
        final saved = (await service.getItems(
          id,
        )).singleWhere((i) => i.id == itemId);
        expect(saved.expiresAt, AppDateUtils.addCalendarMonths(oldExpiry, 1));
        expect(find.textContaining('已续至'), findsOneWidget);
        expect(find.textContaining('提醒更新失败'), findsOneWidget);
        expect(find.textContaining('提醒已更新'), findsNothing);
        expect(find.text('重试提醒'), findsOneWidget);
        refuseClear = false;
        failSchedule = false;
        await tester.runAsync(() => tester.tap(find.text('重试提醒')));
        await flush(tester);
        expect(find.text('提醒已更新'), findsOneWidget);
        expect((await service.getItems(id)).single.expiresAt, saved.expiresAt);
        expect(pending, isNotEmpty);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'delete confirmation is bound to the opening session and expires after same-account re-login',
    (tester) async {
      final id = await asset();
      await show(tester, AssetDetailPage(assetId: id));
      await tester.runAsync(
        () => tester.tap(find.byIcon(Icons.delete_outline)),
      );
      await tester.pump();
      expect(find.text('确定要移除这个权益吗？已发生的交易记录仍会保留。'), findsOneWidget);

      final current = await tester.runAsync(() => session.getCurrentUserId());
      await tester.runAsync(
        () => session.saveUserSession(current!, password: 'fixture-password'),
      );
      await tester.runAsync(() => tester.tap(find.text('删除').last));
      await flush(tester);

      expect(
        await tester.runAsync(() => service.getAssetDetail(id)),
        isNotNull,
      );
      expect(find.text('会话已变更，此删除操作已失效；请重新打开并确认'), findsOneWidget);
      expect(find.text('删除权益'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
