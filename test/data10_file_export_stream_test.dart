import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'support/temp_workspace.dart';

// DATA10 C E1 首个行为 RED→GREEN：真实大账户（合成 SQL 源，导出产物 > 2 MiB）必须
// 能完整迁移。旧字符串路径 `importFromJson` 在 2 MiB 预算处拒绝（RED 已证）；新有界
// 导出 `exportToFile` 产出一次性 artifact，经 `importFromJsonStream` 往返等价（GREEN）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DATA10 large account migrates end-to-end via bounded file export', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final a = AssetService(db, currentUserId: () async => 'synthetic-A');
    final b = AssetService(db, currentUserId: () async => 'synthetic-B');

    // One real points asset so the account has a valid extension graph.
    await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 100);

    // Seed a genuinely large source account in SQL (not an inflated test Map).
    final remark = 'synthetic-only-' * 90; // ~1.26 KB per row
    for (var i = 0; i < 1800; i++) {
      await db.customStatement(
        'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name, remark) '
        "VALUES ('synthetic-A',1,'other','other','synthetic-$i',?)",
        [remark],
      );
    }

    final before = await db
        .customSelect(
          "SELECT COUNT(*) n FROM asset_base WHERE user_id='synthetic-A'",
        )
        .getSingle();
    expect(before.read<int>('n'), 1801);

    // The legacy string export still produces the full (>2 MiB) account.
    final text = await a.exportToJson();
    expect(
      utf8.encode(text).length,
      greaterThan(2 * 1024 * 1024),
      reason: '合成账户导出产物必须超过 2 MiB 预算',
    );

    // New bounded path: artifact file → stream import → full graph equality.
    final root = await createTestDirectory('data10-export-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final artifact = await a.exportToFile(stagingRoot: root);
    expect(artifact.assetCount, 1801);
    expect(artifact.byteCount, greaterThan(2 * 1024 * 1024));
    final artifactBytes = await File(artifact.path).readAsBytes();
    expect(sha256.convert(artifactBytes).toString(), artifact.sha256);
    expect(artifactBytes.length, artifact.byteCount);

    // The artifact must be exactly importable by the existing stream importer.
    final result = await b.importFromJsonStream(
      File(artifact.path).openRead(),
      stagingRoot: root,
    );
    expect(result.assetCount, 1801);

    final target = await db
        .customSelect(
          "SELECT COUNT(*) n FROM asset_base WHERE user_id='synthetic-B'",
        )
        .getSingle();
    expect(target.read<int>('n'), 1801);

    // The real points asset (not the synthetic fillers) survives with its name.
    final migrated = await db
        .customSelect(
          "SELECT name FROM asset_base WHERE user_id='synthetic-B' AND asset_type='points'",
        )
        .getSingle();
    expect(migrated.read<String>('name'), '迁移📦');
    expect(
      await a.checkFileTransfer(result.operationId),
      AssetFileTransferCheck.notFoundNeedsCheck,
    );
    expect(
      await b.checkFileTransfer(result.operationId),
      AssetFileTransferCheck.committed,
    );
  });

  test('DATA10 legacy string import still rejects over-budget export', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final a = AssetService(db, currentUserId: () async => 'synthetic-A');
    final b = AssetService(db, currentUserId: () async => 'synthetic-B');
    await a.createPointsAsset(platformId: 1, name: '迁移📦', initialPoints: 1);
    final remark = 'synthetic-only-' * 90;
    for (var i = 0; i < 1800; i++) {
      await db.customStatement(
        'INSERT INTO asset_base (user_id, platform_id, asset_type, category_id, name, remark) '
        "VALUES ('synthetic-A',1,'other','other','synthetic-$i',?)",
        [remark],
      );
    }
    final text = await a.exportToJson();
    expect(utf8.encode(text).length, greaterThan(2 * 1024 * 1024));
    // Old string path stays bounded — this is the retained budget assertion.
    await expectLater(b.importFromJson(text), throwsFormatException);
  });

  test(
    'DATA10 file export round-trips v2 reconciliation archive ownerless',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final a = AssetService(db, currentUserId: () async => 'src-A');
      final b = AssetService(db, currentUserId: () async => 'dst-B');

      // Two real reconciliation archives: the portable transform must rewrite
      // both ownerlessly and in place (V05/V08 exercise the multi-row case).
      for (final op in ['op-一', 'op-二']) {
        final id = await a.createPointsAsset(
          platformId: 1,
          name: '对账-$op',
          initialPoints: 100,
        );
        final item = await a.addItem(
          assetId: id,
          itemType: 'points',
          unit: '分',
          name: '积分-$op',
        );
        final preview = (await a.previewPointsReconciliation(id))!;
        expect(
          await a.applyPointsReconciliation(
            PointsReconciliationPlan(
              operationId: op,
              preview: preview,
              changes: [PointsReconciliationChange(itemId: item, current: 42)],
            ),
            confirmed: true,
          ),
          PointsReconciliationStatus.applied,
        );
      }

      final root = await createTestDirectory('data10-export-recon-');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final artifact = await a.exportToFile(stagingRoot: root);
      final result = await b.importFromJsonStream(
        File(artifact.path).openRead(),
        stagingRoot: root,
      );
      expect(result.assetCount, 2);

      // On the wire the archives are ownerless; after import they are re-bound
      // to dst-B with a digest matching the re-bound evidence.
      final wireDoc =
          jsonDecode(await File(artifact.path).readAsString()) as Map;
      final wireOps =
          wireDoc['tables']['points_reconciliation_operations'] as List;
      expect(wireOps.length, 2);
      for (final op in wireOps) {
        final evidence =
            jsonDecode(op['evidence_json'] as String) as Map<String, dynamic>;
        expect(
          evidence.containsKey('owner'),
          isFalse,
          reason: '归档在导出文件内必须为 ownerless',
        );
      }

      final ops = await db
          .customSelect(
            "SELECT operation_id, evidence_json, plan_json FROM points_reconciliation_operations "
            "WHERE user_id='dst-B' ORDER BY operation_id",
          )
          .get();
      expect(ops.length, 2);
      for (final op in ops) {
        final evidence =
            jsonDecode(op.data['evidence_json'] as String)
                as Map<String, dynamic>;
        expect(evidence['owner'], 'dst-B', reason: '导入后归档应重绑目标账户');
        final plan =
            jsonDecode(op.data['plan_json'] as String) as Map<String, dynamic>;
        expect(
          plan['digest'],
          sha256
              .convert(utf8.encode(op.data['evidence_json'] as String))
              .toString(),
          reason: '存储摘要必须匹配重绑后证据的规范摘要',
        );
      }
      expect(
        await b.checkFileTransfer(result.operationId),
        AssetFileTransferCheck.committed,
      );
    },
  );
}
