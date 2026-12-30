import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:omnipass/core/constants/catalog_constants.dart';
import 'package:omnipass/core/constants/item_types.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/core/widgets/app_dropdown.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
import 'package:omnipass/services/asset_service.dart';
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
  late AppDatabase db;
  late AssetService s;
  late EquityCatalogService c;
  setUp(() {
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    s = AssetService(db, currentUserId: () async => 'A');
    c = EquityCatalogService();
  });
  tearDown(() async => db.close());
  Future<int> mid(String n) async =>
      (await s.getAllMerchants()).singleWhere((m) => m.name == n).id;

  test('F8 商户场景即时可读、旧编码和分隔符共存', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_scene_hints': '老店=media',
    });
    expect(await c.learnedSceneOf('老店'), 'media');
    await c.learnMerchantScene('含;分隔=符', 'tools');
    expect(await EquityCatalogService().learnedSceneOf('含;分隔=符'), 'tools');
    expect(await c.learnedSceneOf('老店'), 'media');
  });
  test('F9 自建商户行业优先于模糊品牌词', () async {
    for (final n in ['京东支付', '美团支付']) {
      expect(
        (await c.varietiesForMerchant(
          n,
          '支付工具',
          recommendationsOnly: true,
        )).first,
        '支付账户',
      );
    }
    expect(
      await c.varietiesForMerchant(
        'Apple Store 五角场',
        '零售百货',
        recommendationsOnly: true,
      ),
      isNot(contains('软件订阅')),
    );
    expect(
      await c.varietiesForMerchant('微信读书', '在线阅读', recommendationsOnly: true),
      isNot(contains('支付账户')),
    );
  });
  test('F7 非默认空间无需先启动迁移也能读到旧类型，清理只触及自己的键', () async {
    final ctx = DatabaseContext(DatabaseSpaceId.generate());
    const old = '旧店=电商积分,话费余额,用户自定义';
    final key = ctx.prefsKey('merchant_varieties');
    const retired = 'equity_variety_templates';
    SharedPreferences.setMockInitialValues({
      key: old,
      retired: '其他库原文',
      ctx.prefsKey(retired): '旧映射',
    });
    final scoped = EquityCatalogService(context: ctx);
    final prefs = await SharedPreferences.getInstance();
    final expected = ['积分账户', '通信套餐', '用户自定义'];
    expect((await scoped.merchantVarieties())['旧店'], expected);
    expect(prefs.getString(key), old);
    expect(await c.merchantVarieties(), isEmpty);
    await scoped.migrateLegacyVarietiesInPrefs();
    expect((await scoped.merchantVarieties())['旧店'], expected);
    expect(prefs.getString(retired), '其他库原文');
    expect(prefs.containsKey(ctx.prefsKey(retired)), isFalse);
  });
  test('F7 旧类型和同名条目关联迁移可重入', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_varieties': '旧店=电商积分,餐饮积分,话费余额',
      'merchant_item_templates': '旧店=话费余额>balance|余额|10',
    });
    for (var i = 0; i < 2; i++) {
      await c.migrateLegacyVarietiesInPrefs();
      final old = await c.merchantCatalogFor(
        210,
        '旧店',
        knownMerchants: {210: '旧店'},
      );
      expect(old.templates['通信套餐']?.single.baseline, '10');
      expect(old.templates.keys, contains('积分账户'));
      expect(
        EquityCatalogService.legacyVarietyMigration.values.where(
          (v) => catalogVarietyByName(v) == null,
        ),
        isEmpty,
      );
    }
  });
  test('F4 独立期限不缩短主合同', () async {
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: 'Plus',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
      currentPeriodEnd: DateTime(2034),
    );
    final plan = await s.addItem(
      assetId: id,
      itemType: 'service',
      unit: '期',
      name: '主服务',
      renewCycle: 'monthly',
      expiresAt: DateTime(2034),
    );
    await s.updateItem(
      plan,
      AssetItemsCompanion(expiresAt: Value(DateTime(2031))),
    );
    await s.renewAssetExpiry(
      id,
      DateTime(2032),
      itemId: plan,
      expectedExpiresAt: DateTime(2031),
    );
    final after = (await s.getAssetDetail(id))!;

    expect(after.asset.effectiveUntil, DateTime(2034));
    expect(
      (after.extension as AssetSubscriptionData).currentPeriodEnd,
      DateTime(2034),
    );
    expect(after.items.single.expiresAt, DateTime(2032));
  });
  test('F4 条目到期恰好与合同同日，独立续期不修改合同和继承项', () async {
    final end = DateTime(2034);
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: '同日',
      currentPeriodEnd: end,
    );
    final target = await s.addItem(
      assetId: id,
      itemType: 'service',
      name: '独立',
      expiresAt: end,
    );
    final linked = await s.addItem(
      assetId: id,
      itemType: 'usage_quota',
      name: '跟随',
      unit: 'Token',
      current: 25,
      expiresAt: end,
      termInherited: true,
    );
    await s.renewAssetExpiry(
      id,
      DateTime(2035),
      itemId: target,
      expectedExpiresAt: end,
      expectedContractEnd: Value(end),
      independentTerm: true,
      recordCashEvent: true,
    );
    final d = (await s.getAssetDetail(id))!;
    expect((d.extension as AssetSubscriptionData).currentPeriodEnd, end);
    expect((await s.getItem(linked))!.expiresAt, end);
    expect(d.transactions.single.txUnit, '次');
  });
  test('F4 过时的合同快照和未延长合同的日期拒绝提交，实付也回滚', () async {
    final end = DateTime(2034);
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: '主合同',
      currentPeriodEnd: end,
    );
    final target = await s.addItem(
      assetId: id,
      itemType: 'service',
      name: '跟随',
      expiresAt: DateTime(2031),
      termInherited: true,
    );
    for (final dates in [(2033, 2035), (2034, 2032), (2034, 2034)]) {
      await expectLater(
        s.renewAssetExpiry(
          id,
          DateTime(dates.$2),
          itemId: target,
          expectedExpiresAt: DateTime(2031),
          expectedContractEnd: Value(DateTime(dates.$1)),
          cashDirection: 'out',
          paidCurrency: 'CNY',
          paidAmountCents: 900,
        ),
        throwsStateError,
      );
      expect((await s.getItem(target))!.expiresAt, DateTime(2031));
      expect(await s.getTransactions(id), isEmpty);
    }
    await s.renewAssetExpiry(
      id,
      DateTime(2035),
      itemId: target,
      expectedExpiresAt: DateTime(2031),
      expectedContractEnd: Value(end),
    );
    expect(
      ((await s.getAssetDetail(id))!.extension as AssetSubscriptionData)
          .currentPeriodEnd,
      DateTime(2035),
    );
  });
  test('F7 同一目标有多个旧模板，旧值与明确清空的模板都保留', () async {
    SharedPreferences.setMockInitialValues({
      'merchant_item_templates': '旧店=通信套餐>;话费余额>balance|话费|25;流量包>times|流量|5',
    });
    await c.migrateLegacyVarietiesInPrefs();
    final tpl = (await c.merchantItemTemplates())['旧店']!;
    expect(tpl['话费余额']!.single.baseline, '25');
    expect(tpl['流量包']!.single.baseline, '5');
    expect(tpl['通信套餐'], isEmpty);
  });
  test('F8 不把原商户模板套给恢复库中同 ID 不同名的记录', () async {
    final original = await mid('腾讯视频');
    await c.runMerchantCatalogWrite(
      db,
      (w) => w.save(
        original,
        '腾讯视频',
        {
          '会员卡': [const EquityItemTemplate(type: 'service', name: '专用')],
        },
        knownMerchants: {original: '腾讯视频'},
      ),
    );
    final read = await c.merchantCatalogFor(
      original,
      '另一商户',
      knownMerchants: {original: '另一商户'},
    );
    expect(read.templates, isEmpty);
    expect(read.needsLegacyConfirmation, isTrue);
  });
  test('F6 明确一次性服务不被推断成按年续费', () {
    const one = EquityItemTemplate(
      type: 'service',
      name: '会员期',
      renewCycle: 'none',
    );
    expect(EquityItemTemplate.fromJson(one.toJson()).cycleFor('会员卡'), 'none');
    expect(
      const EquityItemTemplate(type: 'service', name: '一次体验').cycleFor('会员卡'),
      'none',
    );
  });
  Future<void> form(WidgetTester tester, [int? id]) async {
    tester.view.physicalSize = const Size(1450, 2100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('返回成功')),
        ),
        GoRoute(
          path: '/asset',
          builder: (_, __) => AddAssetPage(assetId: id),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(s),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
          catalogServiceProvider.overrideWithValue(c),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    router.push('/asset');
    await tester.pumpAndSettle();
  }

  Future<void> merchant(WidgetTester t, String selection) async {
    final field = find.byWidgetPredicate(
      (w) =>
          w is DropdownButtonFormField<String> &&
          w.decoration.labelText == '选择商户',
    );
    t
        .widget<DropdownButton<String>>(
          find.descendant(
            of: field,
            matching: find.byType(DropdownButton<String>),
          ),
        )
        .onChanged!(selection);
    await t.pumpAndSettle();
  }

  AppDropdownFormField<String> chooser(WidgetTester t) =>
      t.widget<AppDropdownFormField<String>>(
        find.byType(AppDropdownFormField<String>).first,
      );
  Future<void> choose(WidgetTester t, String v) async {
    expect(chooser(t).items.map((x) => x.value), contains(v));
    chooser(t).onChanged!(v);
    await t.pumpAndSettle();
  }

  Future<void> save(WidgetTester t) async {
    await t.tap(find.text('保存'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    for (final label in ['确认保存', '确认转换']) {
      if (find.text(label).evaluate().isNotEmpty) {
        await t.tap(find.text(label).last);
        await t.pumpAndSettle();
      }
    }
    await t.pumpAndSettle();
  }

  List<String> labels(WidgetTester t) => t
      .widgetList<TextField>(find.byType(TextField))
      .map((f) => f.decoration?.labelText ?? '')
      .toList();
  for (final configured in [false, true]) {
    testWidgets('F6 会员模板周期一致 $configured', (t) async {
      final id = await mid('腾讯视频');
      if (configured) {
        await c.runMerchantCatalogWrite(
          db,
          (w) => w.save(
            id,
            '腾讯视频',
            {
              '会员卡': [const EquityItemTemplate(type: 'service', name: '会员期')],
            },
            knownMerchants: {id: '腾讯视频'},
          ),
        );
      }
      await form(t);
      await merchant(t, id.toString());
      await choose(t, '会员卡');
      final was = labels(t);
      await save(t);
      final rows = await s.getAllAssetsWithPlatform();
      final saved = rows.isEmpty
          ? null
          : await s.getAssetDetail(rows.single.asset.id);

      expect(was.any((v) => v.contains('约定价')), isTrue);
      expect(saved!.asset.assetType, 'subscription');
      expect(saved.items.single.renewCycle, 'yearly');
      expect(saved.transactions, isEmpty);
    });
  }
  testWidgets('F2 换商户后编辑币种和回读一致', (t) async {
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: '人工合约',
      categoryId: 'tools',
      subCategory: '软件订阅',
      agreedCurrency: 'USD',
      agreedPriceCents: 19900,
      currentPeriodEnd: DateTime(2035),
    );
    await s.addItem(
      assetId: id,
      itemType: 'service',
      name: '主服务',
      unit: '期',
      expiresAt: DateTime(2035),
      renewCycle: 'monthly',
    );
    await form(t, id);
    final before = labels(t).firstWhere((e) => e.contains('每期约定价'));
    final mid2 = await mid('腾讯视频');
    await merchant(t, mid2.toString());
    final field = find.byWidgetPredicate(
      (w) =>
          w is TextField && (w.decoration?.labelText ?? '').contains('每期约定价'),
    );
    final shown = t.widget<TextField>(field).decoration!.labelText;
    await t.enterText(field, '88');
    await save(t);
    await t.pumpAndSettle();
    final d = (await s.getAssetDetail(id))!;
    final sub = d.extension as AssetSubscriptionData;

    expect(before, contains('USD'));
    expect(shown, contains('USD'));
    expect(sub.agreedCurrency, 'USD');
    expect(sub.agreedPriceCents, 8800);
    expect(d.merchant!.name, '腾讯视频');
  });
  testWidgets('旧权益只改资料不改余额', (t) async {
    final id = await s.createStoredValueAsset(
      platformId: await mid('Apple Store'),
      name: '原预存',
      categoryId: 'shopping',
      subCategory: '储值预存卡',
      initialBalance: 125,
      effectiveUntil: DateTime(2035),
    );
    final before = (await s.getAssetDetail(id))!;
    await form(t, id);
    await t.enterText(
      find.widgetWithText(TextFormField, '绑定手机（可选）'),
      '13900000000',
    );
    await save(t);
    final d = (await s.getAssetDetail(id))!;

    expect(d.asset.remainingValue, before.asset.remainingValue);
    expect(d.items, isEmpty);
    expect(d.transactions, isEmpty);
    expect(d.asset.bindingPhone, '13900000000');
  });
  testWidgets('F1 JSON 导入预置商户后仍能编辑', (t) async {
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: '历史',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
    );
    await s.addItem(
      assetId: id,
      itemType: 'usage_quota',
      name: '购入',
      unit: 'Token',
      current: 555,
    );
    final raw = await s.exportToJson();
    await db.close();
    db = AppDatabase.test(NativeDatabase.memory());
    s = AssetService(db, currentUserId: () async => 'A');
    await s.importFromJson(raw);
    final restored = (await s.getAllAssetsWithPlatform()).single.asset;
    await form(t, restored.id);
    expect(find.text('个人 #${restored.platformId} · ChatGPT'), findsOneWidget);
    expect(find.text('保存'), findsOneWidget);
    await t.enterText(
      find.widgetWithText(TextFormField, '绑定手机（可选）'),
      '13900000000',
    );
    await save(t);
    final d = (await s.getAssetDetail(restored.id))!;
    expect(d.asset.platformId, restored.platformId);
    expect(d.asset.bindingPhone, '13900000000');
    expect(d.items.single.current, 555);
    expect(d.transactions, isEmpty);
  });
  testWidgets('F3 订阅加待还保留原主合同', (t) async {
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: 'Plus',
      categoryId: 'tools',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
      currentPeriodEnd: DateTime(2035),
    );
    await s.addItem(
      assetId: id,
      itemType: 'service',
      unit: '期',
      name: '主服务',
      renewCycle: 'monthly',
      expiresAt: DateTime(2035),
    );
    await form(t, id);
    final initial = labels(t).where((l) => l.contains('约定')).toList();
    await t.tap(find.text('添加条目').last);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('kind-debt')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('item-current')), '75');
    await t.tap(find.text('添加条目').last);
    await t.pumpAndSettle();
    final shown = labels(t).where((l) => l.contains('约定')).toList();
    await save(t);
    final d = (await s.getAssetDetail(id))!;

    expect(initial, isNotEmpty);
    expect(shown, initial);
    expect(d.asset.assetType, 'subscription');
    expect(d.items.map((i) => i.itemType), containsAll(['service', 'debt']));
    expect((d.extension as AssetSubscriptionData).agreedPriceCents, 19900);
  });
  test('F5 旧库重开两次后保留私有归属，修复旧预置，已有权益仍能按原 ID 回读', () async {
    final directory = await Directory.systemTemp.createTemp(
      'omnipass-compat91-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/compat.db');
    final old = AppDatabase.test(NativeDatabase(file));
    final owner = AssetService(old, currentUserId: () async => 'A');
    final retail = (await owner.getAllPlatformCategories()).singleWhere(
      (c) => c.name == '零售百货',
    );
    final merchants = await owner.getAllMerchants();
    final tv = merchants.singleWhere((m) => m.name == '腾讯视频');
    final apple = merchants.singleWhere((m) => m.name == 'Apple Store');
    await old.customStatement(
      "UPDATE merchants SET platform_category_id=?, category='shopping' WHERE id=?",
      [retail.id, apple.id],
    );
    await old.customStatement("UPDATE merchants SET user_id='A' WHERE id=?", [
      tv.id,
    ]);
    final id = await owner.createStoredValueAsset(
      platformId: tv.id,
      name: '现有权益',
      subCategory: '储值预存卡',
    );
    final item = await owner.addItem(
      assetId: id,
      itemType: 'balance',
      name: '旧余额',
      unit: '元',
      current: 125,
    );
    await old.close();
    for (final first in ['B', 'A']) {
      final reopened = AppDatabase.test(NativeDatabase(file));
      try {
        for (final uid in [first, first == 'A' ? 'B' : 'A']) {
          final service = AssetService(
            reopened,
            currentUserId: () async => uid,
          );
          final rows = await service.getAllMerchants();
          final videos = rows.where((m) => m.name == '腾讯视频');
          expect(videos, hasLength(uid == 'A' ? 2 : 1));
          expect(videos.where((m) => m.userId == null).single.id, isNot(tv.id));
          final store = rows.singleWhere((m) => m.id == apple.id);
          expect(
            (await service.getAllPlatformCategories())
                .singleWhere((c) => c.id == store.platformCategoryId)
                .name,
            '电商平台',
          );
          final detail = await service.getAssetDetail(id);
          if (uid == 'B') {
            expect(detail, isNull);
          } else {
            expect(detail!.merchant!.id, tv.id);
            expect(detail.items.single.id, item);
            expect(detail.items.single.current, 125);
            expect(detail.transactions, isEmpty);
          }
        }
      } finally {
        await reopened.close();
      }
    }
  });
  test('F5 公共预置不挂靠私有行业', () async {
    final categories = await s.getAllPlatformCategories();
    final cat = categories.singleWhere((x) => x.name == '云服务商');
    await db.customStatement("DELETE FROM merchants WHERE name='腾讯云服务器'");
    await db.customStatement(
      "UPDATE platform_category SET user_id='A' WHERE id=?",
      [cat.id],
    );
    await db.syncMerchantTypeCatalog();
    await db.syncCatalogMerchants();
    final b = AssetService(db, currentUserId: () async => 'B');
    final row = (await b.getAllMerchants()).singleWhere(
      (m) => m.name == '腾讯云服务器',
    );
    final readable = (await b.getAllPlatformCategories()).any(
      (c) => c.id == row.platformCategoryId,
    );
    final id = await b.createSubscriptionAsset(
      platformId: row.id,
      name: '云资源B',
      subCategory: '云资源',
    );
    String result = 'ok';
    try {
      final json = await b.exportToJson();
      final mirror = AppDatabase.test(NativeDatabase.memory());
      addTearDown(mirror.close);
      await AssetService(
        mirror,
        currentUserId: () async => 'C',
      ).importFromJson(json);
    } catch (e) {
      result = e.toString().split('\n').first;
    }

    expect(row.userId, isNull);
    expect(row.platformCategoryId, isNot(cat.id));
    expect(readable, isTrue);
    expect(id, greaterThan(0));
    expect(result, 'ok');
  });
  test('十种现行与三种历史条目往返保留单位和流水', () async {
    final mid0 = await mid('ChatGPT');
    final id = await s.createSubscriptionAsset(
      platformId: mid0,
      name: '订阅',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
      agreedCurrency: 'USD',
      currentPeriodEnd: DateTime(2036),
    );
    final rows = [
      ...kItemTypes.map((i) => i.id),
      'membership',
      'credits',
      'miles',
    ];
    for (final key in rows) {
      await s.addItem(
        assetId: id,
        itemType: key,
        unit: itemTypeUnit(key),
        name: '同名条目',
        baseline: 200,
        current: 75,
        startAt: DateTime(2020),
        expiresAt: DateTime(2030),
        termInherited: false,
        renewCycle: key == 'membership' ? 'weekly' : null,
        billingDay: key == 'credit' ? 10 : null,
        dueDay: key == 'debt' ? 15 : null,
        sortOrder: rows.indexOf(key),
      );
    }
    final before = await s.getItems(id);
    final q = before.singleWhere((i) => i.itemType == 'usage_quota');
    await s.recordChange(
      itemId: q.id,
      expectedItem: q,
      txType: 'recharge',
      amount: 2,
      cashDirection: 'out',
      paidAmountCents: 2500,
      paidCurrency: 'CNY',
      operationId: 'test-quota',
    );
    final mirror = AppDatabase.test(NativeDatabase.memory());
    addTearDown(mirror.close);
    final b = AssetService(mirror, currentUserId: () async => 'B');
    await b.importFromJson(await s.exportToJson());
    final d = (await b.getAssetDetail(
      (await b.getAllAssetsWithPlatform()).single.asset.id,
    ))!;
    Map<String, dynamic> stable(AssetItem i) => i.toJson()
      ..remove('id')
      ..remove('assetId')
      ..remove('userId');
    final lhs = (await s.getItems(id)).map(stable).toList();
    expect(d.items.map(stable).toList(), lhs);
    expect(d.items.map((i) => i.userId).toSet(), {'B'});
    expect(
      d.transactions.single.itemId,
      d.items.singleWhere((e) => e.itemType == 'usage_quota').id,
    );

    expect(d.items.singleWhere((e) => e.itemType == 'usage_quota').current, 77);
    expect(d.transactions.single.paidAmountCents, 2500);
    expect((d.extension as AssetSubscriptionData).agreedPriceCents, 19900);
  });
  test('F3 旧订阅分类错位时可直接按原合同续期，不必先打开编辑页', () async {
    final end = DateTime(2034);
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: '原订阅',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
      agreedCurrency: 'USD',
      currentPeriodEnd: end,
    );
    final target = await s.addItem(
      assetId: id,
      itemType: 'service',
      name: '主服务',
      unit: '期',
      termInherited: true,
      renewCycle: 'monthly',
      expiresAt: end,
    );
    await s.addItem(
      assetId: id,
      itemType: 'credit',
      name: '额度',
      unit: '元',
      current: 28,
    );
    await db.customStatement(
      "UPDATE asset_base SET asset_type='credit' WHERE id=?",
      [id],
    );
    await s.renewAssetExpiry(
      id,
      DateTime(2035),
      itemId: target,
      expectedExpiresAt: end,
      expectedContractEnd: Value(end),
      cashDirection: 'out',
      paidAmountCents: 17900,
      paidCurrency: 'CNY',
    );
    final detail = (await s.getAssetDetail(id))!;
    final sub = detail.extension as AssetSubscriptionData;
    expect(sub.currentPeriodEnd, DateTime(2035));
    expect(sub.agreedPriceCents, 19900);
    expect(detail.items.singleWhere((i) => i.itemType == 'credit').current, 28);
    expect(detail.transactions.single.paidAmountCents, 17900);
    expect(detail.transactions.single.txUnit, '期');
  });
  testWidgets('320 像素长商户名和 390 像素组合商户名不挤占权益类型', (t) async {
    const name = '非常长的商户名称及地区和分店信息 · 账号服务中心 · 一号门店';
    final id = await s.insertMerchant(
      MerchantsCompanion.insert(name: name, category: 'custom'),
    );
    await form(t);
    for (final entry in [
      (320.0, id, name),
      (390.0, await mid('ChatGPT'), 'OpenAI · ChatGPT'),
    ]) {
      t.view.physicalSize = Size(entry.$1, 800);
      await t.pumpAndSettle();
      await merchant(t, entry.$2.toString());
      final merchantField = find.widgetWithText(
        DropdownButtonFormField<String>,
        '选择商户',
      );
      expect(
        find.descendant(of: merchantField, matching: find.text(entry.$3)),
        findsOneWidget,
      );
      expect(
        t.getBottomLeft(merchantField).dy,
        lessThan(
          t.getTopLeft(find.byType(AppDropdownFormField<String>).first).dy,
        ),
      );
      expect(t.takeException(), isNull);
    }
  });
  testWidgets('F1 商户选择与管理同名身份一致，确认删除前显示归属', (t) async {
    await s.getAllMerchants();
    await db.delete(db.merchants).go();
    await db.insertMerchant(
      MerchantsCompanion.insert(name: '腾讯视频', category: 'media'),
    );
    final id = await db.insertMerchant(
      MerchantsCompanion.insert(
        name: '腾讯视频',
        category: 'custom',
        userId: const Value('A'),
      ),
    );
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 800);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(s),
        ],
        child: const MaterialApp(home: MerchantManagePage()),
      ),
    );
    await t.pumpAndSettle();
    const system = '系统 · 腾讯视频';
    final personal = '个人 #$id · 腾讯视频';
    expect(find.text(system), findsOneWidget);
    final tile = find.widgetWithText(ListTile, personal);
    await t.tap(find.descendant(of: tile, matching: find.byTooltip('删除商户')));
    await t.pumpAndSettle();
    expect(find.text('删除商户「$personal」'), findsOneWidget);
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();
    expect(await s.getAllMerchants(), hasLength(2));
    expect(t.takeException(), isNull);
  });
  testWidgets('F9 没有产品专属模板时，管理页仍展示所选行业，不按品牌子串联想', (t) async {
    final cat = (await s.getAllPlatformCategories()).firstWhere(
      (c) => c.name == '零售百货',
    );
    await db.delete(db.merchants).go();
    await s.insertMerchant(
      MerchantsCompanion.insert(
        name: 'OpenAI 纪念品店',
        category: 'custom',
        platformCategoryId: Value(cat.id),
      ),
    );
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1100, 1000);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(s),
        ],
        child: const MaterialApp(home: MerchantManagePage()),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('保修权益'), findsWidgets);
    expect(find.text('软件订阅'), findsNothing);
    expect(find.textContaining('关联入口'), findsNothing);
    expect(t.takeException(), isNull);
  });
  test('85 家系统商户全量往返并连续重导，恢复后可按原记录读取推荐', () async {
    for (final row in catalogMerchantSeeds) {
      final id = await s.createStoredValueAsset(
        platformId: await mid(row.$1),
        name: row.$1,
        subCategory: '储值预存卡',
      );
      await s.addItem(
        assetId: id,
        itemType: 'balance',
        name: '余额',
        unit: '元',
        current: id.toDouble(),
      );
    }
    final originals = {
      for (final r in await s.getAllAssetsWithPlatform())
        r.asset.name: r.asset.id.toDouble(),
    };
    var raw = await s.exportToJson();
    for (final uid in ['B', 'C']) {
      final dest = AppDatabase.test(NativeDatabase.memory());
      final actual = AssetService(dest, currentUserId: () async => uid);
      try {
        for (var pass = 0; pass < 2; pass++) {
          expect(await actual.importFromJson(raw), 85);
          expect((await actual.getAllAssetsWithPlatform()).length, 85);
        }
        final visible = await actual.getAllMerchants();
        final known = {for (final m in visible) m.id: m.name};
        final cats = {
          for (final t in await actual.getAllPlatformCategories()) t.id: t.name,
        };
        final rows = await actual.getAllAssetsWithPlatform();
        expect(rows.map((e) => e.asset.platformId).toSet(), hasLength(85));
        for (final x in rows) {
          final m = x.merchant!;
          expect(m.name, x.asset.name);
          expect(m.userId, uid);
          expect(cats[m.platformCategoryId], isNotNull);
          expect(
            (await actual.getItems(x.asset.id)).single.current,
            originals[x.asset.name],
          );
          final opts = await c.varietiesForMerchant(
            m.name,
            cats[m.platformCategoryId],
            merchantId: m.id,
            knownMerchants: known,
            recommendationsOnly: true,
          );
          expect(opts, isNotEmpty);
          expect(await dest.getMerchantById(m.id, 'unrelated-account'), isNull);
        }
        raw = await actual.exportToJson();
      } finally {
        await dest.close();
      }
    }
  });
  testWidgets('原订阅附加欠款导致的旧分类错位，保存资料恢复已有约定，不重建支付', (t) async {
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: '旧混合合同',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
      agreedCurrency: 'USD',
      currentPeriodEnd: DateTime(2034),
    );
    await s.addItem(
      assetId: id,
      itemType: 'service',
      name: '主服务',
      unit: '期',
      renewCycle: 'monthly',
      expiresAt: DateTime(2034),
    );
    await s.addItem(
      assetId: id,
      itemType: 'debt',
      name: '待还',
      unit: '元',
      current: 75,
    );
    await db.customStatement(
      "UPDATE asset_base SET asset_type='debt' WHERE id=?",
      [id],
    );
    final before = (await s.getAssetDetail(id))!;
    expect(before.asset.assetType, 'debt');
    expect((before.extension as AssetSubscriptionData).agreedPriceCents, 19900);
    await form(t, id);
    await t.enterText(
      find.byKey(const ValueKey('asset-email')),
      'example@example.test',
    );
    await save(t);
    final after = (await s.getAssetDetail(id))!;
    expect(after.asset.assetType, 'subscription');
    expect((after.extension as AssetSubscriptionData).agreedPriceCents, 19900);
    expect(after.items.singleWhere((i) => i.itemType == 'debt').current, 75);
    expect(after.transactions, isEmpty);
  });
  testWidgets('明确重选币种与约定价，复查合同及原有流水', (t) async {
    final id = await s.createSubscriptionAsset(
      platformId: await mid('ChatGPT'),
      name: '跨币种',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
      agreedCurrency: 'USD',
      currentPeriodEnd: DateTime(2034),
    );
    await s.addItem(
      assetId: id,
      itemType: 'service',
      name: '合同',
      unit: '期',
      renewCycle: 'monthly',
    );
    await form(t, id);
    await merchant(t, (await mid('腾讯视频')).toString());
    final field = find.byWidgetPredicate(
      (w) =>
          w is DropdownButtonFormField<String> &&
          w.decoration.labelText == '定价币种',
    );
    t
        .widget<DropdownButton<String>>(
          find.descendant(
            of: field,
            matching: find.byType(DropdownButton<String>),
          ),
        )
        .onChanged!('CNY');
    await t.pumpAndSettle();
    await t.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            (w.decoration?.labelText ?? '').contains('每期约定价（CNY）'),
      ),
      '88.05',
    );
    await save(t);
    final d = (await s.getAssetDetail(id))!;
    final sub = d.extension as AssetSubscriptionData;
    expect(sub.agreedCurrency, 'CNY');
    expect(sub.agreedPriceCents, 8805);
    expect(d.transactions, isEmpty);
  });
  testWidgets('手机 360 宽，展开联系方式后输入，切至桌面仍能保存原记录', (t) async {
    final id = await s.createStoredValueAsset(
      platformId: await mid('Apple Store'),
      name: '预存',
      subCategory: '储值预存卡',
    );
    await s.addItem(
      assetId: id,
      itemType: 'balance',
      unit: '元',
      name: '账户余额',
      current: 20,
    );
    await form(t, id);
    t.view.physicalSize = const Size(360, 800);
    await t.pumpAndSettle();
    final contact = find.text('账号与联系信息');
    await t.ensureVisible(contact);
    await t.pumpAndSettle();
    if (find.byKey(const ValueKey('asset-email')).evaluate().isEmpty) {
      await t.tap(contact);
      await t.pumpAndSettle();
    }
    final email = find.byKey(const ValueKey('asset-email'));
    await t.ensureVisible(email);
    await t.enterText(email, 'example@example.test');
    t.view.physicalSize = const Size(1100, 1000);
    await t.pumpAndSettle();
    await save(t);
    final d = (await s.getAssetDetail(id))!;
    expect(d.asset.bindingEmail, 'example@example.test');
    expect(d.items.single.current, 20);
    expect(t.takeException(), isNull);
  });
}
