import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';

void main() {
  late AppDatabase db;
  late AssetService service;
  var owner = 'A';
  setUp(() {
    owner = 'A';
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => owner);
  });
  tearDown(() => db.close());
  Future<AssetDetail> fixture() async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'old',
      initialBalance: 100,
    );
    await service.addItem(
      assetId: id,
      itemType: 'balance',
      name: 'balance',
      unit: '元',
      baseline: 100,
      current: 80,
    );
    return (await service.getAssetDetail(id))!;
  }

  test(
    'legacy model change cannot reset cached quantities without conversion consent',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'legacy',
        initialBalance: 100,
      );
      final before = (await service.getAssetDetail(id))!;
      await expectLater(
        service.updateAssetProfile(
          expected: before,
          asset: AssetBaseCompanion(
            id: Value(id),
            assetType: const Value('subscription'),
          ),
          items: [],
          operationId: 'unconfirmed-model-change',
          admissionLease: SessionNotificationAction.captureBusinessLease(),
        ),
        throwsStateError,
      );
      final after = (await service.getAssetDetail(id))!;
      expect(after.asset.toJson(), before.asset.toJson());
      expect(
        after.transactions.map((tx) => tx.toJson()).toList(),
        before.transactions.map((tx) => tx.toJson()).toList(),
      );
      expect(await db.getSubscriptionExtension(id, userId: 'A'), isNull);
      expect(await db.select(db.commandReceipt).get(), isEmpty);
    },
  );

  Future<void> save(
    AssetDetail expected, {
    AssetBaseCompanion? asset,
    List<AssetItemsCompanion>? items,
    AssetSubscriptionCompanion? subscription,
    String operationId = 'profile-edit',
  }) => service.updateAssetProfile(
    expected: expected,
    asset:
        asset ??
        AssetBaseCompanion(
          id: Value(expected.asset.id),
          name: const Value('edited'),
        ),
    items:
        items ??
        expected.items
            .map((item) => AssetItemsCompanion(id: Value(item.id)))
            .toList(),
    subscription: subscription,
    operationId: operationId,
    admissionLease: SessionNotificationAction.captureBusinessLease(),
  );

  test(
    'full edit preserves identity, ledger and stable item IDs; retry adds no duplicate',
    () async {
      final before = await fixture();
      final oldLedger = before.transactions.map((tx) => tx.toJson()).toList();
      final merchant = await service.insertMerchant(
        MerchantsCompanion.insert(name: 'second', category: 'custom'),
      );
      final asset = AssetBaseCompanion(
        id: Value(before.asset.id),
        platformId: Value(merchant),
        name: const Value('new'),
        categoryId: const Value('daily'),
        subCategory: const Value('次卡'),
        cardNumber: const Value('account'),
        bindingPhone: const Value('12345'),
        bindingEmail: const Value('x@y.test'),
        remark: const Value('note'),
        effectiveFrom: Value(DateTime(2026)),
        effectiveUntil: Value(DateTime(2030)),
      );
      final drafts = [
        AssetItemsCompanion(
          id: Value(before.items.single.id),
          name: const Value('renamed'),
          current: const Value(70),
        ),
        const AssetItemsCompanion(
          itemType: Value('times'),
          name: Value('visits'),
          unit: Value('次'),
          current: Value(5),
        ),
      ];
      await save(before, asset: asset, items: drafts);
      await save(before, asset: asset, items: drafts);
      final after = (await service.getAssetDetail(before.asset.id))!;
      expect(after.asset.platformId, merchant);
      expect(after.asset.name, 'new');
      expect(after.asset.subCategory, '次卡');
      expect(after.asset.cardNumber, 'account');
      expect(after.asset.bindingPhone, '12345');
      expect(after.asset.bindingEmail, 'x@y.test');
      expect(after.asset.effectiveFrom, DateTime(2026));
      expect(after.asset.effectiveUntil, DateTime(2030));
      expect(after.items, hasLength(2));
      expect(after.items.first.id, before.items.single.id);
      expect(after.items.first.current, 70);
      expect(
        after.transactions
            .where((tx) => tx.txType != 'adjust')
            .map((tx) => tx.toJson())
            .toList(),
        oldLedger,
      );
      expect(
        after.transactions
            .where((tx) => tx.txType == 'adjust')
            .single
            .cashDirection,
        'none',
      );
    },
  );

  test(
    'stale item state refuses entire profile instead of overwriting consumption',
    () async {
      final before = await fixture();
      await service.updateItem(
        before.items.single.id,
        const AssetItemsCompanion(current: Value(60)),
      );
      await expectLater(save(before), throwsStateError);
      final after = (await service.getAssetDetail(before.asset.id))!;
      expect(after.asset.name, 'old');
      expect(after.items.single.current, 60);
    },
  );

  test(
    'invalid child rolls back parent, deletion, extension and receipt',
    () async {
      final before = await fixture();
      await expectLater(
        save(
          before,
          asset: AssetBaseCompanion(
            id: Value(before.asset.id),
            name: const Value('bad'),
            assetType: const Value('subscription'),
          ),
          items: [
            const AssetItemsCompanion(
              itemType: Value('times'),
              name: Value('bad'),
              current: Value(-1),
            ),
          ],
          subscription: const AssetSubscriptionCompanion(
            agreedPriceCents: Value(100),
          ),
        ),
        throwsArgumentError,
      );
      final after = (await service.getAssetDetail(before.asset.id))!;
      expect(after.asset.toJson(), before.asset.toJson());
      expect(after.items.single.toJson(), before.items.single.toJson());
      expect(
        await db.getSubscriptionExtension(before.asset.id, userId: 'A'),
        isNull,
      );
      expect(await db.select(db.commandReceipt).get(), isEmpty);
    },
  );

  test('removing all items is authoritative and keeps cash history', () async {
    final before = await fixture();
    await save(before, items: []);
    final after = (await service.getAssetDetail(before.asset.id))!;
    expect(after.items, isEmpty);
    expect(after.asset.itemsAuthoritative, isTrue);
    expect(
      after.transactions.map((tx) => tx.toJson()).toList(),
      before.transactions.map((tx) => tx.toJson()).toList(),
    );
  });

  test('legacy metadata edit preserves original model and balance', () async {
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'legacy',
      initialBalance: 100,
    );
    final before = (await service.getAssetDetail(id))!;
    expect(before.asset.itemsAuthoritative, isFalse);
    await save(before, items: []);
    expect(
      (await service.getAssetDetail(id))!.asset.itemsAuthoritative,
      isFalse,
    );
  });

  test('subscription contract editing never overwrites paid facts', () async {
    final id = await service.createSubscriptionAsset(
      platformId: 1,
      name: 'sub',
      agreedPriceCents: 19900,
      paidAmountCents: 17900,
      cashDirection: 'out',
      billingCycle: 'yearly',
    );
    final before = (await service.getAssetDetail(id))!;
    final oldSub = before.extension as AssetSubscriptionData;
    await save(
      before,
      subscription: const AssetSubscriptionCompanion(
        agreedPriceCents: Value(29900),
        billingCycle: Value('monthly'),
        autoRenew: Value(false),
      ),
    );
    final after = (await service.getAssetDetail(id))!;
    final sub = after.extension as AssetSubscriptionData;
    expect(sub.agreedPriceCents, 29900);
    expect(sub.billingCycle, 'monthly');
    expect(sub.actualPrice, oldSub.actualPrice);
    expect(sub.totalPaidAmount, oldSub.totalPaidAmount);
    expect(sub.totalPaidPeriods, oldSub.totalPaidPeriods);
    expect(
      after.transactions.map((tx) => tx.toJson()).toList(),
      before.transactions.map((tx) => tx.toJson()).toList(),
    );
  });

  test(
    'type changes create required extension and preserve inactive extensions',
    () async {
      var before = await fixture();
      final id = before.asset.id;
      for (final type in [
        'subscription',
        'points',
        'stored_value',
        'credit',
        'mileage',
        'debt',
        'other',
        'subscription',
      ]) {
        await save(
          before,
          asset: AssetBaseCompanion(id: Value(id), assetType: Value(type)),
          subscription: type == 'subscription'
              ? const AssetSubscriptionCompanion(agreedPriceCents: Value(300))
              : null,
          operationId: 'convert-${before.asset.assetType}-$type',
        );
        before = (await service.getAssetDetail(id))!;
        expect(before.asset.assetType, type);
        if (['subscription', 'points', 'stored_value'].contains(type)) {
          expect(before.extension, isNotNull);
        }
      }
      expect(await db.getStoredValueExtension(id, userId: 'A'), isNotNull);
      expect(await db.getPointsExtension(id, userId: 'A'), isNotNull);
      expect((before.extension as AssetSubscriptionData).agreedPriceCents, 300);
    },
  );

  test(
    'foreign item ID and changed owner refuse without partial parent write',
    () async {
      final before = await fixture();
      final other = await fixture();
      await expectLater(
        save(
          before,
          items: [AssetItemsCompanion(id: Value(other.items.single.id))],
        ),
        throwsStateError,
      );
      owner = 'B';
      await expectLater(save(before), throwsStateError);
      owner = 'A';
      expect(
        (await service.getAssetDetail(before.asset.id))!.asset.name,
        'old',
      );
    },
  );

  test(
    'replacing a linked item detaches ledger without deleting its paid facts',
    () async {
      final before = await fixture();
      final tx = await db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(before.asset.id),
          itemId: Value(before.items.single.id),
          txType: const Value('recharge'),
          txDirection: const Value('in'),
          txAmount: const Value(100),
          txUnit: const Value('元'),
          cashDirection: const Value('out'),
          paidAmountCents: const Value(9000),
          paidCurrency: const Value('CNY'),
        ),
        userId: 'A',
      );
      final snapshot = (await service.getAssetDetail(before.asset.id))!;
      await save(
        snapshot,
        items: [
          const AssetItemsCompanion(
            itemType: Value('times'),
            name: Value('new visits'),
            current: Value(6),
          ),
        ],
      );
      final after = (await service.getAssetDetail(before.asset.id))!;
      final payment = after.transactions.singleWhere((row) => row.id == tx);
      expect(payment.itemId, isNull);
      expect(payment.paidAmountCents, 9000);
      expect(payment.cashDirection, 'out');
      expect(after.items.single.itemType, 'times');
      expect(after.items.single.id, isNot(before.items.single.id));
    },
  );

  test(
    'reclassifying legacy auxiliary renewal preserves its non-service meaning',
    () async {
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'legacy sub',
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'quota',
        current: 10,
      );
      final tx = await db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(id),
          itemId: Value(item),
          txType: const Value('renewal'),
          txDirection: const Value('in'),
          txAmount: const Value(1),
          txUnit: const Value('期'),
        ),
        userId: 'A',
      );
      await save(
        (await service.getAssetDetail(id))!,
        items: [
          AssetItemsCompanion(
            id: Value(item),
            itemType: const Value('service'),
          ),
        ],
      );
      final after = (await service.getAssetDetail(id))!;
      expect(after.transactions.singleWhere((row) => row.id == tx).txUnit, '次');
      expect(after.items.single.id, item);
    },
  );

  test(
    'expired legacy subscription changes type without converting overdue days into money',
    () async {
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'expired',
        currentPeriodStart: DateTime(2000),
        currentPeriodEnd: DateTime(2001),
      );
      final before = (await service.getAssetDetail(id))!;
      expect(before.asset.remainingValue, lessThan(0));
      await save(
        before,
        asset: AssetBaseCompanion(
          id: Value(id),
          assetType: const Value('stored_value'),
        ),
        items: [
          const AssetItemsCompanion(
            itemType: Value('balance'),
            name: Value('new balance'),
            current: Value(12),
          ),
        ],
      );
      final after = (await service.getAssetDetail(id))!;
      expect(after.asset.assetType, 'stored_value');
      expect(after.asset.remainingValue, 0);
      expect(after.asset.valueUnit, '元');
      expect(after.asset.itemsAuthoritative, isTrue);
      expect(after.items.single.current, 12);
      expect(
        after.transactions.map((tx) => tx.toJson()).toList(),
        before.transactions.map((tx) => tx.toJson()).toList(),
      );
    },
  );

  test('expired editor lease refuses even same-account relogin', () async {
    final before = await fixture();
    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.updateAssetProfile(
        expected: before,
        asset: AssetBaseCompanion(
          id: Value(before.asset.id),
          name: const Value('bad'),
        ),
        items: [],
        operationId: 'expired',
        admissionLease: lease,
      ),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect((await service.getAssetDetail(before.asset.id))!.asset.name, 'old');
  });
}
