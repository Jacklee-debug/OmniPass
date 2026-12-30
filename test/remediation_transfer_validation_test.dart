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

  test(
    'DATA07 strict malformed graph rejection preserves every table',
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
}
