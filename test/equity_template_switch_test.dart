import 'support/catalog_write.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';
import 'package:omnipass/features/settings/presentation/equity_catalog_manage.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/core/widgets/app_dropdown.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> openPage(
    WidgetTester tester, {
    bool useIdCatalog = false,
    bool emptyIdTemplate = false,
    bool legacyOnly = false,
  }) async {
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final seed = AssetService(db, currentUserId: () async => 'test-user');
    await seed.getAllMerchants(); // Initialize only the in-memory fixture.
    await db.delete(db.merchants).go();
    final merchantId = await seed.insertMerchant(
      MerchantsCompanion.insert(name: '测试商户', category: 'custom'),
    );
    final service = seed;
    await EquityCatalogService(
      currentUserId: () async => 'test-user',
    ).addCustomItemName('balance', '自定义推荐余额');
    for (final variety in ['会员卡', '储值预存卡', '无模板']) {
      await EquityCatalogService().learnMerchantVariety('测试商户', variety);
    }
    await EquityCatalogService().learnMerchantItemTemplates(
      '测试商户',
      '会员卡',
      const [EquityItemTemplate(type: 'balance', name: 'A余额')],
    );
    await EquityCatalogService().learnMerchantItemTemplates(
      '测试商户',
      '储值预存卡',
      const [EquityItemTemplate(type: 'points', name: 'B积分')],
    );
    if (useIdCatalog) {
      await saveCatalogFixture(
        db,
        merchantId,
        '测试商户',
        {
          '会员卡': emptyIdTemplate
              ? const <EquityItemTemplate>[]
              : const [EquityItemTemplate(type: 'balance', name: 'ID余额')],
        },
        knownMerchants: {merchantId: '测试商户'},
        owner: 'test-user',
      );
    } else if (!legacyOnly) {
      // 已确认归属的模板和旧共享目录同时存在，页面只应使用前者。
      await saveCatalogFixture(
        db,
        merchantId,
        '测试商户',
        {
          '会员卡': const [EquityItemTemplate(type: 'balance', name: 'A余额')],
          '储值预存卡': const [EquityItemTemplate(type: 'points', name: 'B积分')],
          '无模板': const [],
        },
        knownMerchants: {merchantId: '测试商户'},
        owner: 'test-user',
      );
    }
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: AddAssetPage()),
      ),
    );
    await tester.pumpAndSettle();
    // Wait for the FutureBuilder before opening its menu.
    await tester.pump();
    expect(
      (await service.getAllMerchants()).any((m) => m.name == '测试商户'),
      isTrue,
    );
    final selector = tester.widget<DropdownButton<String>>(
      find.descendant(
        of: find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
        matching: find.byType(DropdownButton<String>),
      ),
    );
    expect(
      selector.items!.any(
        (item) => item.child is Text && (item.child as Text).data == '测试商户',
      ),
      isTrue,
    );
    await tester.tap(
      find.descendant(
        of: find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
        matching: find.byType(DropdownButton<String>),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试商户', skipOffstage: false).last);
    await tester.pumpAndSettle();
  }

  Future<void> selectType(WidgetTester tester, String type) async {
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is AppDropdownFormField<String> &&
            w.decoration?.labelText == '权益类型',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(type).last);
    await tester.pumpAndSettle();
  }

  TextField currentField(WidgetTester tester) => tester
      .widgetList<TextField>(find.byType(TextField))
      .firstWhere(
        (w) =>
            const {'当前余额', '当前可兑换积分', '剩余张数'}.contains(w.decoration?.labelText),
      );

  for (final customName in ['测试商户', '  测试商户  ']) {
    testWidgets('自定义输入匹配现有商户仍优先ID模板（$customName）', (tester) async {
      await openPage(tester, useIdCatalog: true);
      await tester.tap(
        find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('✏️ 自定义商户').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == '输入商户名称',
        ),
        customName,
      );
      await tester.pumpAndSettle();
      await selectType(tester, '会员卡');
      expect(find.text('ID余额'), findsOneWidget);
      expect(find.text('A余额'), findsNothing);
      // 商户类型未知时仍要能找到会员卡（清单内可选，不能建）。
      final selector = tester.widget<AppDropdownFormField<String>>(
        find.byWidgetPredicate(
          (w) =>
              w is AppDropdownFormField<String> &&
              w.decoration?.labelText == '权益类型',
        ),
      );
      expect(selector.items.map((item) => item.value), contains('会员卡'));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('自定义匹配商户的显式空ID模板不复活旧名条目', (tester) async {
    await openPage(tester, useIdCatalog: true, emptyIdTemplate: true);
    await tester.tap(
      find.widgetWithText(DropdownButtonFormField<String>, '选择商户'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('✏️ 自定义商户').last);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == '输入商户名称',
      ),
      '测试商户',
    );
    await tester.pumpAndSettle();
    await selectType(tester, '会员卡');
    expect(find.text('A余额'), findsNothing);
    expect(find.text('ID余额'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            const {'当前余额', '当前可兑换积分', '剩余张数'}.contains(w.decoration?.labelText),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有账户归属的旧模板不进入登记表单', (tester) async {
    await openPage(tester, legacyOnly: true);
    await selectType(tester, '会员卡');
    expect(find.text('A余额'), findsNothing);
    expect(find.text('B积分'), findsNothing);
    expect(
      (await EquityCatalogService().merchantItemTemplates())['测试商户']!['会员卡']!
          .single
          .name,
      'A余额',
    );
  });

  testWidgets('添加权益优先稳定ID模板而不是旧名模板', (tester) async {
    await openPage(tester, useIdCatalog: true);
    await selectType(tester, '会员卡');
    expect(find.text('ID余额'), findsOneWidget);
    expect(find.text('A余额'), findsNothing);
  });

  testWidgets('添加权益动态推荐包含名称管理自定义项并保留当前值', (tester) async {
    await openPage(tester);
    await selectType(tester, '会员卡');
    final dropdown = find.byWidgetPredicate(
      (w) =>
          w is DropdownButton<String> &&
          w.items!.any((e) => e.value == '__new__'),
    );
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    expect(find.text('自定义推荐余额').last, findsOneWidget);
    expect(find.text('A余额').last, findsOneWidget);
  });

  testWidgets('空白表单带出模板，不弹确认', (tester) async {
    await openPage(tester);
    await selectType(tester, '会员卡');
    expect(find.text('A余额'), findsOneWidget);
    expect(find.text('替换条目'), findsNothing);
  });

  testWidgets('已有填写选择保留，不丢失金额和条目', (tester) async {
    await openPage(tester);
    await selectType(tester, '会员卡');
    final controller = currentField(tester).controller!;
    controller.text = '123';
    await tester.pump();
    await selectType(tester, '储值预存卡');
    expect(find.text('保留现有条目'), findsOneWidget);
    await tester.tap(find.text('保留现有条目'));
    await tester.pumpAndSettle();
    expect(find.text('A余额'), findsOneWidget);
    expect(currentField(tester).controller!.text, '123');
    expect(find.text('B积分'), findsNothing);
  });

  testWidgets('已有填写选择替换，带出新模板', (tester) async {
    await openPage(tester);
    await selectType(tester, '会员卡');
    currentField(tester).controller!.text = '123';
    await tester.pump();
    await selectType(tester, '储值预存卡');
    expect(find.text('替换条目'), findsOneWidget);
    await tester.tap(find.text('替换条目'));
    await tester.pumpAndSettle();
    expect(find.text('B积分'), findsOneWidget);
    expect(find.text('A余额'), findsNothing);
    expect(currentField(tester).controller!.text, isEmpty);
  });

  testWidgets('无新模板时也确认，替换后不残留旧条目', (tester) async {
    await openPage(tester);
    await selectType(tester, '会员卡');
    currentField(tester).controller!.text = '123';
    await tester.pump();
    await selectType(tester, '优惠券包');
    expect(find.text('替换条目'), findsOneWidget);
    await tester.tap(find.text('替换条目'));
    await tester.pumpAndSettle();
    expect(find.text('A余额'), findsNothing);
    expect(currentField(tester).controller!.text, isEmpty);
  });

  testWidgets('推荐条目未填写时切换直接带出新模板', (tester) async {
    await openPage(tester);
    await selectType(tester, '会员卡');
    await selectType(tester, '储值预存卡');
    expect(find.text('B积分'), findsOneWidget);
    expect(find.text('切换权益类型'), findsNothing);
  });

  testWidgets('手改条目名称也需要确认，关闭弹窗保留内容', (tester) async {
    await openPage(tester);
    await selectType(tester, '会员卡');
    final nameDropdown = find.byWidgetPredicate(
      (widget) =>
          widget is DropdownButton<String> &&
          widget.items!.any(
            (item) => item.value == '__new__' || item.value == '储值余额',
          ),
    );
    await tester.ensureVisible(nameDropdown);
    await tester.pumpAndSettle();
    await tester.tap(nameDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义名称…').last);
    await tester.pumpAndSettle();
    // 自定义名称沿用所选条目类型。

    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '我的余额',
    );
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    await selectType(tester, '储值预存卡');
    expect(find.text('切换权益类型'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('我的余额'), findsOneWidget);
    expect(find.text('B积分'), findsNothing);
  });

  testWidgets('权益类型设置不再包含单一条目映射', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: EquityVarietyPage())),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DropdownButton<String>), findsNothing);
    expect(find.textContaining('默认条目类型'), findsNothing);
  });
}
