import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/settings/presentation/merchant_manage_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/equity_catalog_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('per 账户隔离下删除自己商户不被跨账户引用阻断', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'test-user');
    await service.getAllMerchants();
    await db.delete(db.merchants).go();
    final merchant = await service.insertMerchant(
      MerchantsCompanion.insert(name: '被引用商户', category: 'custom'),
    );
    // P2（2026-10-27）：服务已拒绝跨账户父关联，这里直接插库模拟历史脏数据，
    // 用于验证「删除自己商户不被其他账户的残留引用阻断」。
    await db
        .into(db.assetBase)
        .insert(
          AssetBaseCompanion.insert(
            userId: 'other-user',
            name: Value('其他账户权益'),
            platformId: merchant,
            assetType: 'points',
            categoryId: Value('finance'),
          ),
        );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: MerchantManagePage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // per 账户隔离：test-user 删除自己的商户成功，不探测 other-user 的引用。
    expect(find.textContaining('该商户仍被其他账户或权益引用'), findsNothing);
    expect(await service.getAllMerchants(), isEmpty);
  });
  testWidgets('商户编辑完整草稿删除类型、清空条目、改名并重新打开', (tester) async {
    tester.view.physicalSize = const Size(1600, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    await EquityCatalogService(
      currentUserId: () async => 'test-user',
    ).addCustomItemName('balance', '管理推荐余额');
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'test-user');
    await service.getAllMerchants();
    await db.delete(db.merchants).go();
    final id = await service.insertMerchant(
      MerchantsCompanion.insert(name: '旧商户', category: 'custom'),
    );
    final catalog = EquityCatalogService(
      currentUserId: service.currentCatalogOwner,
    );
    await catalog.runMerchantCatalogWrite(
      db,
      (writer) => writer.save(
        id,
        '旧商户',
        {
          for (final type in ['自定义甲', '自定义乙'])
            type: const [EquityItemTemplate(type: 'balance', name: '旧余额')],
        },
        knownMerchants: {id: '旧商户'},
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: const MaterialApp(home: MerchantManagePage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    expect(find.byTooltip('删除条目'), findsNWidgets(2));
    final itemDropdown = find
        .byWidgetPredicate(
          (w) =>
              w is DropdownButton<String> &&
              w.items!.any((e) => e.value == '旧余额'),
        )
        .first;
    final options = tester.widget<DropdownButton<String>>(itemDropdown);
    expect(options.value, '旧余额');
    expect(options.items!.map((e) => e.value), contains('管理推荐余额'));
    await tester.tap(find.byTooltip('移除该模板').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除条目').first);
    await tester.pumpAndSettle();
    final nameField = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == '商户名称',
    );
    await tester.enterText(nameField, '新商户');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    if (find.text('确认绑定此商户').evaluate().isNotEmpty) {
      await tester.tap(find.text('确认绑定此商户'));
      await tester.pumpAndSettle();
    }
    expect(find.byType(AlertDialog), findsNothing);
    expect((await service.getAllMerchants()).single.name, '新商户');
    expect(
      (await catalog.merchantCatalogFor(
        id,
        '新商户',
        knownMerchants: {id: '新商户'},
      )).templates,
      {'自定义甲': <EquityItemTemplate>[]},
    );
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    expect(find.byTooltip('移除该模板'), findsOneWidget);
    expect(find.byTooltip('删除条目'), findsNothing);
  });
}
