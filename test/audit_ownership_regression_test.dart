import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/tag_service.dart';

// Controlled interleaving: the pending writer finishes immediately before the
// cleanup/change transaction starts, without sleeps or production-only hooks.
class _TransactionBoundaryDatabase extends AppDatabase {
  _TransactionBoundaryDatabase() : super.test(NativeDatabase.memory());
  Future<void> Function()? beforeTransaction;
  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) async {
    final hook = beforeTransaction;
    beforeTransaction = null;
    await hook?.call();
    return super.transaction(action, requireNew: requireNew);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  late TagService tags;
  String? owner;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    owner = 'A';
    service = AssetService(db, currentUserId: () async => owner);
    tags = TagService(db, currentUserId: () async => owner);
  });
  tearDown(() => db.close());
  Future<(int, int)> fixture() async {
    final a = await service.createStoredValueAsset(
      platformId: 1,
      name: 'private',
    );
    final i = await service.addItem(
      assetId: a,
      itemType: 'balance',
      name: 'private item',
      current: 50,
    );
    return (a, i);
  }

  test(
    'asset update cannot transfer ownership or revive a deleted row',
    () async {
      final (asset, _) = await fixture();
      final before = (await db.getAssetById(asset, userId: 'A'))!;
      await expectLater(
        db.updateAsset(
          before.toCompanion(false).copyWith(userId: const Value('B')),
          userId: 'A',
        ),
        throwsStateError,
      );
      expect(await db.getAssetById(asset, userId: 'A'), before);
      expect(await db.getAssetById(asset, userId: 'B'), isNull);
      await expectLater(
        db.updateAsset(
          const AssetBaseCompanion(name: Value('missing id')),
          userId: 'A',
        ),
        throwsStateError,
      );
      expect(
        await db.updateAsset(
          AssetBaseCompanion(id: Value(asset), name: const Value('foreign')),
          userId: 'B',
        ),
        0,
      );
      await db.softDeleteAsset(asset, userId: 'A');
      expect(
        await db.updateAsset(
          AssetBaseCompanion(id: Value(asset), isDeleted: const Value(false)),
          userId: 'A',
        ),
        0,
      );
      expect(await db.getAssetById(asset, userId: 'A'), isNull);
    },
  );

  test(
    'foreign item read and write rejected by all service entry points',
    () async {
      final (asset, item) = await fixture();
      owner = 'B';
      expect(await service.getItems(asset), isEmpty);
      expect(await service.getItem(item), isNull);
      await expectLater(service.consumeItem(item, 7), throwsStateError);
      await expectLater(service.rechargeItem(item, 7), throwsStateError);
      await expectLater(
        service.updateItem(item, const AssetItemsCompanion(current: Value(3))),
        throwsStateError,
      );
      await expectLater(service.deleteItem(item), throwsStateError);
      await expectLater(
        service.recordChange(itemId: item, txType: 'consume', amount: 7),
        throwsStateError,
      );
      owner = 'A';
      expect((await service.getItem(item))!.current, 50);
      owner = null;
      await expectLater(service.getItem(item), throwsStateError);
      await expectLater(service.getItems(asset), throwsStateError);
    },
  );
  test(
    'dormant balances use item current instead of stale parent amount',
    () async {
      final (asset, item) = await fixture();
      await db.updateAsset(
        AssetBaseCompanion(
          id: Value(asset),
          acquiredAt: Value(DateTime(2020, 1, 1)),
          remainingValue: const Value(0),
        ),
        userId: 'A',
      );
      expect(
        (await service.getDormantAssets()).map((a) => a.asset.id),
        contains(asset),
      );
      await service.updateItem(
        item,
        const AssetItemsCompanion(current: Value(0)),
      );
      await db.updateAsset(
        AssetBaseCompanion(id: Value(asset), remainingValue: const Value(50)),
        userId: 'A',
      );
      expect(await service.getDormantAssets(), isEmpty);
    },
  );
  test(
    'direct item add and update reject nonfinite baseline and current',
    () async {
      final (asset, item) = await fixture();
      final before = (await service.getItem(item))!;
      for (final value in [
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        for (final baseline in [true, false]) {
          await expectLater(
            service.addItem(
              assetId: asset,
              itemType: 'balance',
              name: 'invalid',
              baseline: baseline ? value : null,
              current: baseline ? 1 : value,
            ),
            throwsArgumentError,
          );
          await expectLater(
            db.insertItem(
              AssetItemsCompanion.insert(
                userId: 'A',
                assetId: asset,
                itemType: 'balance',
                name: 'invalid DB',
                baseline: Value(baseline ? value : null),
                current: Value(baseline ? 1 : value),
              ),
            ),
            throwsArgumentError,
          );
          final input = baseline
              ? AssetItemsCompanion(baseline: Value(value))
              : AssetItemsCompanion(current: Value(value));
          await expectLater(
            service.updateItem(item, input),
            throwsArgumentError,
          );
          await expectLater(
            db.updateItem(item, input, userId: 'A'),
            throwsArgumentError,
          );
          expect(await service.getItem(item), before);
          expect(await service.getItems(asset), hasLength(1));
          expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
        }
      }
      // Zero and a nullable baseline are valid quantity edits.
      await service.updateItem(
        item,
        const AssetItemsCompanion(baseline: Value(null), current: Value(0)),
      );
      expect((await service.getItem(item))!.baseline, isNull);
      expect((await service.getItem(item))!.current, 0);
    },
  );

  test(
    'unlogged changes reject invalid amounts and arithmetic overflow unchanged',
    () async {
      final (asset, item) = await fixture();
      final before = (await service.getItem(item))!;
      for (final amount in [
        -1.0,
        0.0,
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        await expectLater(
          service.consumeItem(item, amount),
          throwsArgumentError,
        );
        await expectLater(
          service.rechargeItem(item, amount),
          throwsArgumentError,
        );
        expect(await service.getItem(item), before);
        expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
      }
      // Historical values can exceed the current write limit.
      await db.customStatement(
        'UPDATE asset_items SET current=? WHERE id=?', [1.7e308, item],
      );
      await expectLater(
        service.rechargeItem(item, 1.7e308),
        throwsArgumentError,
      );
      expect((await service.getItem(item))!.current, 1.7e308);
      await db.customStatement(
        'UPDATE asset_items SET item_type=?, current=? WHERE id=?',
        ['debt', -1.7e308, item],
      );
      await expectLater(
        service.consumeItem(item, 1.7e308),
        throwsArgumentError,
      );
      expect((await service.getItem(item))!.current, -1.7e308);
      expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
    },
  );

  test(
    'ledger changes reject invalid amounts unknown types and overflow unchanged',
    () async {
      final (asset, item) = await fixture();
      final before = (await service.getItem(item))!;
      for (final type in [
        'recharge',
        'consume',
        'refund',
        'earn',
        'redeem',
        'repay',
        'bill',
      ]) {
        for (final amount in [
          -1.0,
          0.0,
          double.nan,
          double.infinity,
          double.negativeInfinity,
        ]) {
          await expectLater(
            service.recordChange(itemId: item, txType: type, amount: amount),
            throwsArgumentError,
          );
          expect(await service.getItem(item), before);
          expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
        }
      }
      for (final type in ['unknown', '', 'Consume']) {
        await expectLater(
          service.recordChange(itemId: item, txType: type, amount: 1),
          throwsArgumentError,
        );
        expect(await service.getItem(item), before);
        expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
      }
      for (final amount in [
        double.nan,
        double.infinity,
        double.negativeInfinity,
      ]) {
        await expectLater(
          service.recordChange(itemId: item, txType: 'adjust', amount: amount),
          throwsArgumentError,
        );
        expect(await service.getItem(item), before);
        expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
      }
      await db.customStatement(
        'UPDATE asset_items SET current=? WHERE id=?', [1.7e308, item],
      );
      await expectLater(
        service.recordChange(itemId: item, txType: 'recharge', amount: 1.7e308),
        throwsArgumentError,
      );
      expect((await service.getItem(item))!.current, 1.7e308);
      await db.customStatement(
        'UPDATE asset_items SET item_type=?, current=? WHERE id=?',
        ['debt', -1.7e308, item],
      );
      await expectLater(
        service.recordChange(itemId: item, txType: 'repay', amount: 1.7e308),
        throwsArgumentError,
      );
      expect((await service.getItem(item))!.current, -1.7e308);
      expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
    },
  );

  test(
    'adjust remains finite signed bookkeeping only without quantity mutation',
    () async {
      final (asset, item) = await fixture();
      final before = (await service.getItem(item))!;
      for (final amount in [-7.0, 0.0, 7.0]) {
        await service.recordChange(
          itemId: item,
          txType: 'adjust',
          amount: amount,
        );
        expect(await service.getItem(item), before);
      }
      final txs = await db.getTransactionsByAsset(asset, userId: 'A');
      expect(txs.map((t) => t.txAmount), unorderedEquals([-7.0, 0.0, 7.0]));
      expect(
        txs.every((t) => t.txDirection == 'in'),
        isTrue,
        reason: 'preserve historical zero-delta direction',
      );
      // Bookkeeping is not a quantity change or an overdraft operation.
      await service.updateItem(
        item,
        const AssetItemsCompanion(current: Value(-3)),
      );
      await service.recordChange(itemId: item, txType: 'adjust', amount: 0);
      expect((await service.getItem(item))!.current, -3);
      expect(await db.getTransactionsByAsset(asset, userId: 'A'), hasLength(4));
    },
  );

  test(
    'ledger repay uses type unit and balance committed at transaction boundary',
    () async {
      await db.close();
      final seam = _TransactionBoundaryDatabase();
      db = seam;
      service = AssetService(db, currentUserId: () async => owner);
      final (asset, item) = await fixture();
      var ran = false;
      seam.beforeTransaction = () async {
        await db.updateItem(
          item,
          const AssetItemsCompanion(
            itemType: Value('debt'),
            unit: Value('分'),
            current: Value(80),
          ),
          userId: 'A',
        );
        ran = true;
      };
      await service.recordChange(itemId: item, txType: 'repay', amount: 7);
      expect(ran, isTrue);
      expect(
        (await service.getItem(item))!.current,
        73,
        reason: 'fresh debt decreases, stale balance must not increase',
      );
      final tx = (await db.getTransactionsByAsset(asset, userId: 'A')).single;
      expect(tx.txDirection, 'out');
      expect(tx.txUnit, '分');
      expect(tx.balanceAfter, 73);
    },
  );

  test(
    'ledger overdraft validation uses transaction current not stale snapshot',
    () async {
      await db.close();
      final seam = _TransactionBoundaryDatabase();
      db = seam;
      service = AssetService(db, currentUserId: () async => owner);
      final (asset, item) = await fixture();
      await service.updateItem(
        item,
        const AssetItemsCompanion(current: Value(0)),
      );
      seam.beforeTransaction = () => db.updateItem(
        item,
        const AssetItemsCompanion(current: Value(20)),
        userId: 'A',
      );
      await service.recordChange(itemId: item, txType: 'consume', amount: 7);
      expect((await service.getItem(item))!.current, 13);
      final tx = (await db.getTransactionsByAsset(asset, userId: 'A')).single;
      expect(tx.txUnit, '次');
      expect(tx.balanceAfter, 13);
    },
  );

  test(
    'ledger owner is resolved inside transaction instead of stale account',
    () async {
      await db.close();
      final seam = _TransactionBoundaryDatabase();
      db = seam;
      service = AssetService(db, currentUserId: () async => owner);
      final (asset, item) = await fixture();
      seam.beforeTransaction = () async {
        owner = 'B';
      };
      await expectLater(
        service.recordChange(itemId: item, txType: 'consume', amount: 7),
        throwsA(isA<ExpiredBusinessIntent>()),
      );
      expect((await db.getItemById(item, userId: 'A'))!.current, 50);
      expect(await db.getTransactionsByAsset(asset, userId: 'A'), isEmpty);
    },
  );

  test('concurrent item deductions conserve current quantity', () async {
    final (_, item) = await fixture();
    await Future.wait([
      service.consumeItem(item, 7),
      service.consumeItem(item, 3),
    ]);
    expect((await service.getItem(item))!.current, 40);
  });
  test(
    'concurrent ledger changes conserve quantity and both records',
    () async {
      final (asset, item) = await fixture();
      await Future.wait([
        service.recordChange(itemId: item, txType: 'consume', amount: 7),
        service.recordChange(itemId: item, txType: 'consume', amount: 3),
      ]);
      expect((await service.getItem(item))!.current, 40);
      expect(await db.getTransactionsByAsset(asset, userId: 'A'), hasLength(2));
    },
  );
  test('ledger insertion failure rolls back item quantity', () async {
    final (_, item) = await fixture();
    await db.customStatement(
      "CREATE TRIGGER reject_test_ledger BEFORE INSERT ON transaction_ledger BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END",
    );
    await expectLater(
      service.recordChange(itemId: item, txType: 'consume', amount: 7),
      throwsA(anything),
    );
    expect((await service.getItem(item))!.current, 50);
  });
  test('owned item cannot be reassigned to a foreign user or parent', () async {
    final (_, item) = await fixture();
    owner = 'B';
    final b = await service.createStoredValueAsset(platformId: 1, name: 'B');
    owner = 'A';
    await expectLater(
      service.updateItem(item, const AssetItemsCompanion(userId: Value('B'))),
      throwsStateError,
    );
    await expectLater(
      service.updateItem(item, AssetItemsCompanion(assetId: Value(b))),
      throwsStateError,
    );
    expect((await service.getItem(item))!.userId, 'A');
  });
  test(
    'clear snapshots include writer committed at transaction boundary',
    () async {
      await db.close();
      final seam = _TransactionBoundaryDatabase();
      db = seam;
      service = AssetService(db, currentUserId: () async => owner);
      tags = TagService(db, currentUserId: () async => owner);
      final (original, _) = await fixture();
      owner = 'B';
      final (foreign, _) = await fixture();
      final foreignTag = await tags.createTag('B tag');
      await tags.assignTag(foreign, foreignTag);
      owner = 'A';
      var inserted = false;
      seam.beforeTransaction = () async {
        final lateAsset = await service.createPointsAsset(
          platformId: 1,
          name: 'late private',
          initialPoints: 8,
        );
        final lateTag = await tags.createTag('late A tag');
        // Isolate tag snapshot: its association belongs to a surviving B parent.
        await db
            .into(db.assetTag)
            .insert(
              AssetTagCompanion(assetId: Value(foreign), tagId: Value(lateTag)),
            );
        await db.insertTransaction(
          TransactionLedgerCompanion(
            assetId: Value(lateAsset),
            txType: const Value('adjust'),
            txDirection: const Value('in'),
            txAmount: const Value(0),
          ),
          userId: owner,
        );
        inserted = true;
      };
      await db.clearUserData('A');
      expect(inserted, isTrue);
      expect(await db.getAllAssets(userId: 'A'), isEmpty);
      expect(await db.select(db.assetPoints).get(), isEmpty);
      expect(await db.select(db.pointsBatch).get(), isEmpty);
      expect(await db.select(db.transactionLedger).get(), isEmpty);
      expect(await db.getAllTags(userId: 'A'), isEmpty);
      expect((await db.select(db.assetTag).get()).map((r) => r.tagId), [
        foreignTag,
      ]);
      expect(await db.getAssetById(original, userId: 'A'), isNull);
      expect(await db.getAssetById(foreign, userId: 'B'), isNotNull);
      expect(await db.getItemsByAsset(foreign, userId: 'B'), hasLength(1));
    },
  );

  test('clear removes private items and orphan rows with no parents', () async {
    final (_, item) = await fixture();
    await db.clearUserData('A');
    expect(await db.select(db.assetItems).get(), isEmpty);
    await db
        .into(db.assetItems)
        .insert(
          AssetItemsCompanion.insert(
            userId: 'A',
            assetId: 99999,
            itemType: 'balance',
            name: 'orphan',
          ),
        );
    await db.clearUserData('A');
    expect(await db.select(db.assetItems).get(), isEmpty);
    expect(await service.getItem(item), isNull);
  });
  test('foreign tag deletion rejected without removing associations', () async {
    final (asset, _) = await fixture();
    final tag = await tags.createTag('private tag');
    await tags.assignTag(asset, tag);
    owner = 'B';
    await expectLater(tags.deleteTag(tag), throwsStateError);
    owner = 'A';
    expect((await tags.getTagsForAsset(asset)).single.id, tag);
    await tags.deleteTag(tag);
    expect(await tags.listTags(), isEmpty);
  });
  test(
    'merchant names reject insert and rename collisions in service',
    () async {
      final id = await service.insertMerchant(
        MerchantsCompanion.insert(name: '唯一商户', category: 'other'),
      );
      await expectLater(
        service.insertMerchant(
          MerchantsCompanion.insert(name: '唯一商户', category: 'other'),
        ),
        throwsStateError,
      );
      final other = await service.insertMerchant(
        MerchantsCompanion.insert(name: '第二商户', category: 'other'),
      );
      final row = (await service.getAllMerchants()).firstWhere(
        (m) => m.id == other,
      );
      await expectLater(
        service.updateMerchant(
          row.toCompanion(false).copyWith(name: const Value('唯一商户')),
        ),
        throwsStateError,
      );
      expect(
        (await service.getAllMerchants()).firstWhere((m) => m.id == id).name,
        '唯一商户',
      );
    },
  );
  test(
    'merchant update deactivation isolates per-account without cross-account leak',
    () async {
      final (asset, _) = await fixture();
      final merchant = (await db.getAssetById(asset, userId: 'A'))!.platformId;
      final row = (await db.getMerchantById(merchant, 'A'))!;
      owner = 'B';
      for (final retained in [false, true]) {
        if (retained) await db.softDeleteAsset(asset, userId: 'A');
        final updated = await service.updateMerchant(
          row.toCompanion(false).copyWith(isActive: const Value(false)),
        );
        expect(updated, isFalse); // 0 行更新（B 看不到 A 的商户）
        expect((await db.getMerchantById(merchant, 'A'))!.isActive, isTrue);
      }
      final unused = await service.insertMerchant(
        MerchantsCompanion.insert(name: 'unused', category: 'other'),
      );
      final unusedRow = (await db.getMerchantById(unused, 'B'))!;
      expect(
        await service.updateMerchant(
          unusedRow.toCompanion(false).copyWith(isActive: const Value(false)),
        ),
        isTrue,
      );
      expect((await db.getMerchantById(unused, 'B'))!.isActive, isFalse);
    },
  );

  test(
    'shared merchant deletion blocks references owned by another account',
    () async {
      final (asset, _) = await fixture();
      final merchant = (await service.getAssetDetail(asset))!.asset.platformId;
      owner = 'B';
      // seed 商户（NULL）只读：B 软删除是无操作（不抛错，也不删除）。
      await service.softDeleteMerchant(merchant);
      expect(
        (await service.getAllMerchants()).any((m) => m.id == merchant),
        isTrue,
      );
    },
  );
}
