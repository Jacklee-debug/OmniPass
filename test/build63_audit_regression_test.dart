import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/lifecycle/reconciliation_archive.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'B63-01 restore and transfer reject inconsistent snapshot IDs and all internal links',
    () async {
      final root = await Directory.systemTemp.createTemp('omnipass-b63-audit-');
      addTearDown(() => root.delete(recursive: true));
      final support = Directory('${root.path}/support')..createSync();
      final live = File('${support.path}/OmniPass/omnipass.db');
      await live.parent.create();
      final backupFile = File('${root.path}/candidate.db');
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        paths,
        (call) async => call.method == 'getApplicationSupportDirectory'
            ? support.path
            : root.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open(File file) => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      final original = open(live);
      try {
        await original.customStatement(
          'CREATE TABLE audit_marker (value TEXT)',
        );
        await original.customStatement(
          "INSERT INTO audit_marker VALUES ('original')",
        );
      } finally {
        await original.close();
      }

      final liveChecksum = sha256.convert(await live.readAsBytes());
      final source = open(backupFile);
      late ({String evidence, String plan, int id}) stored;
      late String portable;
      try {
        final service = AssetService(source, currentUserId: () async => 'A');
        final asset = await service.createPointsAsset(
          platformId: 1,
          name: 'audit points',
          initialPoints: 100,
        );
        await service.earnPoints(asset, 5);
        final item = await service.addItem(
          assetId: asset,
          itemType: 'points',
          name: 'fixture',
          unit: '分',
        );
        final preview = (await service.previewPointsReconciliation(asset))!;
        expect(
          await service.applyPointsReconciliation(
            PointsReconciliationPlan(
              operationId: 'fixture-b63-link',
              preview: preview,
              changes: [PointsReconciliationChange(itemId: item, current: 80)],
            ),
            confirmed: true,
          ),
          PointsReconciliationStatus.applied,
        );
        portable = await service.exportToJson();
        expect(portable, contains('fixture-b63-link'));
        final operation = await source
            .select(source.pointsReconciliationOperations)
            .getSingle();
        stored = (
          evidence: operation.evidenceJson,
          plan: operation.planJson,
          id: operation.id,
        );
      } finally {
        await source.close();
      }

      await verifyDatabaseCandidateStructure(backupFile, key: key);
      await verifyDatabaseCandidate(backupFile, key);
      final restore = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => fail('live checkpoint reached'),
          reopenAndVerify: () async => fail('live reopen reached'),
        ),
      );
      final target = AppDatabase.test(NativeDatabase.memory());
      addTearDown(target.close);
      final importer = AssetService(target, currentUserId: () async => 'B');
      final stage = Directory('${root.path}/stage')..createSync();
      final cases = [
        ('parent', 'id', 0, 'asset_base.id'),
        ('items', 'id', null, 'asset_items.id'),
        ('extensions', 'id', null, 'asset_points.id'),
        ('extensions', 'distinct', 987654321, 'asset_points 重复'),
        ('batches', 'id', null, 'points_batch.id'),
        ('ledger', 'id', null, 'transaction_ledger.id'),
        ('items', 'asset_id', 987654321, 'asset_items.asset_id'),
        ('extensions', 'asset_id', 987654321, 'asset_points.asset_id'),
        ('ledger', 'asset_id', 987654321, 'transaction_ledger.asset_id'),
        (
          'batches',
          'asset_points_id',
          987654321,
          'points_batch.asset_points_id',
        ),
        ('ledger', 'item_id', 987654321, 'transaction_ledger.item_id'),
      ];
      for (final (table, field, value, error) in cases) {
        ({String evidence, String plan}) mutate(
          String evidenceJson,
          String planJson,
        ) {
          final evidence = jsonDecode(evidenceJson) as Map;
          final rows = evidence[table] as List;
          final first = rows.first as Map;
          if (value == null) {
            rows.add(Map.of(first));
          } else if (field == 'distinct') {
            rows.add(Map.of(first)..['id'] = value);
          } else {
            first[field] = value;
          }
          final canonical = canonicalReconciliationJson(evidence);
          final plan = (jsonDecode(planJson) as Map)
            ..['digest'] = sha256.convert(utf8.encode(canonical)).toString();
          return (evidence: canonical, plan: canonicalReconciliationJson(plan));
        }

        final invalid = mutate(stored.evidence, stored.plan);
        final writer = open(backupFile);
        try {
          await writer.customStatement(
            'UPDATE points_reconciliation_operations SET evidence_json=?, plan_json=? WHERE id=?',
            [invalid.evidence, invalid.plan, stored.id],
          );
        } finally {
          await writer.close();
        }

        final doc = jsonDecode(portable) as Map;
        final archive =
            (doc['tables']['points_reconciliation_operations'] as List).single
                as Map;
        final wire = mutate(
          archive['evidence_json'] as String,
          archive['plan_json'] as String,
        );
        archive['evidence_json'] = wire.evidence;
        archive['plan_json'] = wire.plan;
        for (final verify in [
          () => verifyDatabaseCandidateStructure(backupFile, key: key),
          () => restore.restoreBackup(backupFile.path),
          () => importer.importFromJsonStream(
            Stream.value(utf8.encode(jsonEncode(doc))),
            stagingRoot: stage,
          ),
        ]) {
          await expectLater(
            verify(),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains(error),
              ),
            ),
            reason: '$table.$field',
          );
        }
        expect(await importer.getAllAssetsWithPlatform(), isEmpty);
        expect(sha256.convert(await live.readAsBytes()), liveChecksum);
        expect(stage.listSync(), isEmpty);
      }
      final receipts = await target
          .customSelect('SELECT COUNT(*) AS total FROM asset_transfer_receipts')
          .getSingle();
      expect(receipts.read<int>('total'), 0);
      expect(
        (await importer.importFromJsonStream(
          Stream.value(utf8.encode(portable)),
          stagingRoot: stage,
        )).assetCount,
        1,
      );
      final reopened = open(live);
      try {
        final marker = await reopened
            .customSelect('SELECT value FROM audit_marker')
            .getSingle();
        expect(marker.read<String>('value'), 'original');
      } finally {
        await reopened.close();
      }
    },
  );

  test(
    'reconciliation cannot archive an already dangling live ledger link',
    () async {
      final database = AppDatabase.test(NativeDatabase.memory());
      addTearDown(database.close);
      final service = AssetService(database, currentUserId: () async => 'A');
      final asset = await service.createPointsAsset(
        platformId: 1,
        name: 'fixture points',
        initialPoints: 100,
      );
      await service.earnPoints(asset, 5);
      final item = await service.addItem(
        assetId: asset,
        itemType: 'points',
        name: 'fixture',
        unit: '分',
      );
      await database.customStatement(
        'UPDATE transaction_ledger SET item_id=? WHERE asset_id=?',
        [987654321, asset],
      );
      final preview = (await service.previewPointsReconciliation(asset))!;
      final status = await service.applyPointsReconciliation(
        PointsReconciliationPlan(
          operationId: 'fixture-b63-stale-graph',
          preview: preview,
          changes: [PointsReconciliationChange(itemId: item, current: 80)],
        ),
        confirmed: true,
      );
      expect(status, PointsReconciliationStatus.rejected);
      expect((await service.getItems(asset)).single.current, 0);
      expect(
        await database.select(database.pointsReconciliationOperations).get(),
        isEmpty,
      );
    },
  );
}
