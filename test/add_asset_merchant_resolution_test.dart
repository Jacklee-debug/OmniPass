import 'support/catalog_write.dart';
import 'dart:async';
import 'support/authenticated_fixture.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _DelayedCategoriesDatabase extends AppDatabase {
  _DelayedCategoriesDatabase() : super.test(NativeDatabase.memory());
  bool delay = false;
  final requests = <Completer<List<PlatformCategoryData>>>[];
  @override
  Future<List<PlatformCategoryData>> getAllPlatformCategories(String userId) {
    if (!delay) return super.getAllPlatformCategories(userId);
    final request = Completer<List<PlatformCategoryData>>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _DelayedCategoriesDatabase db;
  late AssetService service;
  late List<PlatformCategoryData> categories;
  late int bankCategory;
  late int a;
  late int b;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    db = _DelayedCategoriesDatabase();
    service = AssetService(db, currentUserId: () async => 'probe-user');
    await service.getAllMerchants();
    await db.delete(db.merchants).go();
    // 分类清单锁死：直接用种子里已有的类型，不再新建分类。
    final seeded = await db.getAllPlatformCategories('probe-user');
    bankCategory = seeded.firstWhere((c) => c.name == '银行').id;
    final videoCategory = seeded.firstWhere((c) => c.name == '在线影视').id;
    a = await service.insertMerchant(
      MerchantsCompanion.insert(
        name: '独立验收甲',
        category: 'custom',
        platformCategoryId: Value(bankCategory),
      ),
    );
    b = await service.insertMerchant(
      MerchantsCompanion.insert(
        name: '独立验收乙',
        category: 'custom',
        platformCategoryId: Value(videoCategory),
      ),
    );
    categories = await db.getAllPlatformCategories('probe-user');
  });
  tearDown(() => db.close());

  Finder field(String label) =>
      find.widgetWithText(DropdownButtonFormField<String>, label);
  DropdownButton<String> dropdown(WidgetTester tester, String label) =>
      tester.widget<DropdownButton<String>>(
        find.descendant(
          of: field(label),
          matching: find.byType(DropdownButton<String>),
        ),
      );
  List<String> varieties(WidgetTester tester) =>
      (dropdown(tester, '权益类型').items ?? const [])
          .map((item) => item.value!)
          .toList();
  Future<void> open(WidgetTester tester, {GoRouter? router}) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: router == null
            ? const MaterialApp(home: AddAssetPage())
            : MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> select(WidgetTester tester, String id) async {
    dropdown(tester, '选择商户').onChanged!(id);
    await tester.pumpAndSettle();
  }

  Future<void> custom(WidgetTester tester, String name) async {
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '输入商户名称',
      ),
      name,
    );
    await tester.pumpAndSettle();
  }

  for (final fixture in [
    (name: '  Test Merchant  ', custom: false, failChild: false),
    (name: '　 空白中文商户 \t', custom: false, failChild: false),
    (name: '  Test Merchant  ', custom: true, failChild: false),
    (name: '　 空白中文商户 \t', custom: true, failChild: false),
    (name: ' Atomic rollback ', custom: false, failChild: true),
  ]) {
    final merchantName = fixture.name;
    testWidgets(
      '${fixture.custom ? 'custom trim/case' : 'ordinary dropdown'} retains whitespace merchant ID catalog: $merchantName',
      (tester) async {
        // Bypass service normalization to model a genuine persisted legacy row.
        final id = await db
            .into(db.merchants)
            .insert(
              MerchantsCompanion.insert(
                name: merchantName,
                category: 'custom',
                userId: const Value('probe-user'),
              ),
            );
        await saveCatalogFixture(
          db,
          id,
          merchantName,
          {
            '会员卡': [
              EquityItemTemplate(
                type: 'balance',
                name: 'ID余额',
                baseline: '123',
              ),
              if (fixture.failChild)
                const EquityItemTemplate(
                  type: 'balance',
                  name: 'rollback child',
                  baseline: '7',
                ),
            ],
          },
          owner: 'probe-user',
          knownMerchants: {id: merchantName},
        );
        const channel = MethodChannel(
          'dexterous.com/flutter/local_notifications',
        );
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        MacOSFlutterLocalNotificationsPlugin.registerWith();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              switch (call.method) {
                case 'initialize':
                case 'requestPermissions':
                  return true;
                case 'cancelAll':
                  return null;
                case 'pendingNotificationRequests':
                  return <Map<String, dynamic>>[];
                default:
                  throw MissingPluginException(call.method);
              }
            });
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });
        await tester.runAsync(
          () => SessionManager(db).saveFixtureSession(db, 'probe-user'),
        );
        await NotificationService.init();
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('destination')),
            ),
            GoRoute(path: '/page', builder: (_, _) => const AddAssetPage()),
          ],
        );
        addTearDown(router.dispose);
        await open(tester, router: router);
        router.push<void>('/page');
        await tester.pumpAndSettle();
        await tester.tap(field('选择商户'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(fixture.custom ? '✏️ 自定义商户' : merchantName).last,
        );
        await tester.pumpAndSettle();
        if (fixture.custom) {
          await custom(tester, '  ${merchantName.trim().toLowerCase()}  ');
        }
        await tester.tap(find.text('请选择权益类型').first);
        await tester.pumpAndSettle();
        expect(find.text('会员卡'), findsWidgets, reason: '面板里应有该权益类型');
        await tester.tap(find.text('会员卡').last);
        await tester.pumpAndSettle();
        expect(find.text('ID余额'), findsOneWidget);
        final baseline = tester
            .widgetList<TextField>(find.byType(TextField))
            .firstWhere((w) => w.decoration?.labelText == '初始储值（选填）');
        expect(baseline.controller!.text, '123');
        final current = find.widgetWithText(TextFormField, '当前余额');
        await tester.ensureVisible(current.first);
        await tester.enterText(current.first, '123');
        if (fixture.failChild) await tester.enterText(current.last, '7');
        final sequencesBefore =
            (await db
                    .customSelect('SELECT * FROM sqlite_sequence ORDER BY name')
                    .get())
                .map((r) => r.data)
                .toList();
        if (fixture.failChild) {
          await db.customStatement(
            "CREATE TRIGGER reject_second_child BEFORE INSERT ON asset_items WHEN NEW.name = 'rollback child' BEGIN SELECT RAISE(ABORT, 'synthetic child failure'); END",
          );
        }
        await tester.runAsync(() async {
          await tester.tap(find.text('保存'));
          await Future<void>.delayed(const Duration(milliseconds: 100));
        });
        await tester.pumpAndSettle();
        if (fixture.failChild) {
          expect(await db.getAllAssets(userId: 'probe-user'), isEmpty);
          expect(await db.select(db.assetItems).get(), isEmpty);
          expect(await db.select(db.assetPoints).get(), isEmpty);
          expect(await db.select(db.assetStoredValue).get(), isEmpty);
          expect(await db.select(db.assetSubscription).get(), isEmpty);
          expect(await db.select(db.pointsBatch).get(), isEmpty);
          expect(
            (await db
                    .customSelect('SELECT * FROM sqlite_sequence ORDER BY name')
                    .get())
                .map((r) => r.data)
                .toList(),
            sequencesBefore,
          );
          expect(
            (await SharedPreferences.getInstance()).getString(
              'merchant_scene_hints',
            ),
            isNull,
          );
          expect(find.textContaining('添加失败'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          debugDefaultTargetPlatformOverride = null;
          return;
        }
        final saved = (await service.getAllAssetsWithPlatform()).single.asset;
        expect(saved.platformId, id);
        expect(saved.subCategory, '会员卡');
        final items = await db.select(db.assetItems).get();
        expect(items, hasLength(1));
        expect(items.single.assetId, saved.id);
        expect(items.single.name, 'ID余额');
        expect(items.single.baseline, 123);
        expect(items.single.current, 123);
        expect((await db.getMerchantById(id, 'probe-user'))!.name, merchantName);
        expect(await db.getMerchantById(id, 'test'), isNull);
        expect(router.routeInformationProvider.value.uri.path, '/');
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }

  testWidgets(
    'a new merchant rolls back on failure and saves its industry on retry',
    (tester) async {
      await db.customStatement(
        "CREATE TRIGGER reject_asset BEFORE INSERT ON asset_base "
        "BEGIN SELECT RAISE(ABORT, 'synthetic asset failure'); END",
      );
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Scaffold()),
          GoRoute(path: '/new', builder: (_, _) => const AddAssetPage()),
        ],
      );
      addTearDown(router.dispose);
      await open(tester, router: router);
      router.push<void>('/new');
      await tester.pumpAndSettle();
      await select(tester, 'custom');
      const merchantName = 'New merchant with an industry';
      await custom(tester, merchantName);
      final industry = find.widgetWithText(
        DropdownButtonFormField<int>,
        '商户类型（必选）',
      );
      final options = tester.widget<DropdownButton<int>>(
        find.descendant(
          of: industry,
          matching: find.byType(DropdownButton<int>),
        ),
      );
      expect(
        options.items!.map((entry) => entry.value),
        contains(bankCategory),
      );
      options.onChanged!(bankCategory);
      await tester.pumpAndSettle();
      final name = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '权益名称（默认=商户+权益类型）',
      );
      await tester.enterText(name, 'New asset');
      final before = await service.getAllMerchants();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('synthetic asset failure'), findsOneWidget);
      expect(await service.getAllMerchants(), before);
      expect(await db.getAllAssets(userId: 'probe-user'), isEmpty);

      await db.customStatement('DROP TRIGGER reject_asset');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final result = (await service.getAllAssetsWithPlatform()).single;
      expect(result.asset.name, 'New asset');
      expect(result.merchant?.name, merchantName);
      expect(result.merchant?.platformCategoryId, bankCategory);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'industry resolved before first recommendation and merchant switch',
    (tester) async {
      await open(tester);
      await select(tester, a.toString());
      expect(varieties(tester), contains('信用卡'));
      await select(tester, b.toString());
      // B 的类型是「在线影视」：有通用形态但无信用卡。
      expect(varieties(tester), isNotEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('delayed old A response cannot overwrite newer B', (
    tester,
  ) async {
    await open(tester);
    db.delay = true;
    await select(tester, a.toString());
    expect(varieties(tester), isEmpty);
    await select(tester, b.toString());
    expect(db.requests, hasLength(2));
    db.requests[1].complete(categories);
    await tester.pumpAndSettle();
    expect(varieties(tester), contains('会员卡'));
    db.requests[0].complete(categories);
    await tester.pumpAndSettle();
    expect(varieties(tester), contains('会员卡'));
    expect(varieties(tester), isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('generation rejects stale same-ID A response after A-B-A', (
    tester,
  ) async {
    await open(tester);
    db.delay = true;
    await select(tester, a.toString());
    await select(tester, b.toString());
    await select(tester, a.toString());
    expect(db.requests, hasLength(3));
    db.requests[2].complete(categories);
    await tester.pumpAndSettle();
    expect(varieties(tester), contains('信用卡'));
    final staleCategories = categories
        .map((c) => c.id == bankCategory ? c.copyWith(name: '在线影视') : c)
        .toList();
    db.requests[0].complete(staleCategories);
    db.requests[1].complete(categories);
    await tester.pumpAndSettle();
    expect(varieties(tester), contains('信用卡'));
    expect(varieties(tester), isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('custom A-B-A generation fences delayed industry responses', (
    tester,
  ) async {
    await open(tester);
    await select(tester, 'custom');
    db.delay = true;
    await custom(tester, '独立验收甲');
    await custom(tester, '独立验收乙');
    await custom(tester, '独立验收甲');
    expect(db.requests, hasLength(3));
    db.requests[2].complete(categories);
    await tester.pumpAndSettle();
    expect(varieties(tester), contains('信用卡'));
    final stale = categories
        .map((c) => c.id == bankCategory ? c.copyWith(name: '在线影视') : c)
        .toList();
    db.requests[0].complete(stale);
    db.requests[1].complete(categories);
    await tester.pumpAndSettle();
    expect(varieties(tester), contains('信用卡'));
    expect(varieties(tester), isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'custom industry lookup preserves scene selected through variety',
    (tester) async {
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('destination')),
          ),
          GoRoute(path: '/page', builder: (_, _) => const AddAssetPage()),
        ],
      );
      addTearDown(router.dispose);
      await open(tester, router: router);
      router.push<void>('/page');
      await tester.pumpAndSettle();
      await select(tester, 'custom');
      await custom(tester, '独立验收乙');
      dropdown(tester, '权益类型').onChanged!('会员卡');
      await tester.pumpAndSettle();
      await custom(tester, '独立验收甲');
      expect(varieties(tester), contains('信用卡'));
      await tester.runAsync(() async {
        await tester.tap(find.text('保存'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      final saved = (await service.getAllAssetsWithPlatform()).single.asset;
      expect(await EquityCatalogService().learnedSceneOf('独立验收甲'), 'media');
      expect(saved.platformId, a);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'custom matching existing merchant reuses industry recommendations',
    (tester) async {
      await open(tester);
      await select(tester, a.toString());
      expect(varieties(tester), contains('信用卡'));
      expect(EquityCatalogService.seedsFor('独立验收甲'), isEmpty);
      await select(tester, 'custom');
      await custom(tester, '独立验收甲');
      expect(varieties(tester), contains('信用卡'));
      expect(tester.takeException(), isNull);
    },
  );
}
