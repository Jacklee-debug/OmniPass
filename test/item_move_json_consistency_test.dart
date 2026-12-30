import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;

  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  Future<int> asset({String owner = 'A'}) => db.insertAsset(
    AssetBaseCompanion(
      userId: Value(owner),
      platformId: const Value(1),
      name: const Value('move fixture'),
      assetType: const Value('stored_value'),
    ),
  );

  Future<Map<String, dynamic>> snapshot() async => {
    for (final table in db.allTables)
      table.actualTableName:
          (await db
                  .customSelect(
                    'SELECT * FROM "${table.actualTableName}" ORDER BY rowid',
                  )
                  .get())
              .map((row) => row.data)
              .toList(),
  };

  test(
    'service rejects moving an item with ledger without changing JSON graph',
    () async {
      final source = await asset();
      final target = await asset();
      final item = await service.addItem(
        assetId: source,
        itemType: 'balance',
        name: 'tracked balance',
        current: 50,
      );
      await service.recordChange(itemId: item, txType: 'consume', amount: 7);
      final before = await snapshot();
      final exportedBefore = jsonDecode(await service.exportToJson()) as Map;

      await expectLater(
        service.updateItem(
          item,
          AssetItemsCompanion(
            assetId: Value(target),
            name: const Value('must not persist'),
            current: const Value(999),
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '已有流水的条目不可变更所属权益',
          ),
        ),
      );

      expect(await snapshot(), before);
      expect((await service.getItem(item))!.assetId, source);
      final ledger = await db.getTransactionsByAsset(source, userId: 'A');
      expect(ledger, hasLength(1));
      expect(ledger.single.assetId, source);
      expect(ledger.single.itemId, item);
      expect(await db.getTransactionsByAsset(target, userId: 'A'), isEmpty);
      final exportedAfter = jsonDecode(await service.exportToJson()) as Map;
      expect(exportedAfter['tables'], exportedBefore['tables']);
    },
  );

  test(
    'database rejects moving a legacy item with multiple ledger rows atomically',
    () async {
      final source = await asset();
      final target = await asset();
      // Legacy rows may predate durable provenance; rejection must not mark either parent.
      final item = await db
          .into(db.assetItems)
          .insert(
            AssetItemsCompanion.insert(
              userId: 'A',
              assetId: source,
              itemType: 'balance',
              name: 'legacy tracked item',
              current: const Value(50),
            ),
          );
      for (var n = 0; n < 2; n++) {
        await db.insertTransaction(
          TransactionLedgerCompanion(
            assetId: Value(source),
            itemId: Value(item),
            txType: const Value('adjust'),
            txDirection: const Value('in'),
            txAmount: const Value(0),
          ),
          userId: 'A',
        );
      }
      final before = await snapshot();
      await expectLater(
        db.updateItem(
          item,
          AssetItemsCompanion(assetId: Value(target)),
          userId: 'A',
        ),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            '已有流水的条目不可变更所属权益',
          ),
        ),
      );
      expect(await snapshot(), before);
      expect(
        await db.getTransactionsByAsset(source, userId: 'A'),
        hasLength(2),
      );
      expect(
        (jsonDecode(await service.exportToJson())
            as Map)['tables']['transaction_ledger'],
        hasLength(2),
      );
    },
  );

  for (final throughService in [true, false]) {
    final entry = throughService ? 'service' : 'database';
    test(
      '$entry moves an unlogged item and marks both parents authoritative',
      () async {
        final source = await asset();
        final target = await asset();
        final item = await db
            .into(db.assetItems)
            .insert(
              AssetItemsCompanion.insert(
                userId: 'A',
                assetId: source,
                itemType: 'balance',
                name: 'legacy unlogged item',
                current: const Value(43),
              ),
            );
        // Parent-only history must not block an item that has no linked history.
        await db.insertTransaction(
          TransactionLedgerCompanion(
            assetId: Value(source),
            txType: const Value('adjust'),
            txDirection: const Value('in'),
            txAmount: const Value(0),
          ),
          userId: 'A',
        );
        final original = (await service.getItem(item))!;
        for (final parent in [source, target]) {
          expect(
            (await db.getAssetById(parent, userId: 'A'))!.itemsAuthoritative,
            isFalse,
          );
        }
        final update = AssetItemsCompanion(assetId: Value(target));
        if (throughService) {
          await service.updateItem(item, update);
        } else {
          expect(await db.updateItem(item, update, userId: 'A'), 1);
        }
        expect(await service.getItem(item), original.copyWith(assetId: target));
        expect(await service.getItems(source), isEmpty);
        expect((await service.getItems(target)).single.id, item);
        for (final parent in [source, target]) {
          expect(
            (await db.getAssetById(parent, userId: 'A'))!.itemsAuthoritative,
            isTrue,
          );
        }
        final tables =
            (jsonDecode(await service.exportToJson()) as Map)['tables'] as Map;
        expect(tables['asset_items'].single['asset_id'], target);
        expect(tables['transaction_ledger'].single['asset_id'], source);
      },
    );
  }

  test(
    'ledger permits edits without moving including explicit unchanged assetId',
    () async {
      final source = await asset();
      final item = await service.addItem(
        assetId: source,
        itemType: 'balance',
        name: 'tracked',
        current: 50,
      );
      await service.recordChange(itemId: item, txType: 'consume', amount: 7);
      final ledger = await db.getTransactionsByAsset(source, userId: 'A');
      await service.updateItem(
        item,
        const AssetItemsCompanion(name: Value('renamed')),
      );
      await service.updateItem(
        item,
        AssetItemsCompanion(assetId: Value(source), current: const Value(42)),
      );
      expect((await service.getItem(item))!.assetId, source);
      expect((await service.getItem(item))!.name, 'renamed');
      expect((await service.getItem(item))!.current, 42);
      expect(await db.getTransactionsByAsset(source, userId: 'A'), ledger);
      await service.exportToJson();
    },
  );

  for (final withLedger in [false, true]) {
    test('foreign target remains rejected with ledger=$withLedger', () async {
      final source = await asset();
      final foreign = await asset(owner: 'B');
      final item = await service.addItem(
        assetId: source,
        itemType: 'balance',
        name: 'owned',
        current: 50,
      );
      if (withLedger) {
        await service.recordChange(itemId: item, txType: 'consume', amount: 7);
      }
      final before = await snapshot();
      final update = AssetItemsCompanion(assetId: Value(foreign));
      for (final operation in [
        () => service.updateItem(item, update),
        () => db.updateItem(item, update, userId: 'A'),
      ]) {
        await expectLater(
          operation(),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              '目标权益不属于当前账户',
            ),
          ),
        );
        expect(await snapshot(), before);
      }
      await service.exportToJson();
    });
  }

  test(
    'unlogged item cannot move to a missing or soft-deleted target',
    () async {
      final source = await asset();
      final deleted = await asset();
      await db.softDeleteAsset(deleted, userId: 'A');
      final item = await service.addItem(
        assetId: source,
        itemType: 'balance',
        name: 'owned',
        current: 50,
      );
      final before = await snapshot();
      for (final target in [deleted, deleted + 1000]) {
        await expectLater(
          service.updateItem(item, AssetItemsCompanion(assetId: Value(target))),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              '目标权益不属于当前账户',
            ),
          ),
        );
        expect(await snapshot(), before);
      }
      await service.exportToJson();
    },
  );
}
