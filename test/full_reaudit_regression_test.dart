import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/security/vault_service.dart';
import 'package:omnipass/core/storage/app_paths.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/features/asset/presentation/paid_fx_fields.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/auth_secure_storage_backend.dart';
import 'support/authenticated_fixture.dart';
import 'support/temp_workspace.dart';

const _fixtureKey = 'recheck-synthetic-key';
const _notifications = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);
const _paths = MethodChannel('plugins.flutter.io/path_provider');

AppDatabase _open(File file, String key) => AppDatabase.test(
  NativeDatabase(
    file,
    setup: (db) => DatabaseEncryptionService.applyKey(db, key),
  ),
);

AssetService _owner(AppDatabase db, [String owner = 'A']) =>
    AssetService(db, currentUserId: () async => owner);

class _PausedTokenRead extends MockSecureStorageBackend {
  final entered = Completer<void>();
  final release = Completer<void>();
  bool pause = false;

  @override
  Future<String?> read(String key) async {
    final token = await super.read(key);
    if (pause && key == 'remembered_session:A') {
      pause = false;
      entered.complete();
      await release.future;
    }
    return token;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late AppDatabase db;

  setUp(() async {
    root = await createTestDirectory('omnipass-recheck-');
    db = AppDatabase.test(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    SessionManager.resetProcessStateForTesting();
    messenger.setMockMethodCallHandler(
      _notifications,
      (call) async =>
          call.method == 'pendingNotificationRequests' ? <dynamic>[] : null,
    );
  });

  tearDown(() async {
    SessionManager.resetProcessStateForTesting();
    SecureStorageService.resetBackendForTesting();
    messenger.setMockMethodCallHandler(_notifications, null);
    messenger.setMockMethodCallHandler(_paths, null);
    await db.close();
    await root.delete(recursive: true);
  });

  for (final reset in [false, true]) {
    test(
      'R01 old remembered token is denied after ${reset ? 'reset' : 'password change'}',
      () async {
        final session = SessionManager(db);
        await session.saveFixtureSession(db, 'A');
        await session.rememberThisDevice('A');
        if (reset) {
          await session.authService.resetPassword(
            username: 'fixture-A',
            email: 'A@example.test',
            newPassword: 'changed-fixture-password',
          );
        } else {
          await session.changePassword(
            currentPassword: 'fixture-password',
            newPassword: 'changed-fixture-password',
          );
        }
        await expectLater(
          session.authService.login(
            username: 'fixture-A',
            password: 'fixture-password',
          ),
          throwsException,
        );
        SessionManager.resetProcessStateForTesting();
        final cold = SessionManager(db);
        expect(await cold.tryRememberedSession(), isFalse);
        expect(await cold.getCurrentUserId(), isNull);
        await cold.login('fixture-A', 'changed-fixture-password');
        await cold.rememberThisDevice('A');
        SessionManager.resetProcessStateForTesting();
        expect(await SessionManager(db).tryRememberedSession(), isTrue);
      },
    );
  }

  test('R02 two admitted vault setups keep the original key', () async {
    final first = VaultService();
    final delayed = VaultService();
    expect(await first.isConfigured(), isFalse);
    expect(await delayed.isConfigured(), isFalse);
    await first.setupWithDeviceKey();
    final cipher = await first.encryptSecret('isolated fixture secret');
    expect(await first.decryptSecret(cipher), 'isolated fixture secret');
    await delayed.setupWithDeviceKey();
    final cold = VaultService();
    expect(await cold.unlockWithDevice(), isTrue);
    expect(await cold.decryptSecret(cipher), 'isolated fixture secret');
    expect(await cold.hasPassword(), isFalse);
  });

  test(
    'R03 a zero-byte target does not mask a valid encrypted legacy DB',
    () async {
      final documents = await Directory('${root.path}/documents').create();
      final support = await Directory('${root.path}/support').create();
      final legacy = File('${documents.path}/omnipass.db');
      final original = _open(legacy, _fixtureKey);
      try {
        await _owner(
          original,
        ).createStoredValueAsset(platformId: 1, name: 'legacy survives');
      } finally {
        await original.close();
      }
      final target = File('${support.path}/OmniPass/omnipass.db');
      await target.parent.create(recursive: true);
      await target.writeAsBytes([]);
      final chosen = await resolveDatabaseFile(
        documentsDir: documents,
        supportDir: support,
      );
      expect(chosen.path, legacy.path);
      expect(await target.length(), 0);
      await DatabaseEncryptionService.ensureEncryptedDatabase(
        chosen,
        _fixtureKey,
      );
      final reopened = _open(chosen, _fixtureKey);
      try {
        expect(
          (await reopened.getAllAssets(userId: 'A')).single.name,
          'legacy survives',
        );
      } finally {
        await reopened.close();
      }
      final source = _open(legacy, _fixtureKey);
      try {
        expect(
          (await source.getAllAssets(userId: 'A')).single.name,
          'legacy survives',
        );
      } finally {
        await source.close();
      }
    },
  );

  testWidgets(
    'R04 changing foreign amount refreshes and stores the consistent FX pair',
    (tester) async {
      final rate = TextEditingController();
      final base = TextEditingController();
      addTearDown(rate.dispose);
      addTearDown(base.dispose);
      var amount = 100;
      late StateSetter refresh;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (_, setState) {
                refresh = setState;
                return PaidFxFields(
                  currency: 'USD',
                  amountCents: () => amount,
                  rateController: rate,
                  baseController: base,
                );
              },
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).first, '7.25');
      await tester.pump();
      expect(base.text, '7.25');
      refresh(() => amount = 200);
      await tester.pumpAndSettle();
      expect(base.text, '14.50');
      final parsed = parseFxInput(rateText: rate.text, baseText: base.text);
      await tester.runAsync(() async {
        final service = _owner(db);
        final id = await service.createStoredValueAsset(
          platformId: 1,
          name: 'FX fixture',
        );
        await service.recharge(
          id,
          1,
          paidAmountCents: amount,
          paidCurrency: 'USD',
          cashDirection: 'out',
          paidBaseCents: parsed.baseCents,
          fxRateMicros: parsed.rateMicros,
        );
        final saved = (await service.getTransactions(id)).single;
        expect(saved.paidBaseCents, 1450);
        expect(saved.fxRateMicros, 7250000);
        expect((await service.getPaidSummary()).baseTotalCents, 1450);
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('R04 out-of-range FX input returns a validation error', () {
    for (final (rate, base) in [
      ('1e308', ''),
      ('', '1e308'),
      ('0.0000001', ''),
      ('', '0.001'),
    ]) {
      final parsed = parseFxInput(rateText: rate, baseText: base);
      expect(parsed.error, isNotNull);
      expect(parsed.baseCents, isNull);
      expect(parsed.rateMicros, isNull);
    }
  });

  test('R05 an unportable FX value is rejected before storage', () async {
    final service = _owner(db);
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'large but valid input',
    );
    await expectLater(
      service.recharge(
        id,
        1,
        paidAmountCents: 100000000000,
        paidCurrency: 'USD',
        cashDirection: 'out',
        fxRateMicros: 100000000001,
      ),
      throwsArgumentError,
    );
    expect(await service.getTransactions(id), isEmpty);
    expect(jsonDecode(await service.exportToJson()), isA<Map>());
    expect((await service.exportToFile(stagingRoot: root)).assetCount, 1);
  });

  test(
    'R05 legacy int64 FX values are summed exactly in statistics and CSV',
    () async {
      final service = _owner(db);
      final id = await service.createStoredValueAsset(
        platformId: 1,
        name: 'overflow',
      );
      for (var i = 0; i < 2; i++) {
        await service.recharge(
          id,
          1,
          paidAmountCents: 100000000000,
          paidCurrency: 'USD',
          cashDirection: 'out',
          fxRateMicros: 7250000,
        );
      }
      await db.customStatement(
        'UPDATE transaction_ledger SET paid_base_cents = ? WHERE asset_id = ?',
        [5000000000000000000, id],
      );
      expect(await service.getTransactions(id), hasLength(2));
      final summary = await service.getPaidSummary();
      expect(summary.exactBaseTotalCents, BigInt.parse('10000000000000000000'));
      expect(await service.exportToCsv(), contains('100000000000000000.00'));
    },
  );

  test(
    'R06 negative subscription contract price is rejected by creation and both importers',
    () async {
      final source = _owner(db);
      await expectLater(
        source.createSubscriptionAsset(
          platformId: 1,
          name: 'contract',
          agreedPriceCents: -1,
        ),
        throwsArgumentError,
      );
      expect(await db.select(db.assetSubscription).get(), isEmpty);
      await source.createSubscriptionAsset(
        platformId: 1,
        name: 'contract',
        agreedPriceCents: 0,
      );
      final doc =
          jsonDecode(await source.exportToJson()) as Map<String, dynamic>;
      (doc['tables']['asset_subscription'] as List)
              .single['agreed_price_cents'] =
          -1;
      final wire = jsonEncode(doc);
      await expectLater(
        _owner(db, 'B').importFromJson(wire),
        throwsFormatException,
      );
      await expectLater(
        _owner(db, 'C').importFromJsonStream(
          Stream.value(utf8.encode(wire)),
          stagingRoot: root,
        ),
        throwsFormatException,
      );
      expect(
        (await db.select(db.assetSubscription).get()).single.agreedPriceCents,
        0,
      );
    },
  );

  test(
    'R07 manual restore rejects an empty candidate before maintenance',
    () async {
      final support = await Directory('${root.path}/support').create();
      messenger.setMockMethodCallHandler(
        _paths,
        (call) async => call.method == 'getApplicationSupportDirectory'
            ? support.path
            : root.path,
      );
      final live = File('${support.path}/OmniPass/omnipass.db');
      await live.parent.create(recursive: true);
      final key = await DatabaseEncryptionService.getOrCreateKey();
      final original = _open(live, key);
      try {
        await _owner(
          original,
        ).createStoredValueAsset(platformId: 1, name: 'do not replace');
      } finally {
        await original.close();
      }
      final bad = await File('${root.path}/empty.db').writeAsBytes([]);
      var checkpointed = false;
      var finalised = false;
      final backup = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => checkpointed = true,
          reopenAndVerify: () async =>
              fail('must not reopen a rejected backup'),
          afterRestore: () async => finalised = true,
        ),
      );
      await expectLater(backup.restoreBackup(bad.path), throwsFormatException);
      expect(checkpointed, isFalse);
      expect(finalised, isFalse);
      expect(await bad.length(), 0);
      expect(await File('${live.path}.restore-state').exists(), isFalse);
      final stillLive = _open(live, key);
      try {
        expect(
          (await stillLive.getAllAssets(userId: 'A')).single.name,
          'do not replace',
        );
      } finally {
        await stillLive.close();
      }
    },
  );

  test(
    'R08 a large A10 receipt remains exportable and round-trips intact',
    () async {
      final service = _owner(db);
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'old points',
        initialPoints: 100,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
      );
      final text = List.filled(512, 'x').join();
      await db.customStatement(
        "WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n < 2200) "
        "INSERT INTO transaction_ledger(asset_id,tx_type,tx_direction,tx_amount,tx_unit,remark) "
        "SELECT ?, 'earn', 'in', 1, '积分', ? FROM seq",
        [id, text],
      );
      final before = await service.exportToFile(stagingRoot: root);
      expect(await File(before.path).length(), greaterThan(1000000));
      expect(jsonDecode(await service.exportToJson()), isA<Map>());
      final preview = (await service.previewPointsReconciliation(id))!;
      expect(preview.isCandidate, isTrue);
      expect(preview.evidenceJson.length, greaterThan(1000000));
      final applied = await service.applyPointsReconciliation(
        PointsReconciliationPlan(
          operationId: 'large-synthetic-receipt',
          preview: preview,
          changes: [PointsReconciliationChange(itemId: item, current: 80)],
        ),
        confirmed: true,
      );
      expect(applied, PointsReconciliationStatus.applied);
      expect((await service.getItems(id)).single.current, 80);
      expect(
        (await db.select(db.pointsReconciliationOperations).get())
            .single
            .evidenceJson
            .length,
        greaterThan(1000000),
      );
      final wire =
          jsonDecode(await service.exportToJson()) as Map<String, dynamic>;
      expect(wire['tables']['points_reconciliation_operations'], hasLength(1));
      final file = await service.exportToFile(stagingRoot: root);
      final restored = await _owner(
        db,
        'B',
      ).importFromJsonStream(File(file.path).openRead(), stagingRoot: root);
      expect(restored.assetCount, 1);
      final archive = (await db.select(db.pointsReconciliationOperations).get())
          .singleWhere((r) => r.userId == 'B');
      expect(
        (jsonDecode(archive.evidenceJson)['ledger'] as List).length,
        greaterThanOrEqualTo(2200),
      );
    },
  );

