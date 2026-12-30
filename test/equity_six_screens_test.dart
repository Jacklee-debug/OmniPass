import 'dart:convert';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/constants/asset_quantity.dart';
import 'package:omnipass/core/constants/item_fields.dart';
import 'package:omnipass/core/constants/item_types.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'package:omnipass/features/asset/presentation/item_editor.dart';
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  late int asset, quota;
  late DateTime end;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'auto_backup': false});
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'a');
    end = DateTime(2035, 3, 31);
    final merchant = await service.insertMerchant(
      MerchantsCompanion.insert(name: 'OpenAI', category: 'custom'),
    );
    asset = await service.createSubscriptionAsset(
      platformId: merchant,
      name: 'Plus',
      subCategory: '软件订阅',
      agreedPriceCents: 19900,
      currentPeriodEnd: end,
    );
    await service.addItem(
      assetId: asset,
      itemType: 'service',
      name: 'Plus 服务期',
      unit: '期',
      expiresAt: end,
    );
    quota = await service.addItem(
      assetId: asset,
      itemType: 'usage_quota',
      name: '另购额度',
      unit: 'Credits',
      current: 40,
    );
  });
  tearDown(() async => db.close());
  test('订阅中的独立次卡续期不得延长跟随订阅的额度或改变合同', () async {
    final attached = await service.addItem(
      assetId: asset,
      itemType: 'usage_quota',
      unit: 'Token',
      name: '随订阅到期',
      current: 31,
      expiresAt: end,
      termInherited: true,
    );
    final earlier = DateTime(2034, 12, 1);
    final card = await service.addItem(
      assetId: asset,
      itemType: 'times',
      name: '独立课包',
      current: 2,
      expiresAt: earlier,
    );
    final later = DateTime(2037);
    await service.renewAssetExpiry(
      asset,
      later,
      itemId: card,
      expectedExpiresAt: earlier,
    );
    final after = (await service.getAssetDetail(asset))!;
    expect(after.items.singleWhere((i) => i.id == card).expiresAt, later);
    expect(after.items.singleWhere((i) => i.id == attached).expiresAt, end);
    expect((after.extension as AssetSubscriptionData).currentPeriodEnd, end);
    final plan = after.items.singleWhere((i) => i.itemType == 'service');
    final newEnd = DateTime(2036);
    await service.renewAssetExpiry(
      asset,
      newEnd,
      itemId: plan.id,
      expectedExpiresAt: end,
    );
    final renewed = (await service.getItem(attached))!;
    expect(renewed.expiresAt, newEnd);
    expect(renewed.current, 31);
    expect((await service.getItem(quota))!.expiresAt, isNull);
  });

  test('服务续费不移动历史欠款还款日，独立批次的期限不覆盖服务期', () async {
    final debt = await service.addItem(
      assetId: asset,
      itemType: 'debt',
      unit: '元',
      name: '账单',
      current: 5,
      termInherited: true,
      expiresAt: end,
    );
    final plan = (await service.getItems(
      asset,
    )).firstWhere((i) => i.itemType == 'service');
    final earlier = DateTime(2034);
    await service.updateItem(
      quota,
      AssetItemsCompanion(expiresAt: Value(earlier)),
    );
    final next = DateTime(2036);
    await service.renewAssetExpiry(
      asset,
      next,
      itemId: plan.id,
      expectedExpiresAt: end,
    );
    expect((await service.getItem(debt))!.expiresAt, end);
    expect((await service.getItem(debt))!.current, 5);
    final detail = (await service.getAssetDetail(asset))!;
    expect(detail.asset.effectiveUntil, next);
    expect((detail.extension as AssetSubscriptionData).currentPeriodEnd, next);
    expect((await service.getItem(quota))!.expiresAt, earlier);
    expect(
      (await service.getFactProjection(detail.asset)).effectiveUntil,
      earlier,
    );
  });

  test('完整编辑降低授信不能绕过当前值检查，失败回滚', () async {
    for (final type in ['credit', 'credits']) {
      await expectLater(
        service.addItem(
          assetId: asset,
          itemType: type,
          name: '超额',
          unit: '元',
          baseline: 100,
          current: 900,
        ),
        throwsArgumentError,
      );
      final id = await service.addItem(
        assetId: asset,
        itemType: type,
        unit: '元',
        name: '授信',
        baseline: 100,
        current: 85,
      );
      final before = (await service.getAssetDetail(asset))!;
      await expectLater(
        service.updateAssetProfile(
          expected: before,
          asset: AssetBaseCompanion(
            id: Value(asset),
            name: const Value('不应保存'),
          ),
          items: [
            for (final row in before.items)
              AssetItemsCompanion(
                id: Value(row.id),
                baseline: row.id == id ? const Value(70) : const Value.absent(),
              ),
          ],
          operationId: 'reduce-$type',
          admissionLease: SessionNotificationAction.captureBusinessLease(),
        ),
        throwsArgumentError,
      );
      expect((await service.getItem(id))!.baseline, 100);
      expect(
        (await service.getAssetDetail(asset))!.asset.name,
        before.asset.name,
      );
    }
  });

  test('旧超授信额经 JSON 往返保留原值，不自动调整', () async {
    final id = await service.addItem(
      assetId: asset,
      itemType: 'credits',
      name: '旧授信',
      unit: '元',
      baseline: 1000,
      current: 900,
    );
    await db.customStatement('UPDATE asset_items SET baseline=100 WHERE id=?', [
      id,
    ]);
    final restored = AppDatabase.test(NativeDatabase.memory());
    addTearDown(restored.close);
    final b = AssetService(restored, currentUserId: () async => 'b');
    expect(await b.importFromJson(await service.exportToJson()), 1);
    final copy = (await b.getAllAssetsWithPlatform()).single.asset;
    final row = (await b.getItems(
      copy.id,
    )).singleWhere((i) => i.itemType == 'credits');
    expect(row.baseline, 100);
    expect(row.current, 900);
  });

  test('十进制扣减可恰好用尽，核对差额不含浮点尾数', () async {
    final id = await service.addItem(
      assetId: asset,
      itemType: 'duration',
      unit: '小时',
      name: '时长包',
      current: 0.3,
    );
    Future<void> use(double n) async {
      final initial = (await service.getItem(id))!;
      await service.recordChange(
        itemId: id,
        expectedItem: initial,
        txType: 'consume',
        amount: n,
      );
    }

    await use(0.1);
    expect((await service.getItem(id))!.current, 0.2);
    await use(0.2);
    expect((await service.getItem(id))!.current, 0);
    expect(itemNumber(0.0000001), '0.0000001');
    expect(itemAfterDelta('balance', 0.3, -0.1), 0.2);
    expect(
      itemAfterDelta('miles', 0.000000000009, -0.000000000002),
      0.000000000007,
    );
    final money = await service.addItem(
      assetId: asset,
      itemType: 'balance',
      unit: '元',
      name: '余额',
      current: 0.3,
    );
    await service.recordChange(
      itemId: money,
      expectedItem: await service.getItem(money),
      txType: 'adjust',
      amount: 0.2,
      targetCurrent: 0.1,
    );
    expect(
      (await service.getTransactions(
        asset,
      )).singleWhere((r) => r.itemId == money).txAmount,
      0.2,
    );
  });

  testWidgets('旧按周服务条目支持重新打开与 JSON 往返', (tester) async {
    final id = await service.addItem(
      assetId: asset,
      itemType: 'membership',
      name: '旧会员',
      unit: '期',
      renewCycle: 'weekly',
    );
    final row = (await service.getItem(id))!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ItemEditor(
            title: '测试',
            subtitle: '旧条目',
            initial: ItemInput.fromItem(row),
            locked: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('按周'), findsWidgets);
    final restored = AppDatabase.test(NativeDatabase.memory());
    addTearDown(restored.close);
    final b = AssetService(restored, currentUserId: () async => 'b');
    expect(await b.importFromJson(await service.exportToJson()), 1);
    final copy = (await b.getAllAssetsWithPlatform()).single.asset;
    expect(
      (await b.getItems(
        copy.id,
      )).singleWhere((i) => i.itemType == 'membership').renewCycle,
      'weekly',
    );
  });

  test('六个产品按实际用途收窄，旧授信标识保持原意', () {
    expect(EquityCatalogService.seedsFor('腾讯云服务器'), ['云资源', '储值预存卡']);
    expect(EquityCatalogService.seedsFor('腾讯视频'), ['会员卡']);
    expect(EquityCatalogService.seedsFor('Apple Pay'), ['支付账户']);
    expect(EquityCatalogService.seedsFor('Apple Store'), ['软件订阅', '软件授权']);
    expect(EquityCatalogService.seedsFor('美区服务器'), ['云资源']);
    expect(EquityCatalogService.seedsFor('Deepseek').first, '储值预存卡');
    expect(itemTypeLabel('credits'), '信用额度');
    expect(itemTypeLabel('membership'), '服务权益');
    expect(itemTypeLabel('miles'), '里程');
    expect(itemTypeLabel('usage_quota'), '使用额度');
    expect(EquityItemTemplate.fromLegacy('credits|可用|42').type, 'credits');
    const template = EquityItemTemplate(
      type: 'usage_quota',
      name: '推理包',
      unit: 'Token',
    );
    expect(EquityItemTemplate.fromJson(template.toJson()), template);
  });
  test('整数、精度和空值', () {
    for (final v in [
      '',
      '1.25',
      '1e2',
      '-1',
      '9007199254740992',
      '1,200',
      'NaN',
    ]) {
      expect(parseItemNumber('usage_quota', v), isNull, reason: v);
    }
    expect(parseItemNumber('ticket', '2.1'), isNull);
    expect(parseItemNumber('times', '0'), 0);
    expect(parseItemNumber('duration', '2.5'), 2.5);
    expect(parseItemNumber('balance', '-20', current: true), -20);
    expect(parseItemNumber('balance', '1.005'), isNull);
    expect(parseItemNumber('credit', '-1'), isNull);
  });
  test('加购一次、回执重试、获赠、使用、核对；订阅独立且计费仅一次', () async {
    final before = (await service.getItem(quota))!;
    Future<void> buy() => service.recordChange(
      itemId: quota,
      txType: 'recharge',
      amount: 50,
      expectedItem: before,
      cashDirection: 'out',
      paidAmountCents: 2000,
      paidCurrency: 'CNY',
      operationId: 'quota-test-purchase',
    );
    await buy();
    await buy();
    expect((await service.getItem(quota))!.current, 90);
    expect(await service.getTransactions(asset), hasLength(1));
    await expectLater(
      service.recordChange(
        itemId: quota,
        txType: 'consume',
        amount: 1,
        expectedItem: before,
      ),
      throwsStateError,
    );
    await service.recordChange(itemId: quota, txType: 'earn', amount: 10);
    await service.recordChange(itemId: quota, txType: 'consume', amount: 9);
    await service.recordChange(
      itemId: quota,
      txType: 'adjust',
      amount: 4,
      targetCurrent: 87,
      expectedItem: await service.getItem(quota),
    );
    final events = await service.getTransactions(asset);
    expect(events, hasLength(4));
    expect(events.where((e) => e.cashDirection == 'none'), hasLength(3));
    expect(events.firstWhere((e) => e.txType == 'adjust').txDirection, 'out');
    expect((await service.getItem(quota))!.current, 87);
    expect((await service.getAssetPaidSummary(asset)).knownCnyCents, 2000);
    final subscription = await db.getSubscriptionExtension(asset, userId: 'a');
    expect(subscription!.agreedPriceCents, 19900);
    expect(subscription.currentPeriodEnd, end);
  });
  test('加购越界、单位变更、空值、非整数全部回滚', () async {
    for (final amount in [1.1, double.infinity, maxAssetQuantity.toDouble()]) {
      await expectLater(
        service.recordChange(itemId: quota, txType: 'recharge', amount: amount),
        throwsA(anyOf(isA<StateError>(), isA<ArgumentError>())),
      );
    }
    await expectLater(
      service.updateItem(
        quota,
        const AssetItemsCompanion(unit: Value('Token')),
      ),
      throwsArgumentError,
    );
    await expectLater(
      service.addItem(
        assetId: asset,
        itemType: 'usage_quota',
        name: '旧授信',
        unit: '元',
        current: 2,
      ),
      throwsArgumentError,
    );
    expect((await service.getItem(quota))!.current, 40);
    expect(await service.getTransactions(asset), isEmpty);
  });
  test('不同批次不合计。JSON 往返保留单位、期限和旧标识，坏单位整包拒绝', () async {
    await service.addItem(
      assetId: asset,
      itemType: 'usage_quota',
      unit: 'Token',
      name: 'API 用量',
      current: 80,
      expiresAt: end,
    );
    await service.addItem(
      assetId: asset,
      itemType: 'credits',
      unit: '元',
      name: '旧授信',
      current: 70,
    );
    final stats = await service.getStatistics();
    expect((stats['valueByUnit'] as Map).keys, isNot(contains('Token')));
    expect(
      (stats['currentByTypeAndUnit'] as Map).keys,
      isNot(contains('usage_quota')),
    );
    final restored = AppDatabase.test(NativeDatabase.memory());
    addTearDown(restored.close);
    final b = AssetService(restored, currentUserId: () async => 'b');
    final raw = await service.exportToJson();
    final bad = jsonDecode(raw);
    (bad['tables']['asset_items'] as List).firstWhere(
      (row) => row['item_type'] == 'usage_quota',
    )['unit'] = '元';
    await expectLater(b.importFromJson(jsonEncode(bad)), throwsFormatException);
    expect(await b.getAllAssetsWithPlatform(), isEmpty);
    expect(await b.importFromJson(raw), 1);
    final items = await b.getItems(
      (await b.getAllAssetsWithPlatform()).single.asset.id,
    );
    expect(items.singleWhere((e) => e.unit == 'Token').expiresAt, end);
    expect(items.singleWhere((e) => e.itemType == 'credits').current, 70);
    expect(items.singleWhere((e) => e.unit == 'Credits').current, 40);
  });
  for (final width in [320, 390, 1100]) {
    testWidgets('十种表单按类型变更，服务不问数量，宽度 $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width.toDouble(), 850);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ItemEditor(title: '私教课', subtitle: '健身房'),
          ),
        ),
      );
      for (final t in kItemTypes) {
        final button = find.byKey(ValueKey('kind-${t.id}'));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pumpAndSettle();
        if (t.id == 'service') {
          expect(find.byKey(const ValueKey('item-current')), findsNothing);
          expect(find.text('续费周期'), findsOneWidget);
        } else {
          expect(
            find.text(itemFields(t.id).current),
            findsWidgets,
            reason: t.id,
          );
          expect(find.byKey(const ValueKey('item-current')), findsOneWidget);
        }
        if (t.id == 'credit') expect(find.text('每月账单日'), findsOneWidget);
        if (t.id == 'usage_quota') expect(find.text('计量单位'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: t.label);
      }
    });
  }
  testWidgets('次数只填总量不自动变成当前值，编辑余量为 0 可保存', (tester) async {
    ItemInput? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                result = await editItemSheet(
                  ctx,
                  title: '私教课',
                  subtitle: '健身房',
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('item-baseline')), '12');
    await tester.tap(find.byKey(const ValueKey('equity-submit')));
    await tester.pumpAndSettle();
    expect(find.textContaining('已用完请填 0'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('item-current')), '0');
    await tester.tap(find.byKey(const ValueKey('equity-submit')));
    await tester.pumpAndSettle();
    expect(result!.baseline, '12');
    expect(result!.current, '0');
  });
  test('不同账号和会话不能提交旧额度预览，额度不接受续费', () async {
    final old = (await service.getItem(quota))!;
    final other = AssetService(db, currentUserId: () async => 'b');
    await expectLater(
      other.recordChange(
        itemId: quota,
        txType: 'recharge',
        amount: 5,
        expectedItem: old,
      ),
      throwsStateError,
    );
    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.recordChange(
        itemId: quota,
        txType: 'consume',
        amount: 2,
        expectedItem: old,
        admissionLease: lease,
      ),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    await expectLater(
      service.renewAssetExpiry(
        asset,
        DateTime(2040),
        itemId: quota,
        expectedExpiresAt: null,
      ),
      throwsStateError,
    );
    expect((await service.getItem(quota))!.current, 40);
    expect(await service.getTransactions(asset), isEmpty);
  });
  test('未生效额度只作记录，已过还款日不抹去欠款', () async {
    final future = await service.addItem(
      assetId: asset,
      itemType: 'usage_quota',
      unit: 'Token',
      name: '下期',
      current: 90,
      startAt: DateTime(2099),
    );
    await service.addItem(
      assetId: asset,
      itemType: 'debt',
      name: '待还',
      unit: '元',
      current: 130,
      expiresAt: DateTime(2020),
    );
    final facts = await service.getFactProjection(
      (await service.getAssetDetail(asset))!.asset,
    );
    expect(facts.quotaLabels.single, contains('40 Credits'));
    expect(facts.currentByTypeAndUnit['debt']!['元'], 130);
    await expectLater(
      service.recordChange(itemId: future, txType: 'consume', amount: 1),
      throwsStateError,
    );
    expect(
      (await service.getRemainingRights())
          .expand((a) => a.lines)
          .any((e) => e.name == '下期'),
      isFalse,
    );
  });
  testWidgets('详情编辑已有条目，清空拒绝并保存核对差额', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(home: AssetDetailPage(assetId: asset)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('edit-item-$quota')));
    await tester.pumpAndSettle();
    final current = find.byKey(const ValueKey('item-current'));
    await tester.enterText(current, '');
    await tester.tap(find.byKey(const ValueKey('equity-submit')));
    await tester.pumpAndSettle();
    expect(find.textContaining('已用完请填 0'), findsOneWidget);
    await tester.enterText(current, '32');
    await tester.tap(find.byKey(const ValueKey('equity-submit')));
    await tester.pumpAndSettle();
    expect((await service.getItem(quota))!.current, 32);
    final tx = (await service.getTransactions(asset)).single;
    expect(tx.txAmount, 8);
    expect(tx.cashDirection, 'none');
    expect((await service.getItems(asset)).first.expiresAt, end);
  });
  test('十种条目新建后按原始类型、起始值、当前值及日期重读', () async {
    final expected = <int, AssetItem>{};
    for (final t in kItemTypes) {
      final period = t.id == 'service';
      final id = await service.addItem(
        assetId: asset,
        itemType: t.id,
        unit: t.id == 'usage_quota' ? 'Token' : t.unit,
        name: '同名记录',
        current: period
            ? 0
            : t.id == 'duration'
            ? 2.5
            : 8,
        baseline: period ? null : 12,
        startAt: DateTime(2025, 1, 2),
        expiresAt: end,
        billingDay: t.id == 'credit' ? 6 : null,
        dueDay: ['credit', 'debt'].contains(t.id) ? 18 : null,
        renewCycle: period ? 'yearly' : null,
        autoRenew: period,
      );
      expected[id] = (await service.getItem(id))!;
    }
    final reloaded = (await service.getAssetDetail(asset))!;
    final rows = reloaded.items
        .where((e) => expected.containsKey(e.id))
        .toList();
    expect(rows, hasLength(10));
    for (final row in rows) {
      expect(row, expected[row.id]);
      final v = ItemInput.fromItem(row);
      expect(v.type, row.itemType);
      expect(v.unit, row.unit);
      expect(v.end, end);
      expect(v.start, DateTime(2025, 1, 2));
      expect(v.billingDay, row.itemType == 'credit' ? 6 : null);
      expect(v.dueDay, ['credit', 'debt'].contains(v.type) ? 18 : null);
      if (v.type == 'service') {
        expect(v.baseline, isEmpty);
        expect(v.autoRenew, isTrue);
        expect(v.cycle, 'yearly');
      } else {
        expect(v.current, v.type == 'duration' ? '2.5' : '8');
        expect(v.baseline, '12');
      }
    }
    expect(reloaded.transactions, isEmpty);
  });

  testWidgets('详情加购预览、实付、保存后回显', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 1000);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          assetServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(home: AssetDetailPage(assetId: asset)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('加购额度'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('change-quantity')), '50');
    await tester.pump();
    expect(find.text('90'), findsOneWidget);
    await tester.ensureVisible(find.text('确认本次实付'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认本次实付'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('change-paid')), '20');
    await tester.tap(find.byKey(const ValueKey('equity-submit')));
    await tester.pumpAndSettle();
    expect(await service.getTransactions(asset), hasLength(1));
    expect((await service.getItem(quota))!.current, 90);
    expect((await service.getAssetPaidSummary(asset)).knownCnyCents, 2000);
    expect(find.textContaining('90 Credits'), findsWidgets);
  });
}
