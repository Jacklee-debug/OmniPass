import 'dart:convert';
import 'support/historical_transfer_fixture.dart';
import 'dart:io';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'support/temp_workspace.dart';

class _SnapshotService extends AssetService {
  _SnapshotService(super.db, this.snapshot)
    : super(currentUserId: () async => 'A');
  final List<AssetWithPlatform> snapshot;
  @override
  Future<List<AssetWithPlatform>> getAllAssetsWithPlatform() async => snapshot;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService service;
  setUp(() {
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => 'A');
  });
  tearDown(() => db.close());

  Future<int> clearedPoints() async {
    final id = await service.createPointsAsset(
      platformId: 1,
      name: 'cleared',
      initialPoints: 999,
      effectiveUntil: DateTime(2000),
    );
    final item = await service.addItem(
      assetId: id,
      itemType: 'points',
      name: 'fact',
      current: 80,
      expiresAt: DateTime(2090),
    );
    await service.recordChange(itemId: item, txType: 'redeem', amount: 10);
    await service.deleteItem(item);
    return id;
  }

  test('deleted last item has no parent or batch notification refs', () async {
    final id = await clearedPoints();
    expect(await NotificationService.collectRefs(service), isEmpty);
    expect(
      (await db.getAssetById(id, userId: 'A'))!.itemsAuthoritative,
      isTrue,
    );
  });
  test(
    'cleared typed points leave stale batches and parent unchanged on reads',
    () async {
      final id = await clearedPoints();
      final ext = (await db.getPointsExtension(id, userId: 'A'))!;
      final batches = (await db.getPointsBatches(
        ext.id,
        userId: 'A',
      )).map((b) => b.toJson()).toList();
      final parent = (await db.getAssetById(id, userId: 'A'))!.toJson();
      final extension = ext.toJson();
      final ledger = await service.getTransactions(id);
      expect((await service.getStatistics())['currentByTypeAndUnit'], isEmpty);
      await service.getPointsBatchesForAsset(id);
      expect((await db.getAssetById(id, userId: 'A'))!.toJson(), parent);
      expect(
        (await db.getPointsExtension(id, userId: 'A'))!.toJson(),
        extension,
      );
      expect(
        (await db.getPointsBatches(
          ext.id,
          userId: 'A',
        )).map((b) => b.toJson()).toList(),
        batches,
      );
      expect(ledger.single.itemId, isNull);
      expect(await service.getTransactions(id), ledger);
    },
  );

  test('updateAsset cannot downgrade cleared typed provenance', () async {
    final id = await clearedPoints();
    await db.updateAsset(
      AssetBaseCompanion(
        id: Value(id),
        itemsAuthoritative: const Value(false),
        name: const Value('edited'),
      ),
      userId: 'A',
    );
    final asset = (await db.getAssetById(id, userId: 'A'))!;
    expect(asset.name, 'edited');
    expect(asset.itemsAuthoritative, isTrue);
    expect((await service.getStatistics())['currentByTypeAndUnit'], isEmpty);
  });

  test(
    'cleared typed account stays empty after reopen and complete JSON transfer',
    () async {
      await db.close();
      final dir = await createTestDirectory('authoritative-reopen-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/test.db');
      db = AppDatabase.test(NativeDatabase(file));
      service = AssetService(db, currentUserId: () async => 'A');
      final id = await clearedPoints();
      await db.close();
      db = AppDatabase.test(NativeDatabase(file));
      service = AssetService(db, currentUserId: () async => 'A');
      expect(
        (await db.getAssetById(id, userId: 'A'))!.itemsAuthoritative,
        isTrue,
      );
      expect(await service.getItems(id), isEmpty);
      expect(
        (await service.getFactProjection(
          (await db.getAssetById(id, userId: 'A'))!,
        )).effectiveUntil,
        isNull,
      );
      final exported = await service.exportToJson();
      final doc = jsonDecode(exported) as Map<String, dynamic>;
      expect(doc['tables']['asset_base'].single['items_authoritative'], 1);
      expect(doc['tables']['asset_items'], isEmpty);
      expect(exported, isNot(contains('password_hash')));
      expect(exported, isNot(contains('wrapped_unlock_key')));
      final importedService = AssetService(db, currentUserId: () async => 'B');
      expect(await importedService.importFromJson(exported), 1);
      final imported = (await db.getAllAssets(userId: 'B')).single;
      expect(imported.itemsAuthoritative, isTrue);
      expect(await importedService.getItems(imported.id), isEmpty);
      expect(
        (await importedService.getStatistics())['currentByTypeAndUnit'],
        isEmpty,
      );
      expect(await NotificationService.collectRefs(importedService), isEmpty);
      expect(await importedService.getExpiredAssets(), isEmpty);
      expect(await importedService.getDormantAssets(), isEmpty);
    },
  );

  test(
    'schema12 JSON accepts real items but leaves historical empty provenance unknown',
    () async {
      final typed = await service.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
        initialBalance: 999,
      );
      await service.addItem(
        assetId: typed,
        itemType: 'balance',
        name: 'zero',
        unit: '元',
        current: 0,
      );
      await service.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
        initialBalance: 123,
      );
      final doc =
          jsonDecode(await service.exportToJson()) as Map<String, dynamic>;
      useHistoricalTransferSchema(doc, 12);
      final target = AssetService(db, currentUserId: () async => 'B');
      expect(await target.importFromJson(jsonEncode(doc)), 2);
      final assets = await db.getAllAssets(userId: 'B');
      expect(assets.first.itemsAuthoritative, isTrue);
      expect((await target.getItems(assets.first.id)).single.current, 0);
      expect(assets.last.itemsAuthoritative, isFalse);
      expect((await target.getStatistics())['currentByTypeAndUnit'], {
        'balance': {'元': 123.0},
      });
    },
  );

  test(
    'moving the last item marks both parents and deletion preserves both',
    () async {
      final source = await service.createStoredValueAsset(
        platformId: 1,
        name: 'source',
        initialBalance: 999,
      );
      final target = await service.createStoredValueAsset(
        platformId: 1,
        name: 'target',
        initialBalance: 888,
      );
      // Simulate a surviving old child with no persisted provenance yet.
      final item = await db
          .into(db.assetItems)
          .insert(
            AssetItemsCompanion.insert(
              userId: 'A',
              assetId: source,
              itemType: 'balance',
              name: 'old child',
              current: const Value(0),
            ),
          );
      await db.updateItem(
        item,
        AssetItemsCompanion(assetId: Value(target)),
        userId: 'A',
      );
      expect(
        (await db.getAssetById(source, userId: 'A'))!.itemsAuthoritative,
        isTrue,
      );
      expect(
        (await db.getAssetById(target, userId: 'A'))!.itemsAuthoritative,
        isTrue,
      );
      await db.deleteItem(item, userId: 'A');
      expect((await service.getStatistics())['currentByTypeAndUnit'], isEmpty);
    },
  );

  test(
    'v12 migration marks only surviving owner-matched items without guessing empty rows',
    () async {
      await db.close();
      final dir = await createTestDirectory('authoritative-v12-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/test.db');
      db = AppDatabase.test(NativeDatabase(file));
      service = AssetService(db, currentUserId: () async => 'A');
      final valid = await service.createPointsAsset(
        platformId: 1,
        name: 'valid zero',
        initialPoints: 999,
      );
      final zero = await service.addItem(
        assetId: valid,
        itemType: 'points',
        name: 'intentional zero',
        baseline: 0,
        current: 0,
      );
      final deleted = await clearedPoints();
      final legacy = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 123,
      );
      final mismatch = await service.createPointsAsset(
        platformId: 1,
        name: 'mismatch',
        initialPoints: 456,
      );
      await db
          .into(db.assetItems)
          .insert(
            AssetItemsCompanion.insert(
              userId: 'B',
              assetId: mismatch,
              itemType: 'points',
              name: 'foreign child',
              current: const Value(50),
            ),
          );
      final parents = (await db.getAllAssets(
        userId: 'A',
      )).map((a) => a.toJson()..remove('itemsAuthoritative')).toList();
      final items = (await db.select(db.assetItems).get())
          .map((i) => i.toJson())
          .toList();
      await db.close();
      final raw = sqlite.sqlite3.open(file.path);
      raw.execute('ALTER TABLE asset_base DROP COLUMN items_authoritative');
      raw.execute('DROP TABLE points_reconciliation_operations');
      raw.execute('PRAGMA user_version = 12');
      expect(
        raw.select('PRAGMA table_info(asset_base)').map((r) => r['name']),
        isNot(contains('items_authoritative')),
      );
      raw.close();
      db = AppDatabase.test(NativeDatabase(file));
      service = AssetService(db, currentUserId: () async => 'A');
      expect(
        (await db.getAssetById(valid, userId: 'A'))!.itemsAuthoritative,
        isTrue,
      );
      for (final id in [deleted, legacy, mismatch]) {
        expect(
          (await db.getAssetById(id, userId: 'A'))!.itemsAuthoritative,
          isFalse,
          reason:
              'historical empty/mismatched children cannot prove typed provenance',
        );
      }
      expect(
        (await db.getAllAssets(
          userId: 'A',
        )).map((a) => a.toJson()..remove('itemsAuthoritative')).toList(),
        parents,
      );
      expect(
        (await db.select(db.assetItems).get()).map((i) => i.toJson()).toList(),
        items,
      );
      expect((await db.getItemById(zero, userId: 'A'))!.current, 0);
      expect(
        (await service.getFactProjection(
          (await db.getAssetById(legacy, userId: 'A'))!,
        )).currentByTypeAndUnit,
        {
          'points': {'积分': 123.0},
        },
      );
      expect(
        (await db.customSelect('PRAGMA user_version').getSingle()).read<int>(
          'user_version',
        ),
        AppDatabase.schemaVersionValue,
      );
    },
  );

  test(
    'fact projection refreshes persisted provenance from a stale parent snapshot',
    () async {
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'stale',
        initialBalance: 999,
        effectiveUntil: DateTime(2000),
      );
      final stale = (await db.getAssetById(id, userId: 'A'))!;
      final child = await service.addItem(
        assetId: id,
        itemType: 'balance',
        name: 'fact',
      );
      await service.deleteItem(child);
      final facts = await service.getFactProjection(stale);
      expect(facts.currentByTypeAndUnit, isEmpty);
      expect(facts.effectiveUntil, isNull);
      expect(facts.asset.itemsAuthoritative, isTrue);
    },
  );

  for (final consumer in ['notifications', 'dormant']) {
    test(
      '$consumer refreshes stale parent list after last item deletion',
      () async {
        final id = await service.createStoredValueAsset(
          platformId: 1,
          name: 'stale',
          initialBalance: 999,
          effectiveUntil: DateTime(2000),
        );
        await db.updateAsset(
          AssetBaseCompanion(id: Value(id), acquiredAt: Value(DateTime(2000))),
          userId: 'A',
        );
        final stale = _SnapshotService(
          db,
          await service.getAllAssetsWithPlatform(),
        );
        final child = await service.addItem(
          assetId: id,
          itemType: 'balance',
          name: 'fact',
        );
        await service.deleteItem(child);
        if (consumer == 'notifications') {
          expect(await NotificationService.collectRefs(stale), isEmpty);
        } else {
          expect(await stale.getDormantAssets(), isEmpty);
        }
      },
    );
  }

  for (final operation in ['earn', 'redeem', 'recharge', 'consume', 'expire']) {
    test(
      'legacy $operation rejects a cleared typed account without writes',
      () async {
        final id = await clearedPoints();
        final ext = (await db.getPointsExtension(id, userId: 'A'))!;
        final before = (await db.getAssetById(id, userId: 'A'))!.toJson();
        final batches = await db.getPointsBatches(ext.id, userId: 'A');
        final ledger = await service.getTransactions(id);
        final action = switch (operation) {
          'earn' => service.earnPoints(id, 1),
          'redeem' => service.redeemPoints(id, 1),
          'recharge' => service.recharge(id, 1),
          'consume' => service.consume(id, 1),
          _ => service.markBatchExpired(id, batches.single.id),
        };
        await expectLater(action, throwsStateError);
        expect((await db.getAssetById(id, userId: 'A'))!.toJson(), before);
        expect(await db.getPointsBatches(ext.id, userId: 'A'), batches);
        expect(ledger.single.itemId, isNull);
        expect(await service.getTransactions(id), ledger);
      },
    );
  }
}
