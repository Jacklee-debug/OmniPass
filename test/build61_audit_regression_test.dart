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

Object? _sortedJson(Object? value) => switch (value) {
  Map() => {
    for (final key in (value.keys.cast<String>().toList()..sort()))
      key: _sortedJson(value[key]),
  },
  List() => value.map(_sortedJson).toList(),
  _ => value,
};

({String evidence, String plan}) _contradictExpiry(
  String rawEvidence,
  String rawPlan,
) {
  final evidence = jsonDecode(rawEvidence) as Map;
  final plan = jsonDecode(rawPlan) as Map;
  expect(evidence['items'][0]['expires_at'], isNull);
  expect(evidence['expiry']['items'][0][1], 'undated');
  evidence['expiry']['items'][0][1] = 'expired';
  final body = jsonEncode(_sortedJson(evidence));
  plan['digest'] = sha256.convert(utf8.encode(body)).toString();
  return (evidence: body, plan: jsonEncode(_sortedJson(plan)));
}

Future<void> _makeArchive(AssetService service) async {
  final asset = await service.createPointsAsset(
    platformId: 1,
    name: 'synthetic points card',
    initialPoints: 100,
  );
  final item = await service.addItem(
    assetId: asset,
    itemType: 'points',
    name: 'synthetic item',
    unit: '分',
  );
  final preview = (await service.previewPointsReconciliation(asset))!;
  expect(
    await service.applyPointsReconciliation(
      PointsReconciliationPlan(
        operationId: 'build61-audit-operation',
        preview: preview,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      ),
      confirmed: true,
    ),
    PointsReconciliationStatus.applied,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory root;
  late Directory support;
  late File live;
  late File candidate;
  late String key;

  AppDatabase open(File file) => AppDatabase.test(
    NativeDatabase(
      file,
      setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
    ),
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('omnipass-build61-audit-');
    support = Directory('${root.path}/support')..createSync();
    live = File('${support.path}/OmniPass/omnipass.db');
    await live.parent.create();
    candidate = File('${root.path}/candidate.db');
    messenger.setMockMethodCallHandler(
      paths,
      (call) async => call.method == 'getApplicationSupportDirectory'
          ? support.path
          : root.path,
    );
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    key = await DatabaseEncryptionService.getOrCreateKey();
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test(
    'B61-verify: actual restore rejects mismatched FX before touching the live file',
    () async {
      final original = open(live);
      await original.customStatement('CREATE TABLE audit_marker (value TEXT)');
      await original.customStatement(
        "INSERT INTO audit_marker VALUES ('original')",
      );
      await original.close();
      final originalDigest = sha256.convert(await live.readAsBytes());
      final source = open(candidate);
      final service = AssetService(source, currentUserId: () async => 'A');
      final asset = await service.createStoredValueAsset(
        platformId: 1,
        name: 'synthetic value card',
      );
      await service.recharge(
        asset,
        10,
        cashDirection: 'out',
        paidCurrency: 'USD',
        paidAmountCents: 10000,
        fxRateMicros: 7000000,
      );
      await source.customStatement(
        "UPDATE transaction_ledger SET paid_base_cents=2 WHERE paid_currency='USD'",
      );
      await source.close();
      final backup = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => fail('live checkpoint reached'),
          reopenAndVerify: () async => fail('live reopen reached'),
        ),
      );
      await expectLater(
        backup.restoreBackup(candidate.path),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('实付折算无效'),
          ),
        ),
      );
      expect(sha256.convert(await live.readAsBytes()), originalDigest);
      expect(live.parent.listSync().map((entry) => entry.path), [live.path]);
      final reopened = open(live);
      try {
        expect(
          (await reopened
                  .customSelect('SELECT value FROM audit_marker')
                  .getSingle())
              .read<String>('value'),
          'original',
        );
      } finally {
        await reopened.close();
      }
    },
  );

  test(
    'B61-01: transfer and both restore paths reject contradictory expiry before writing',
    () async {
      final original = open(live);
      await original.customStatement('CREATE TABLE audit_marker (value TEXT)');
      await original.customStatement(
        "INSERT INTO audit_marker VALUES ('original')",
      );
      await original.close();
      final originalDigest = sha256.convert(await live.readAsBytes());
      final source = open(candidate);
      final service = AssetService(source, currentUserId: () async => 'A');
      await _makeArchive(service);
      final portable = jsonDecode(await service.exportToJson()) as Map;
      final exported =
          (portable['tables']['points_reconciliation_operations'] as List)
                  .single
              as Map;
      final malformed = _contradictExpiry(
        exported['evidence_json'] as String,
        exported['plan_json'] as String,
      );
      exported['evidence_json'] = malformed.evidence;
      exported['plan_json'] = malformed.plan;
      final target = AssetService(source, currentUserId: () async => 'B');
      final stage = Directory('${root.path}/stage')..createSync();
      await expectLater(
        target.importFromJsonStream(
          Stream.value(utf8.encode(jsonEncode(portable))),
          stagingRoot: stage,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('到期类别'),
          ),
        ),
      );
      expect(await target.getAllAssetsWithPlatform(), isEmpty);
      expect(
        (await source
                .customSelect(
                  'SELECT COUNT(*) AS n FROM asset_transfer_receipts',
                )
                .getSingle())
            .read<int>('n'),
        0,
      );
      final archived = await source
          .select(source.pointsReconciliationOperations)
          .getSingle();
      await source.close();
      await verifyDatabaseCandidateStructure(candidate, key: key);
      await verifyDatabaseCandidate(candidate, key);
      final malformedLocal = _contradictExpiry(
        archived.evidenceJson,
        archived.planJson,
      );
      final writer = open(candidate);
      try {
        await writer.customStatement(
          'UPDATE points_reconciliation_operations SET evidence_json=?, plan_json=? WHERE id=?',
          [malformedLocal.evidence, malformedLocal.plan, archived.id],
        );
      } finally {
        await writer.close();
      }
      final backup = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => fail('live checkpoint reached'),
          reopenAndVerify: () async => fail('live reopen reached'),
        ),
      );
      for (final verify in [
        () => verifyDatabaseCandidateStructure(candidate, key: key),
        () => backup.restoreBackup(candidate.path),
      ]) {
        await expectLater(
          verify(),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('到期类别'),
            ),
          ),
        );
      }
      expect(sha256.convert(await live.readAsBytes()), originalDigest);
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
}