  test('R01 a password change cancels an in-flight old-token read', () async {
    final backend = _PausedTokenRead();
    SecureStorageService.setBackendForTesting(backend);
    final session = SessionManager(db);
    await session.saveFixtureSession(db, 'A');
    await session.rememberThisDevice('A');
    SessionManager.resetProcessStateForTesting();
    final cold = SessionManager(db);
    backend.pause = true;
    final restoring = cold.tryRememberedSession();
    await backend.entered.future.timeout(const Duration(seconds: 5));
    try {
      await cold.authService.changePassword(
        userId: 'A',
        currentPassword: 'fixture-password',
        newPassword: 'changed-fixture-password',
      );
    } finally {
      backend.release.complete();
    }
    expect(await restoring, isFalse);
    expect(await cold.getCurrentUserId(), isNull);
  });

  test(
    'R02 concurrent initialization cannot split device and password keys',
    () async {
      final first = VaultService();
      final second = VaultService();
      await Future.wait([
        first.setupWithDeviceKey(),
        second.setupWithDeviceKey(),
      ]);
      final cipher = await first.encryptSecret('same data key');
      expect(await second.decryptSecret(cipher), 'same data key');
      await expectLater(
        second.setup('synthetic-new-password'),
        throwsStateError,
      );
      final cold = VaultService();
      expect(await cold.unlockWithDevice(), isTrue);
      expect(await cold.decryptSecret(cipher), 'same data key');
    },
  );

