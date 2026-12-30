import 'dart:convert';
import 'support/historical_transfer_fixture.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;

String canonical(Object? value) {
  Object? sorted(Object? v) {
    if (v is Map) {
      final keys = v.keys.cast<String>().toList()..sort();
      return {for (final k in keys) k: sorted(v[k])};
    }
    if (v is List) return v.map(sorted).toList();
    return v;
  }

  return jsonEncode(sorted(value));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AssetService a, b;
  late Map<String, dynamic> doc;
  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    a = AssetService(db, currentUserId: () async => 'A');
    b = AssetService(db, currentUserId: () async => 'B');
    // Force snapshot IDs away from local archive remapping identities.
    await a.createPointsAsset(platformId: 1, name: 'padding');
    final id = await a.createPointsAsset(
      platformId: 1,
      name: 'source',
      initialPoints: 100,
    );
    await a.addItem(
      assetId: id,
      itemType: 'balance',
      name: 'other',
      current: 9,
    );
    final item = await a.addItem(assetId: id, itemType: 'points', unit: '分', name: 'zero');
    final p = (await a.previewPointsReconciliation(id))!;
    await a.applyPointsReconciliation(
      PointsReconciliationPlan(
        operationId: 'archive',
        preview: p,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      ),
      confirmed: true,
    );
    doc = jsonDecode(await a.exportToJson());
    // Keep the legacy v1 reader scenarios on a real owner-bound storage
    // fixture, not the now-ownerless default export. Copy only archive JSON
    // from the exact SQL operation; the outer transfer remains owner-free.
    doc['version'] = 1;
    final stored =
        (await db
                .customSelect(
                  "SELECT * FROM points_reconciliation_operations WHERE user_id='A' AND operation_id='archive'",
                )
                .get())
            .single
            .data;
    final archive = doc['tables']['points_reconciliation_operations'][0];
    for (final field in ['evidence_json', 'plan_json', 'result_json']) {
      archive[field] = stored[field];
    }
  });
  tearDown(() => db.close());
  test(
    'schema13 older full JSON without operations remains compatible',
    () async {
      useHistoricalTransferSchema(doc, 13);
      expect(await b.importFromJson(jsonEncode(doc)), 2);
      expect(
        await db
            .customSelect(
              "SELECT id FROM points_reconciliation_operations WHERE user_id='B'",
            )
            .get(),
        isEmpty,
      );
    },
  );
  test('old schema forbids newer operation extension', () async {
    doc['schemaVersion'] = 13;
    final before = await allRows(db);
    await expectLater(b.importFromJson(jsonEncode(doc)), throwsFormatException);
    expect(await allRows(db), before);
  });
  test(
    'archive ID namespace remaps independently of deleted live items',
    () async {
      final record = doc['tables']['points_reconciliation_operations'][0];
      final old = jsonDecode(record['evidence_json']);
      expect(old['parent'][0]['id'], isNot(1));
      await b.importFromJson(jsonEncode(doc));
      final r =
          (await db
                  .customSelect(
                    "SELECT * FROM points_reconciliation_operations WHERE user_id='B' AND operation_id='archive'",
                  )
                  .get())
              .single
              .data;
      final e = jsonDecode(r['evidence_json']);
      final p = jsonDecode(r['plan_json']);
      expect(e['owner'], 'B');
      expect(e['parent'][0]['id'], 1);
      expect(p['assetId'], 1);
      final points = (e['items'] as List).singleWhere(
        (i) => i['item_type'] == 'points',
      );
      expect(p['changes'][0]['itemId'], points['id']);
      expect(p['digest'], sha256.convert(utf8.encode(canonical(e))).toString());
    },
  );
  test(
    'v2 archive omits source owner and rebinds digest to target account',
    () async {
      final v2 = jsonDecode(jsonEncode(doc)) as Map<String, dynamic>;
      v2['version'] = 2;
      final record = v2['tables']['points_reconciliation_operations'][0];
      final evidence =
          jsonDecode(record['evidence_json']) as Map<String, dynamic>;
      evidence.remove('owner');
      record['evidence_json'] = canonical(evidence);
      final plan = jsonDecode(record['plan_json']) as Map<String, dynamic>;
      plan['digest'] = sha256
          .convert(utf8.encode(canonical(evidence)))
          .toString();
      record['plan_json'] = canonical(plan);

      expect(await b.importFromJson(jsonEncode(v2)), 2);
      final imported =
          (await db
                  .customSelect(
                    "SELECT * FROM points_reconciliation_operations WHERE user_id='B' AND operation_id='archive'",
                  )
                  .get())
              .single
              .data;
      final rebound = jsonDecode(imported['evidence_json']);
      final reboundPlan = jsonDecode(imported['plan_json']);
      expect(rebound['owner'], 'B');
      expect(
        reboundPlan['digest'],
        sha256.convert(utf8.encode(canonical(rebound))).toString(),
      );
    },
  );
  Map<String, dynamic> portableArchive() {
    doc['version'] = 2;
    final row =
        doc['tables']['points_reconciliation_operations'][0]
            as Map<String, dynamic>;
    final evidence = jsonDecode(row['evidence_json']);
    evidence.remove('owner');
    row['evidence_json'] = canonical(evidence);
    final plan = jsonDecode(row['plan_json']);
    plan['digest'] = sha256
        .convert(utf8.encode(canonical(evidence)))
        .toString();
    row['plan_json'] = canonical(plan);
    return row;
  }

  for (final kind in ['missing', 'null', 'numeric', 'wrong']) {
    test(
      'v2 $kind digest rejects without changing any table or sequence',
      () async {
        final row = portableArchive();
        final plan = jsonDecode(row['plan_json']);
        if (kind == 'missing') {
          plan.remove('digest');
        } else {
          plan['digest'] = switch (kind) {
            'null' => null,
            'numeric' => 123,
            _ => '0' * 64,
          };
        }
        row['plan_json'] = canonical(plan);
        final before = await allRows(db);
        await expectLater(
          b.importFromJson(jsonEncode(doc)),
          throwsFormatException,
        );
        expect(await allRows(db), before);
      },
    );
  }

  final malformedV2 = <String, void Function(Map, Map, Map)>{
    'owner injection': (e, p, r) => e['owner'] = 'B',
    'missing evidence field': (e, p, r) => e.remove('ledger'),
    'unknown evidence field': (e, p, r) => e['unknown'] = 0,
    'malformed evidence items': (e, p, r) => e['items'] = {},
    'missing nested evidence field': (e, p, r) =>
        e['items'][0].remove('current'),
    'unknown nested evidence field': (e, p, r) => e['items'][0]['unknown'] = 0,
    'missing plan field': (e, p, r) => p.remove('assetId'),
    'unknown plan field': (e, p, r) => p['unknown'] = 0,
    'malformed plan changes': (e, p, r) => p['changes'] = {},
    'missing result field': (e, p, r) => r.remove('changes'),
    'unknown result field': (e, p, r) => r['unknown'] = 0,
    'malformed result changes': (e, p, r) => r['changes'] = null,
    'wrong result status': (e, p, r) => r['status'] = 'pending',
    'dangling snapshot parent': (e, p, r) => e['items'][0]['asset_id'] = 999,
    'missing snapshot item': (e, p, r) => p['changes'][0]['itemId'] = 999,
    'mismatched result': (e, p, r) => r['changes'][0]['current'] = 999,
    'missing expiry graph': (e, p, r) => e['expiry']['items'] = [],
  };
  for (final mutation in malformedV2.entries) {
    test('v2 ${mutation.key} rejects with all rows unchanged', () async {
      final row = portableArchive();
      final evidence = jsonDecode(row['evidence_json']) as Map;
      final plan = jsonDecode(row['plan_json']) as Map;
      final result = jsonDecode(row['result_json']) as Map;
      mutation.value(evidence, plan, result);
      row['evidence_json'] = canonical(evidence);
      // Keep the wire digest valid so structural rejection is independent.
      plan['digest'] = sha256
          .convert(utf8.encode(canonical(evidence)))
          .toString();
      row['plan_json'] = canonical(plan);
      row['result_json'] = canonical(result);
      final before = await allRows(db);
      await expectLater(
        b.importFromJson(jsonEncode(doc)),
        throwsFormatException,
      );
      expect(await allRows(db), before);
    });
  }

  for (final field in ['evidence_json', 'plan_json', 'result_json']) {
    for (final budget in ['depth', 'rows']) {
      test('v2 raw $field $budget budget survives duplicate keys', () async {
        final row = portableArchive();
        final key = switch (field) {
          'evidence_json' => 'schemaVersion',
          'plan_json' => 'assetId',
          _ => 'status',
        };
        final hidden = budget == 'depth'
            ? '${'[' * 33}0${']' * 33}'
            : '[${List.filled(10001, '0').join(',')}]';
        final original = row[field] as String;
        // jsonDecode keeps the later valid value; preflight must inspect the
        // original nested wire string, not its canonicalized replacement.
        row[field] = '{"$key":$hidden,${original.substring(1)}';
        expect(jsonDecode(row[field]), jsonDecode(original));
        final before = await allRows(db);
        await expectLater(
          b.importFromJson(jsonEncode(doc)),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'raw nested budget',
              contains(budget == 'depth' ? '32' : '10000'),
            ),
          ),
        );
        expect(await allRows(db), before);
      });
    }
  }

  test('v2 validates canonical UTF8 digest rather than raw JSON bytes', () async {
    final row = portableArchive();
    final evidence = jsonDecode(row['evidence_json']);
    evidence['parent'][0]['name'] = '迁移📦';
    final plan = jsonDecode(row['plan_json']);
    plan['digest'] = sha256
        .convert(utf8.encode(canonical(evidence)))
        .toString();
    row['evidence_json'] = const JsonEncoder.withIndent('  ').convert(evidence);
    row['plan_json'] = canonical(plan);
    expect(await b.importFromJson(jsonEncode(doc)), 2);
    final stored =
        (await db
                .customSelect(
                  "SELECT * FROM points_reconciliation_operations WHERE user_id='B'",
                )
                .get())
            .single
            .data;
    final rebound = jsonDecode(stored['evidence_json'] as String);
    final reboundPlan = jsonDecode(stored['plan_json'] as String);
    expect(rebound['owner'], 'B');
    expect(rebound['parent'][0]['name'], '迁移📦');
    expect(
      reboundPlan['digest'],
      sha256.convert(utf8.encode(canonical(rebound))).toString(),
    );
  });
  test(
    'late operation import failure rolls every table and sequence back then retries',
    () async {
      await db.customStatement(
        "CREATE TRIGGER fail_a10_import BEFORE INSERT ON points_reconciliation_operations BEGIN SELECT RAISE(ABORT,'synthetic'); END",
      );
      final before = await allRows(db);
      await expectLater(b.importFromJson(jsonEncode(doc)), throwsA(anything));
      expect(await allRows(db), before);
      await db.customStatement('DROP TRIGGER fail_a10_import');
      expect(await b.importFromJson(jsonEncode(doc)), 2);
    },
  );
  for (final kind in [
    'duplicate-operation',
    'forged-owner',
    'missing-snapshot-item',
    'forged-result',
    'bad-expiry',
    'nonfinite-string',
  ]) {
    test(
      'malformed archive $kind rejects with all tables and sequence unchanged',
      () async {
        final rows = doc['tables']['points_reconciliation_operations'] as List;
        final row = rows.single as Map;
        if (kind == 'duplicate-operation') {
          final second = Map<String, dynamic>.from(row);
          second['id'] = 999;
          rows.add(second);
        }
        if (kind == 'forged-owner') row['user_id'] = 'A';
        if (kind == 'missing-snapshot-item' || kind == 'bad-expiry') {
          final evidence = jsonDecode(row['evidence_json']);
          if (kind == 'missing-snapshot-item') evidence['items'] = [];
          if (kind == 'bad-expiry') evidence['expiry']['items'] = [];
          row['evidence_json'] = canonical(evidence);
          final plan = jsonDecode(row['plan_json']);
          plan['digest'] = sha256
              .convert(utf8.encode(row['evidence_json']))
              .toString();
          row['plan_json'] = canonical(plan);
        }
        if (kind == 'forged-result') {
          row['result_json'] = '{"status":"applied","changes":[]}';
        }
        if (kind == 'nonfinite-string') {
          final plan = jsonDecode(row['plan_json']);
          plan['changes'][0]['current'] = 'NaN';
          row['plan_json'] = canonical(plan);
        }
        final before = await allRows(db);
        await expectLater(b.importFromJson(jsonEncode(doc)), throwsA(anything));
        expect(await allRows(db), before);
      },
    );
  }
}
