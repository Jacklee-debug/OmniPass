import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'B62-01 backup admission checks archive digest, result and owner before replacing live data',
    () async {
      final root = await Directory.systemTemp.createTemp('omnipass-b62-audit-');
      addTearDown(() => root.delete(recursive: true));
      final support = Directory('${root.path}/support')..createSync();
      final liveFile = File('${support.path}/OmniPass/omnipass.db');
      await liveFile.parent.create();
      final candidate = File('${root.path}/candidate.db');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'getApplicationSupportDirectory'
            ? support.path
            : root.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open(File file) => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      final original = open(liveFile);
      try {
        await original.customStatement(
          'CREATE TABLE fixture_marker (value TEXT)',
        );
        await original.customStatement(
          "INSERT INTO fixture_marker VALUES ('original live database')",
        );
      } finally {
        await original.close();
      }
      final originalHash = sha256.convert(await liveFile.readAsBytes());
      final source = open(candidate);
      final service = AssetService(source, currentUserId: () async => 'A');
      late ({int id, String plan, String result}) baseline;
      try {
        final asset = await service.createPointsAsset(
          platformId: 1,
          name: 'fixture card',
          initialPoints: 100,
        );
        final item = await service.addItem(
          assetId: asset,
          name: 'fixture item',
          itemType: 'points',
          unit: '分',
        );
        final preview = (await service.previewPointsReconciliation(asset))!;
        final status = await service.applyPointsReconciliation(
          PointsReconciliationPlan(
            operationId: 'fixture-b62-digest',
            preview: preview,
            changes: [PointsReconciliationChange(itemId: item, current: 80)],
          ),
          confirmed: true,
        );
        expect(status, PointsReconciliationStatus.applied);
        expect(await service.exportToJson(), contains('fixture-b62-digest'));
        final history = await source
            .select(source.pointsReconciliationOperations)
            .getSingle();
        baseline = (
          id: history.id,
          plan: history.planJson,
          result: history.resultJson,
        );
      } finally {
        await source.close();
      }

      await verifyDatabaseCandidateStructure(candidate, key: key);
      await verifyDatabaseCandidate(candidate, key);
      final restore = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => fail('live checkpoint reached'),
          reopenAndVerify: () async => fail('live reopen reached'),
        ),
      );
      final brokenPlan = (jsonDecode(baseline.plan) as Map)
        ..['digest'] = List.filled(64, '0').join();
      final brokenResult = (jsonDecode(baseline.result) as Map)
        ..['changes'] = [];
      final mutations = [
        (
          plan: jsonEncode(brokenPlan),
          result: baseline.result,
          owner: 'A',
          error: '对账快照或摘要无效',
        ),
        (
          plan: baseline.plan,
          result: jsonEncode(brokenResult),
          owner: 'A',
          error: '对账结果无效',
        ),
        (
          plan: baseline.plan,
          result: baseline.result,
          owner: 'B',
          error: '对账快照或摘要无效',
        ),
      ];
      for (final mutation in mutations) {
        final writer = open(candidate);
        try {
          await writer.customStatement(
            'UPDATE points_reconciliation_operations '
            'SET plan_json=?, result_json=?, user_id=? WHERE id=?',
            [mutation.plan, mutation.result, mutation.owner, baseline.id],
          );
        } finally {
          await writer.close();
        }
        for (final verify in [
          () => verifyDatabaseCandidateStructure(candidate, key: key),
          () => restore.restoreBackup(candidate.path),
        ]) {
          await expectLater(
            verify(),
            throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                contains(mutation.error),
              ),
            ),
          );
        }
        expect(sha256.convert(await liveFile.readAsBytes()), originalHash);
      }
      final reopened = open(liveFile);
      try {
        final marker = await reopened
            .customSelect('SELECT value FROM fixture_marker')
            .getSingle();
        expect(marker.read<String>('value'), 'original live database');
      } finally {
        await reopened.close();
      }
    },
  );
}