  test(
    'R04 inconsistent rates and base amounts cannot enter through writes or JSON',
    () async {
      final source = _owner(db);
      final id = await source.createStoredValueAsset(
        platformId: 1,
        name: 'FX pair',
      );
      await expectLater(
        source.recharge(
          id,
          1,
          paidAmountCents: 200,
          paidCurrency: 'USD',
          cashDirection: 'out',
          paidBaseCents: 725,
          fxRateMicros: 7250000,
        ),
        throwsArgumentError,
      );
      expect(await source.getTransactions(id), isEmpty);
      await source.recharge(
        id,
        1,
        paidAmountCents: 200,
        paidCurrency: 'USD',
        cashDirection: 'out',
        paidBaseCents: 1450,
        fxRateMicros: 7250000,
      );
      final doc =
          jsonDecode(await source.exportToJson()) as Map<String, dynamic>;
      (doc['tables']['transaction_ledger'] as List).single['paid_base_cents'] =
          725;
      final wire = jsonEncode(doc);
      await expectLater(
        _owner(db, 'B').importFromJson(wire),
        throwsFormatException,
      );
      await expectLater(
        _owner(db, 'C').importFromJsonStream(
          Stream.value(utf8.encode(wire)),
          stagingRoot: root,
        ),
        throwsFormatException,
      );
      expect(await db.getAllAssets(userId: 'B'), isEmpty);
      expect(await db.getAllAssets(userId: 'C'), isEmpty);
    },
  );

