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
  String? currentUser;

  setUp(() {
    currentUser = 'owner-a';
    db = AppDatabase.test(NativeDatabase.memory());
    service = AssetService(db, currentUserId: () async => currentUser);
  });
  tearDown(() => db.close());

  Future<int> asset(String owner, {String type = 'other'}) => db.insertAsset(
    AssetBaseCompanion(
      userId: Value(owner),
      platformId: const Value(1),
      name: Value('$owner asset'),
      assetType: Value(type),
      remainingValue: const Value(999),
    ),
  );

  Future<Map<String, dynamic>> databaseSnapshot(AppDatabase database) async {
    final snapshot = <String, dynamic>{};
    for (final table in database.allTables) {
      final rows = await database
          .customSelect(
            'SELECT * FROM "${table.actualTableName}" ORDER BY rowid',
          )
          .get();
      snapshot[table.actualTableName] = rows.map((row) => row.data).toList();
    }
    return snapshot;
  }

  Map<String, dynamic> canonicalGraph(Map<String, dynamic> document) {
    final tables = (document['tables'] as Map).map(
      (key, value) => MapEntry(
        key as String,
        (value as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList(),
      ),
    );
    final ids = <String, Map<int, int>>{
      for (final table in tables.entries)
        table.key: {
          for (var i = 0; i < table.value.length; i++)
            if (table.value[i].containsKey('id'))
              table.value[i]['id'] as int: i + 1,
        },
    };
    const links = {
      'platform_category_id': 'platform_category',
      'platform_id': 'merchants',
      'asset_id': 'asset_base',
      'item_id': 'asset_items',
      'asset_points_id': 'asset_points',
      'tag_id': 'tag',
      'replaced_by': 'asset_base',
    };
    for (final table in tables.entries) {
      for (final row in table.value) {
        if (row.containsKey('id')) row['id'] = ids[table.key]![row['id']];
        for (final link in links.entries) {
          if (row[link.key] != null) {
            row[link.key] = ids[link.value]![row[link.key]];
          }
        }
      }
    }
    return tables;
  }

  test(
    'complete roundtrip remaps the graph and conserves current quantities',
    () async {
      final points = await asset('owner-a', type: 'points');
      final stored = await asset('owner-a', type: 'stored_value');
      final subscription = await asset('owner-a', type: 'subscription');
      final item = await service.addItem(
        assetId: points,
        itemType: 'points',
        name: 'point balance',
        baseline: 120,
        current: 73.5,
        expiresAt: DateTime.utc(2027, 3),
        startAt: DateTime.utc(2025, 2),
        autoRenew: true,
        renewCycle: 'yearly',
        billingDay: 2,
        dueDay: 17,
        scene: 'travel',
        variety: '里程卡',
      );
      await db.updateItem(
        item,
        const AssetItemsCompanion(total: Value(999), used: Value(500)),
        userId: 'owner-a',
      );
      final extension = await db.insertPointsExtension(
        AssetPointsCompanion(
          assetId: Value(points),
          totalEarned: const Value(180),
          totalConsumed: const Value(20),
          totalExpired: const Value(10),
          exchangeRate: const Value(0.125),
          rollingMonths: const Value(12),
          clearRule: const Value('rolling'),
          currentLevel: const Value('gold'),
        ),
        userId: currentUser,
      );
      await db.insertPointsBatch(
        PointsBatchCompanion(
          assetPointsId: Value(extension),
          originalAmount: const Value(100),
          remainingAmount: const Value(73.5),
          source: const Value('earning'),
          expiresAt: Value(DateTime.utc(2027, 3)),
        ),
        userId: currentUser,
      );
      await db.insertPointsBatch(
        PointsBatchCompanion(
          assetPointsId: Value(extension),
          originalAmount: const Value(10),
          remainingAmount: const Value(10),
          status: const Value('expired'),
          expiresAt: Value(DateTime.utc(2023, 3)),
        ),
        userId: currentUser,
      );
      await db.insertStoredValueExtension(
        AssetStoredValueCompanion(
          assetId: Value(stored),
          totalRecharged: const Value(900),
          totalSpent: const Value(200),
          totalRefunded: const Value(10),
          discountRate: const Value(0.8),
          cardSerial: const Value('serial'),
          replacedBy: Value(subscription),
          usableStores: const Value('all'),
        ),
        userId: currentUser,
      );
      await db.insertSubscriptionExtension(
        AssetSubscriptionCompanion(
          assetId: Value(subscription),
          planName: const Value('premium'),
          planFeatures: const Value('["feature"]'),
          billingCycle: const Value('yearly'),
          originalPrice: const Value(120),
          actualPrice: const Value(100),
          renewPrice: const Value(110),
          renewPaymentMethod: const Value('wallet'),
          currentPeriodStart: Value(DateTime.utc(2026, 1)),
          currentPeriodEnd: Value(DateTime.utc(2027, 1)),
          nextRenewDate: Value(DateTime.utc(2027, 1)),
          autoRenew: const Value(true),
          quotaTotal: const Value(50),
          quotaUsed: const Value(10),
          totalPaidPeriods: const Value(4),
          totalPaidAmount: const Value(400),
        ),
        userId: currentUser,
      );
      final tag = await db.insertTag(
        const TagCompanion(
          name: Value('旅行'),
          color: Value('#123456'),
          sortOrder: Value(7),
        ),
        userId: 'owner-a',
      );
      await db.assignTag(points, tag, userId: 'owner-a');
      await db.insertTag(
        const TagCompanion(name: Value('unused tag')),
        userId: 'owner-a',
      );
      await db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(points),
          itemId: Value(item),
          txType: const Value('redeem'),
          txDirection: const Value('out'),
          txAmount: const Value(26.5),
          balanceAfter: const Value(73.5),
          txUnit: const Value('分'),
          remark: const Value('full history'),
          paymentMethod: const Value('wallet'),
          externalRef: const Value('ref-1'),
          txTime: Value(DateTime.utc(2026, 4)),
        ),
        userId: currentUser,
      );
      await db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(stored),
          txType: const Value('refund'),
          txDirection: const Value('in'),
          txAmount: const Value(10),
        ),
        userId: currentUser,
      );
      final encoded = await service.exportToJson();
      final original = jsonDecode(encoded) as Map<String, dynamic>;
      currentUser = 'owner-b';
      expect(await service.importFromJson(encoded), 3);
      final imported =
          jsonDecode(await service.exportToJson()) as Map<String, dynamic>;
      expect(canonicalGraph(imported), canonicalGraph(original));
      final items = await db
          .customSelect("SELECT * FROM asset_items WHERE user_id = 'owner-b'")
          .get();
      expect(items.single.data['current'], 73.5);
      expect(
        items.single.data['total'],
        999,
        reason: 'frozen fields are not a source of truth',
      );
      final a = await db.getAllAssets(userId: 'owner-a');
      final b = await db.getAllAssets(userId: 'owner-b');
      expect(
        a
            .map((row) => row.id)
            .toSet()
            .intersection(b.map((row) => row.id).toSet()),
        isEmpty,
      );
      expect(a, hasLength(3));
      expect(await db.getAllTags(userId: 'owner-b'), hasLength(2));
    },
  );

  test(
    'strict validation rejects malformed fields and relationships without writes',
    () async {
      final a = await asset('owner-a');
      final b = await asset('owner-a');
      final item = await service.addItem(
        assetId: a,
        itemType: 'balance',
        name: 'balance',
        current: 42,
      );
      await db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(a),
          itemId: Value(item),
          txType: const Value('consume'),
          txDirection: const Value('out'),
          txAmount: const Value(1),
        ),
        userId: currentUser,
      );
      final original = await service.exportToJson();
      final before = await databaseSnapshot(db);
      final mutations = <String, void Function(Map<String, dynamic>)>{
        'missing current': (d) =>
            d['tables']['asset_items'][0].remove('current'),
        'string quantity': (d) =>
            d['tables']['asset_items'][0]['current'] = '42',
        'negative points': (d) {
          d['tables']['asset_items'][0]['item_type'] = 'points';
          d['tables']['asset_items'][0]['current'] = -1;
        },
        'negative points baseline': (d) {
          d['tables']['asset_items'][0]['item_type'] = 'points';
          d['tables']['asset_items'][0]['baseline'] = -1;
        },
        'floating id': (d) => d['tables']['asset_items'][0]['id'] = 1.5,
        'duplicate id': (d) => d['tables']['asset_items'].add(
          Map.of(d['tables']['asset_items'][0]),
        ),
        'forged owner': (d) =>
            d['tables']['asset_items'][0]['user_id'] = 'owner-b',
        'password field': (d) =>
            d['tables']['asset_base'][0]['password_hash'] = 'not-importable',
        'unknown root key': (d) => d['device_links'] = [],
        'sql key': (d) =>
            d['tables']['asset_base'][0]['"name") VALUES ("injection"); --'] =
                'x',
        'invalid boolean': (d) =>
            d['tables']['asset_items'][0]['auto_renew'] = 2,
        'invalid date': (d) =>
            d['tables']['asset_items'][0]['start_at'] = 9000000000000001,
        'invalid billing day': (d) =>
            d['tables']['asset_items'][0]['billing_day'] = 32,
        'invalid cycle': (d) =>
            d['tables']['asset_items'][0]['renew_cycle'] = 'often',
        'invalid item type': (d) =>
            d['tables']['asset_items'][0]['item_type'] = 'arbitrary',
        'cross asset ledger': (d) =>
            d['tables']['transaction_ledger'][0]['asset_id'] = b,
        'outside file asset': (d) =>
            d['tables']['asset_items'][0]['asset_id'] = 999,
        'unsupported format version': (d) => d['version'] = 99,
        'floating format version': (d) => d['version'] = 1.0,
        'floating schema': (d) =>
            d['schemaVersion'] = db.schemaVersion.toDouble(),
        'unsupported schema': (d) => d['schemaVersion'] = 99,
        'missing table': (d) => d['tables'].remove('asset_items'),
        'device secret table': (d) => d['tables']['device_links'] = [],
      };
      for (final mutation in mutations.entries) {
        final decoded = jsonDecode(original) as Map<String, dynamic>;
        mutation.value(decoded);
        await expectLater(
          service.importFromJson(jsonEncode(decoded)),
          throwsFormatException,
          reason: mutation.key,
        );
        expect(
          await databaseSnapshot(db),
          before,
          reason: '${mutation.key}: no partial writes',
        );
      }
    },
  );

  test('export refuses a ledger referencing another account item', () async {
    final a = await asset('owner-a');
    final b = await asset('owner-b');
    final foreignItem = await db.insertItem(
      AssetItemsCompanion.insert(
        userId: 'owner-b',
        assetId: b,
        itemType: 'balance',
        name: 'private',
        current: const Value(56),
      ),
    );
    await db
        .into(db.transactionLedger)
        .insert(
          TransactionLedgerCompanion(
            assetId: Value(a),
            itemId: Value(foreignItem),
            txType: const Value('adjust'),
            txDirection: const Value('in'),
            txAmount: const Value(0),
          ),
        );
    await expectLater(service.exportToJson(), throwsFormatException);
  });

  test(
    'CSV summary shows real item current and does not fabricate imported items',
    () async {
      final id = await asset('owner-a');
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: '按摩,"体验"\n券',
        unit: '次',
        baseline: 20,
        current: 7,
      );
      final csv = await service.exportToCsv();
      expect(csv, contains('条目摘要（有损）'));
      expect(csv, contains('当前 7.0 次'));
      currentUser = 'owner-b';
      expect(await service.importFromCsv(csv), 1);
      expect(
        await db
            .customSelect("SELECT * FROM asset_items WHERE user_id = 'owner-b'")
            .get(),
        isEmpty,
      );
    },
  );

  test(
    'account isolation scopes parent, child and tags on both sides',
    () async {
      final a = await asset('owner-a');
      final b = await asset('owner-b');
      await service.addItem(
        assetId: a,
        itemType: 'balance',
        name: 'a balance',
        current: 42,
      );
      // Corrupt owner/parent combinations must never broaden the export scope.
      await db
          .into(db.assetItems)
          .insert(
            AssetItemsCompanion.insert(
              userId: 'owner-b',
              assetId: a,
              itemType: 'balance',
              name: 'b on a',
            ),
          );
      await db
          .into(db.assetItems)
          .insert(
            AssetItemsCompanion.insert(
              userId: 'owner-a',
              assetId: b,
              itemType: 'balance',
              name: 'a on b',
            ),
          );
      final btag = await db.insertTag(
        const TagCompanion(name: Value('b private tag')),
        userId: 'owner-b',
      );
      await db.customStatement(
        'INSERT INTO asset_tag (asset_id, tag_id) VALUES (?, ?)',
        [a, btag],
      );
      await db.insertDeviceLink(
        DeviceLinksCompanion.insert(
          id: 'fixture-device',
          deviceName: 'fixture',
          devicePubkey: 'fixture-public',
          wrappedUnlockKey: 'fixture-wrapped',
          tokenHash: 'fixture-token-hash',
        ),
      );
      final encoded = await service.exportToJson();
      final doc = jsonDecode(encoded);
      expect(doc['tables']['asset_base'], hasLength(1));
      expect(doc['tables']['asset_items'], hasLength(1));
      expect(doc['tables']['tag'], isEmpty);
      expect(doc['tables']['asset_tag'], isEmpty);
      expect(encoded, isNot(contains('fixture-token-hash')));
      expect(encoded, isNot(contains('b private tag')));
      final bBefore = (await db.getAllAssets(
        userId: 'owner-b',
      )).map((row) => row.toJson()).toList();
      currentUser = 'owner-c';
      expect(await service.importFromJson(encoded), 1);
      expect(
        (await db.getAllAssets(
          userId: 'owner-b',
        )).map((row) => row.toJson()).toList(),
        bBefore,
      );
      expect(
        await db
            .customSelect("SELECT * FROM asset_items WHERE user_id = 'owner-c'")
            .get(),
        hasLength(1),
      );
      expect(await db.getAllDeviceLinks(), hasLength(1));
    },
  );

  test(
    'late database error rolls back dictionaries, assets, items, tags and ledger',
    () async {
      final a = await asset('owner-a');
      await service.addItem(
        assetId: a,
        itemType: 'balance',
        name: 'a',
        current: 6,
      );
      final tagId = await db.insertTag(
        const TagCompanion(name: Value('a tag')),
        userId: 'owner-a',
      );
      await db.assignTag(a, tagId, userId: 'owner-a');
      await db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(a),
          txType: const Value('adjust'),
          txDirection: const Value('in'),
          txAmount: const Value(0),
          remark: const Value('abort import'),
        ),
        userId: currentUser,
      );
      final encoded = await service.exportToJson();
      await db.customStatement(
        "CREATE TRIGGER reject_import BEFORE INSERT ON asset_tag BEGIN SELECT RAISE(ABORT, 'test import failure'); END",
      );
      currentUser = 'owner-b';
      final before = await databaseSnapshot(db);
      await expectLater(
        service.importFromJson(encoded),
        throwsA(isA<Exception>()),
      );
      expect(await databaseSnapshot(db), before);
      await db.customStatement('DROP TRIGGER reject_import');
      expect(
        await service.importFromJson(encoded),
        1,
        reason: 'rollback leaves the importer reusable',
      );
    },
  );

  test('account switch before commit rolls back the complete import', () async {
    await asset('owner-a');
    final encoded = await service.exportToJson();
    final before = await databaseSnapshot(db);
    var reads = 0;
    final switching = AssetService(
      db,
      currentUserId: () async => ++reads == 1 ? 'owner-b' : 'owner-c',
    );
    await expectLater(switching.importFromJson(encoded), throwsStateError);
    expect(await databaseSnapshot(db), before);
  });

  test(
    'signed debt, null baseline and all item types preserve current without ledger replay',
    () async {
      final a = await asset('owner-a');
      for (final type in [
        'balance',
        'times',
        'points',
        'miles',
        'service',
        'credit',
        'debt',
        'membership',
      ]) {
        await service.addItem(
          assetId: a,
          itemType: type,
          name: type,
          baseline: null,
          current: type == 'debt' ? -2 : 8,
        );
      }
      final encoded = await service.exportToJson();
      currentUser = 'owner-b';
      await service.importFromJson(encoded);
      final imported = await db
          .customSelect(
            "SELECT * FROM asset_items WHERE user_id = 'owner-b' ORDER BY id",
          )
          .get();
      expect(imported.map((row) => row.data['current']).toList(), [
        8,
        8,
        8,
        8,
        8,
        8,
        -2,
        8,
      ]);
      expect(imported.every((row) => row.data['baseline'] == null), isTrue);
      expect(
        await db.customSelect('SELECT * FROM transaction_ledger').get(),
        isEmpty,
      );
    },
  );

  test(
    'legacy JSON is explicitly rejected as lossy, with no fabricated items',
    () async {
      final before = await databaseSnapshot(db);
      await expectLater(
        service.importFromJson('[{"name":"legacy","balance":20}]'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'warning',
            contains('有损摘要'),
          ),
        ),
      );
      expect(await databaseSnapshot(db), before);
    },
  );

  test('logged-out access is denied for complete JSON', () async {
    final encoded = await service.exportToJson();
    currentUser = null;
    await expectLater(service.exportToJson(), throwsStateError);
    await expectLater(service.importFromJson(encoded), throwsStateError);
  });

  test('overflowing JSON numbers are rejected before writing', () async {
    final a = await asset('owner-a');
    await service.addItem(
      assetId: a,
      itemType: 'balance',
      name: 'a',
      current: 42,
    );
    final encoded = (await service.exportToJson()).replaceFirst(
      '"current":42.0',
      '"current":1e999',
    );
    final before = await databaseSnapshot(db);
    await expectLater(service.importFromJson(encoded), throwsFormatException);
    expect(await databaseSnapshot(db), before);
  });

  test(
    'deleted assets and historical ledger remain complete during transfer',
    () async {
      final id = await asset('owner-a');
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: 'history item',
        current: 3,
      );
      await db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(id),
          txType: const Value('consume'),
          txDirection: const Value('out'),
          txAmount: const Value(2),
        ),
        userId: currentUser,
      );
      await service.deleteAsset(id);
      final encoded = await service.exportToJson();
      final original = jsonDecode(encoded) as Map<String, dynamic>;
      expect(original['tables']['asset_base'][0]['is_deleted'], 1);
      currentUser = 'owner-b';
      expect(await service.importFromJson(encoded), 1);
      expect(await db.getAllAssets(userId: 'owner-b'), isEmpty);
      expect(
        canonicalGraph(jsonDecode(await service.exportToJson())),
        canonicalGraph(original),
      );
    },
  );

  test(
    'versioned export includes actual item fields, not legacy summary',
    () async {
      final id = await asset('owner-a');
      await service.addItem(
        assetId: id,
        itemType: 'times',
        name: '次数',
        unit: '次',
        baseline: 20,
        current: 7,
        billingDay: 3,
        dueDay: 24,
        startAt: DateTime.utc(2025, 1),
        expiresAt: DateTime.utc(2027, 2),
        renewCycle: 'monthly',
        autoRenew: true,
        scene: 'health',
        variety: '健身',
      );
      final content = jsonDecode(await service.exportToJson());
      expect(content, isA<Map<String, dynamic>>());
      expect(content['format'], 'omnipass-assets');
      expect(content['version'], 2);
      expect(content['schemaVersion'], db.schemaVersion);
      final tables = content['tables'] as Map<String, dynamic>;
      final item = (tables['asset_items'] as List).single as Map;
      expect(item['current'], 7);
      expect(item['baseline'], 20);
      expect(item['billing_day'], 3);
      expect(item['due_day'], 24);
      expect(item['renew_cycle'], 'monthly');
      expect(item['auto_renew'], 1);
      expect(
        item['start_at'],
        DateTime.utc(2025, 1).millisecondsSinceEpoch ~/ 1000,
      );
      expect(
        item['expires_at'],
        DateTime.utc(2027, 2).millisecondsSinceEpoch ~/ 1000,
      );
      expect(item.containsKey('user_id'), isFalse);
      expect(tables.containsKey('users'), isFalse);
      expect(tables.containsKey('device_links'), isFalse);
      expect((tables['asset_base'] as List).single['remaining_value'], 999);
    },
  );
}
