import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'points_reconciliation_archive_validation_test.dart' show allRows;
import 'points_reconciliation_transfer_contract_test.dart' show canonical;

String digest(Object? evidence) =>
    sha256.convert(utf8.encode(canonical(evidence))).toString();

Future<void> seedReconciliation(AssetService service) async {
  final id = await service.createPointsAsset(
    platformId: 1,
    name: '迁移📦 café',
    initialPoints: 100,
  );
  final item = await service.addItem(
    assetId: id,
    itemType: 'points',
    unit: '分',
    name: '积分🌍',
  );
  final preview = (await service.previewPointsReconciliation(id))!;
  expect(
    await service.applyPointsReconciliation(
      PointsReconciliationPlan(
        operationId: 'portable-操作📦',
        preview: preview,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      ),
      confirmed: true,
    ),
    PointsReconciliationStatus.applied,
  );
}

Map<String, dynamic> portableOperation(Map<String, dynamic> document) {
  expect(document['version'], 2);
  final tables = document['tables'] as Map;
  for (final rows in tables.values) {
    for (final row in rows as List) {
      expect((row as Map).containsKey('user_id'), isFalse);
    }
  }
  final row =
      tables['points_reconciliation_operations'].single as Map<String, dynamic>;
  final evidence = jsonDecode(row['evidence_json']);
  final plan = jsonDecode(row['plan_json']);
  expect((evidence as Map).containsKey('owner'), isFalse);
  expect(row['evidence_json'], canonical(evidence));
  expect(plan['digest'], digest(evidence));
  expect(evidence['parent'][0]['name'], '迁移📦 café');
  expect(evidence['items'][0]['name'], '积分🌍');
  expect(plan['changes'][0]['current'], 80);
  expect(jsonDecode(row['result_json'])['changes'], plan['changes']);
  return row;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'default v2 export roundtrips ownerless Unicode reconciliation to B',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'source-owner-A');
      final b = AssetService(db, currentUserId: () async => 'target-owner-B');
      await seedReconciliation(a);
      final source =
          (await db
                  .customSelect(
                    "SELECT * FROM points_reconciliation_operations WHERE user_id='source-owner-A'",
                  )
                  .get())
              .single
              .data;
      final sourceEvidence = jsonDecode(source['evidence_json'] as String);
      expect(sourceEvidence['owner'], 'source-owner-A');
      expect(
        jsonDecode(source['plan_json'] as String)['digest'],
        digest(sourceEvidence),
      );
      final before = await allRows(db);
      final text = await a.exportToJson();
      expect(
        await allRows(db),
        before,
        reason: 'export changes no rows or sequences',
      );
      final document = jsonDecode(text) as Map<String, dynamic>;
      final portable = portableOperation(document);
      expect(portable['result_json'], source['result_json']);
      expect(
        jsonDecode(portable['plan_json'])['digest'],
        isNot(jsonDecode(source['plan_json'] as String)['digest']),
      );
      expect(text, isNot(contains('source-owner-A')));

      expect(await b.importFromJson(text), 1);
      final stored =
          (await db
                  .customSelect(
                    "SELECT * FROM points_reconciliation_operations WHERE user_id='target-owner-B'",
                  )
                  .get())
              .single
              .data;
      expect(stored['operation_id'], 'portable-操作📦');
      final evidence = jsonDecode(stored['evidence_json'] as String);
      final plan = jsonDecode(stored['plan_json'] as String);
      expect(evidence['owner'], 'target-owner-B');
      expect(plan['digest'], digest(evidence));
      expect(plan['assetId'], evidence['parent'][0]['id']);
      expect(plan['changes'][0]['itemId'], evidence['items'][0]['id']);
      expect(plan['changes'][0]['current'], 80);
      expect(
        jsonDecode(stored['result_json'] as String)['changes'],
        plan['changes'],
      );
      final targetItems = await db
          .customSelect(
            "SELECT * FROM asset_items WHERE user_id='target-owner-B'",
          )
          .get();
      expect(targetItems.single.data['current'], 80);
      expect(targetItems.single.data['name'], '积分🌍');
      expect(
        (await db
                .customSelect(
                  "SELECT * FROM asset_base WHERE user_id='target-owner-B'",
                )
                .get())
            .single
            .data['name'],
        '迁移📦 café',
      );
      final beforeReexport = await allRows(db);
      final reexport = await b.exportToJson();
      expect(await allRows(db), beforeReexport);
      portableOperation(jsonDecode(reexport) as Map<String, dynamic>);
      expect(reexport, isNot(contains('target-owner-B')));
    },
  );

  for (final withAsset in [false, true]) {
    test(
      'default v2 roundtrips zero operations withAsset=$withAsset',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final a = AssetService(db, currentUserId: () async => 'A');
        final b = AssetService(db, currentUserId: () async => 'B');
        if (withAsset) {
          await a.createPointsAsset(
            platformId: 1,
            name: '无对账📦',
            initialPoints: 12,
          );
        }
        final before = await allRows(db);
        final text = await a.exportToJson();
        expect(await allRows(db), before);
        final doc = jsonDecode(text);
        expect(doc['version'], 2);
        expect(doc['tables']['points_reconciliation_operations'], isEmpty);
        expect(await b.importFromJson(text), withAsset ? 1 : 0);
        expect(
          (await db
                  .customSelect("SELECT * FROM asset_base WHERE user_id='B'")
                  .get())
              .length,
          withAsset ? 1 : 0,
        );
        final reexport = jsonDecode(await b.exportToJson());
        expect(reexport['version'], 2);
        expect(reexport['tables']['points_reconciliation_operations'], isEmpty);
      },
    );
  }

  for (final kind in ['missing', 'null', 'numeric', 'wrong']) {
    test(
      'stored $kind digest export rejects without repair or partial delivery',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final a = AssetService(db, currentUserId: () async => 'A');
        await seedReconciliation(a);
        final row =
            (await db
                    .customSelect(
                      "SELECT * FROM points_reconciliation_operations WHERE user_id='A'",
                    )
                    .get())
                .single
                .data;
        final plan = jsonDecode(row['plan_json'] as String) as Map;
        if (kind == 'missing') {
          plan.remove('digest');
        } else {
          plan['digest'] = switch (kind) {
            'null' => null,
            'numeric' => 123,
            _ => '0' * 64,
          };
        }
        await db.customStatement(
          'UPDATE points_reconciliation_operations SET plan_json=? WHERE id=?',
          [canonical(plan), row['id']],
        );
        final before = await allRows(db);
        String? delivered;
        await expectLater(
          () async => delivered = await a.exportToJson(),
          throwsFormatException,
        );
        expect(delivered, isNull);
        expect(await allRows(db), before);
      },
    );
  }

  for (final transition in ['account switch', 'same-owner epoch']) {
    test(
      'v2 export rejects $transition before returning any archive',
      () async {
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final seed = AssetService(db, currentUserId: () async => 'A');
        await seedReconciliation(seed);
        final before = await allRows(db);
        var calls = 0;
        final service = AssetService(
          db,
          currentUserId: () async {
            if (++calls > 1) {
              if (transition == 'account switch') return 'B';
              SessionNotificationAction.invalidate();
            }
            return 'A';
          },
        );
        String? delivered;
        await expectLater(
          () async => delivered = await service.exportToJson(),
          transition == 'account switch'
              ? throwsA(
                  isA<StateError>().having(
                    (e) => e.message,
                    'account fence',
                    '迁移期间账户已切换',
                  ),
                )
              : throwsA(isA<ExpiredBusinessIntent>()),
        );
        expect(calls, greaterThan(1));
        expect(delivered, isNull);
        expect(await allRows(db), before);
      },
    );
  }
}