  test(
    'R04 historical four-decimal derived rates keep the confirmed base amount',
    () async {
      final source = _owner(db);
      final id = await source.createStoredValueAsset(
        platformId: 1,
        name: 'legacy FX',
      );
      await source.recharge(
        id,
        1,
        paidAmountCents: 100000,
        paidCurrency: 'USD',
        cashDirection: 'out',
        paidBaseCents: 725012,
      );
      final doc =
          jsonDecode(await source.exportToJson()) as Map<String, dynamic>;
      (doc['tables']['transaction_ledger'] as List).single['fx_rate_micros'] =
          7250100;
      final wire = jsonEncode(doc);
      expect(await _owner(db, 'B').importFromJson(wire), 1);
      expect(
        (await _owner(db, 'C').importFromJsonStream(
          Stream.value(utf8.encode(wire)),
          stagingRoot: root,
        )).assetCount,
        1,
      );
      for (final owner in ['B', 'C']) {
        expect(
          (await _owner(db, owner).getPaidSummary()).baseTotalCents,
          725012,
        );
        expect(jsonDecode(await _owner(db, owner).exportToJson()), isA<Map>());
      }
    },
  );

  test(
    'R08 evidence beyond the archive budget leaves items and receipts untouched',
    () async {
      final service = _owner(db);
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'many points',
        initialPoints: 100,
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '分',
        name: 'zero',
      );
      await db.customStatement(
        "WITH RECURSIVE seq(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM seq WHERE n < 2200) "
        "INSERT INTO transaction_ledger(asset_id,tx_type,tx_direction,tx_amount,tx_unit,remark) "
        "SELECT ?, 'earn', 'in', 1, '积分', ? FROM seq",
        [id, 'x' * 4096],
      );
      final preview = (await service.previewPointsReconciliation(id))!;
      expect(preview.evidenceJson.length, greaterThan(8 * 1024 * 1024));
      final status = await service.applyPointsReconciliation(
        PointsReconciliationPlan(
          operationId: 'too-large',
          preview: preview,
          changes: [PointsReconciliationChange(itemId: item, current: 80)],
        ),
        confirmed: true,
      );
      expect(status, PointsReconciliationStatus.archiveTooLarge);
      expect((await service.getItems(id)).single.current, 0);
      expect(await db.select(db.pointsReconciliationOperations).get(), isEmpty);
    },
  );

  test('R09 future physical backup is rejected without rewriting it', () async {
    final file = File('${root.path}/future.db');
    final future = _open(file, _fixtureKey);
    try {
      await _owner(
        future,
      ).createStoredValueAsset(platformId: 1, name: 'future');
      await future.customStatement(
        'ALTER TABLE asset_base ADD COLUMN future_data TEXT',
      );
      await future.customStatement(
        'PRAGMA user_version=${AppDatabase.schemaVersionValue + 1}',
      );
    } finally {
      await future.close();
    }
    final bytes = await file.readAsBytes();
    await expectLater(
      verifyDatabaseCandidate(file, _fixtureKey),
      throwsFormatException,
    );
    expect(await file.readAsBytes(), bytes);
    final raw = sqlite.sqlite3.open(file.path);
    try {
      DatabaseEncryptionService.applyKey(raw, _fixtureKey);
      expect(raw.userVersion, AppDatabase.schemaVersionValue + 1);
      expect(raw.select('SELECT future_data FROM asset_base'), hasLength(1));
    } finally {
      raw.close();
    }
  });
}
