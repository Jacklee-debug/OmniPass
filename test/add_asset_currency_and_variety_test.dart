// 添加权益：商户决定默认定价币种，权益类型按商户收窄。
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:drift/drift.dart' show Value;
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/core/widgets/app_dropdown.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('默认币种：已知外币商户命中，未知商户回落 null', () {
    expect(defaultCurrencyForMerchant('ChatGPT'), 'USD');
    expect(defaultCurrencyForMerchant('chatgpt'), 'USD');
    expect(defaultCurrencyForMerchant('Netflix'), 'USD');
    expect(defaultCurrencyForMerchant('香港流量卡'), 'HKD');
    expect(defaultCurrencyForMerchant('楼下小卖部'), isNull);
    expect(defaultCurrencyForMerchant(null), isNull);
  });

  test('场景专属类型：工具场景包含软件订阅，出行场景含出行类', () {
    expect(varietiesForScene('tools'), contains('软件订阅'));
    expect(varietiesForScene('tools'), contains('API 额度'));
    expect(varietiesForScene('travel'), isNot(contains('软件订阅')));
    expect(varietiesForScene(null), isEmpty);
  });

  testWidgets('选 ChatGPT 后：整体价币种变 USD，换币种标签跟着变', (tester) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: AddAssetPage()),
      ),
    );
    await tester.pumpAndSettle();

    // 选商户 ChatGPT
    await tester.tap(find.widgetWithText(DropdownButtonFormField<String>, '选择商户'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI · ChatGPT').last);
    await tester.pumpAndSettle();

    // 选权益类型「软件订阅」→ 订阅信息区展开
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is AppDropdownFormField<String> &&
            w.decoration?.labelText == '权益类型',
      ),
    );
    await tester.pumpAndSettle();
    final software = find.text('软件订阅').last;
    expect(software, findsOneWidget, reason: 'ChatGPT 属于 AI 服务，应能选软件订阅');
    await tester.tap(software);
    await tester.pumpAndSettle();

    expect(
      find.text('每期约定价（USD）'),
      findsOneWidget,
      reason: 'ChatGPT 按美元计价，默认币种不能还是 CNY',
    );
    expect(find.text('续费参考价（USD，可选）'), findsOneWidget);
    expect(find.text('原价（USD，可选）'), findsOneWidget);

    // 改币种 → 三处标签一起变
    final currencyField = find.widgetWithText(
      DropdownButtonFormField<String>,
      '定价币种',
    );
    await tester.ensureVisible(currencyField);
    await tester.pumpAndSettle();
    await tester.tap(currencyField);
    await tester.pumpAndSettle();
    await tester.tap(find.text('HKD').last);
    await tester.pumpAndSettle();
    expect(find.text('每期约定价（HKD）'), findsOneWidget);
    expect(find.text('续费参考价（HKD，可选）'), findsOneWidget);
  });

  testWidgets('自建商户名为 ChatGPT、类型落「其他」：按知识库给两项', (tester) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final other = (await db.getAllPlatformCategories('A'))
        .firstWhere((c) => c.name == '其他');
    // 模拟老库里的自建 ChatGPT：名称对，但商户类型落在「其他」
    await (db.delete(db.merchants)
          ..where((m) => m.name.equals('ChatGPT')))
        .go();
    await db.insertMerchant(
      MerchantsCompanion.insert(
        name: 'ChatGPT',
        category: 'custom',
        platformCategoryId: Value(other.id),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: AddAssetPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DropdownButtonFormField<String>, '选择商户'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI · ChatGPT').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byType(AppDropdownFormField<String>).first);
    await tester.pumpAndSettle();
    final names = <String>[
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (t.data != null) t.data!,
    ];
    final offered = names
        .where((n) => const ['软件订阅', '储值预存卡', '机场贵宾卡', '公交地铁卡'].contains(n))
        .toSet();
    // ignore: avoid_print
    print('OFFERED: $offered');
    expect(offered, contains('软件订阅'));
    expect(offered, isNot(contains('机场贵宾卡')));
    expect(offered, isNot(contains('公交地铁卡')));
    expect(EquityCatalogService.seedsFor('ChatGPT'), contains('软件订阅'));
  });

  testWidgets('商户类型被记成出行类时，ChatGPT 仍只列知识库里的两项', (tester) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final airline = (await db.getAllPlatformCategories('A'))
        .firstWhere((c) => c.name == '航空公司');
    await (db.delete(db.merchants)..where((m) => m.name.equals('ChatGPT'))).go();
    await db.insertMerchant(
      MerchantsCompanion.insert(
        name: 'ChatGPT',
        category: 'custom',
        platformCategoryId: Value(airline.id),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: AddAssetPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DropdownButtonFormField<String>, '选择商户'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenAI · ChatGPT').last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is AppDropdownFormField<String> &&
            w.decoration?.labelText == '权益类型',
      ),
    );
    await tester.pumpAndSettle();

    final all = [
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (t.data != null) t.data!,
    ];
    expect(all, contains('软件订阅'));
    expect(all, isNot(contains('机场贵宾权益')));
    expect(all, isNot(contains('里程账户')));
    expect(all, isNot(contains('公交地铁卡')));
  });

  testWidgets('系统商户阿里云服务器类型被记错时，按清单纠正为工具类', (tester) async {
    tester.view.physicalSize = const Size(900, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final airline = (await db.getAllPlatformCategories('A'))
        .firstWhere((c) => c.name == '航空公司');
    // 系统预置商户（user_id 为空）+ 错误类型
    await (db.update(db.merchants)
          ..where((m) => m.name.equals('阿里云服务器')))
        .write(MerchantsCompanion(platformCategoryId: Value(airline.id)));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: AddAssetPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DropdownButtonFormField<String>, '选择商户'));
    await tester.pumpAndSettle();
    final aliyun = find.text('阿里云服务器');
    if (aliyun.evaluate().isEmpty) {
      await tester.dragUntilVisible(
        aliyun,
        find.byType(Scrollable).last,
        const Offset(0, -120),
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(aliyun.last);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is AppDropdownFormField<String> &&
            w.decoration?.labelText == '权益类型',
      ),
    );
    await tester.pumpAndSettle();

    final all = [
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (t.data != null) t.data!,
    ];
    expect(all, contains('云资源'));
    expect(all, isNot(contains('机场贵宾权益')));
    expect(all, isNot(contains('公交地铁卡')));
  });
}
