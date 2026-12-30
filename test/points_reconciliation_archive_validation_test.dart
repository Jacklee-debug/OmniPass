import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/asset_service.dart';

Future<String> allRows(AppDatabase db) async {
  final rows = <String, Object?>{};
  for (final t in db.allTables) {
    rows[t.actualTableName] =
        (await db
                .customSelect(
                  'SELECT * FROM "${t.actualTableName}" ORDER BY rowid',
                )
                .get())
            .map((r) => r.data)
            .toList();
  }
  rows['sqlite_sequence'] =
      (await db
              .customSelect('SELECT * FROM sqlite_sequence ORDER BY name')
              .get())
          .map((r) => r.data)
          .toList();
  return jsonEncode(rows);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'A10 forged archive digest rejects before any table or sequence changes',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'A');
      final id = await a.createPointsAsset(
        platformId: 1,
        name: 'source',
        initialPoints: 100,
      );
      final item = await a.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
      );
      final p = (await a.previewPointsReconciliation(id))!;
      await a.applyPointsReconciliation(
        PointsReconciliationPlan(
          operationId: 'archive',
          preview: p,
          changes: [PointsReconciliationChange(itemId: item, current: 80)],
        ),
        confirmed: true,
      );
      final doc = jsonDecode(await a.exportToJson());
      final record = doc['tables']['points_reconciliation_operations'][0];
      final plan = jsonDecode(record['plan_json']);
      plan['digest'] = 'forged';
      record['plan_json'] = jsonEncode(plan);
      final before = await allRows(db);
      final b = AssetService(db, currentUserId: () async => 'B');
      await expectLater(
        b.importFromJson(jsonEncode(doc)),
        throwsFormatException,
      );
      expect(await allRows(db), before);
    },
  );
  test(
    'complete JSON import rejects same-owner session generation change with full rollback',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'A');
      await a.createPointsAsset(
        platformId: 1,
        name: 'source',
        initialPoints: 100,
      );
      final document = await a.exportToJson();
      final before = await allRows(db);
      var calls = 0;
      final b = AssetService(
        db,
        currentUserId: () async {
          if (++calls == 2) SessionNotificationAction.invalidate();
          return 'B';
        },
      );
      await expectLater(b.importFromJson(document), throwsA(isA<ExpiredBusinessIntent>()));
      expect(await allRows(db), before);
    },
  );
}
