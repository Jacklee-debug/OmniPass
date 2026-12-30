// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:async';
import 'support/historical_transfer_fixture.dart';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/money/amount_input.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/security/vault_service.dart';
import 'package:omnipass/core/storage/app_paths.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/vault_gate.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';
import 'package:omnipass/services/asset_credential_service.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/notification_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sql;

import 'support/auth_secure_storage_backend.dart';
import 'support/authenticated_fixture.dart';
import 'support/temp_workspace.dart';

const _key = 'synthetic-audit-db-key';
const _oldPassword = 'synthetic-old-password';
const _newPassword = 'synthetic-new-password';

Object? _sortJsonKeys(Object? value) {
  if (value is Map<String, dynamic>) {
    final keys = value.keys.toList()..sort();
    return {for (final key in keys) key: _sortJsonKeys(value[key])};
  }
  if (value is List) return value.map(_sortJsonKeys).toList();
  return value;
}

class _FailBeforeKeyPublication extends VaultService {
  bool armed = false;

  @override
  Future<void> commitRotation(VaultRotation rotation) async {
    if (!armed) return super.commitRotation(rotation);
    throw StateError('synthetic failure before key publication');
  }
}

class _PauseRememberedRead extends MockSecureStorageBackend {
  final entered = Completer<void>();
  final resume = Completer<void>();
  bool armed = false;

  @override
  Future<String?> read(String key) async {
    if (armed && key == 'remembered_session:A') {
      armed = false;
      entered.complete();
      await resume.future;
    }
    return super.read(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory root;
  late MockSecureStorageBackend secrets;

  AssetService owner(String id, {AppDatabase? database}) =>
      AssetService(database ?? db, currentUserId: () async => id);
  AssetCredentialService credentials(String id, VaultService vault) =>
      AssetCredentialService(db, vault: vault, currentUserId: () async => id);

  setUp(() async {
    db = AppDatabase.test(NativeDatabase.memory());
    root = await createTestDirectory('full-audit-20261109-');
    SharedPreferences.setMockInitialValues({});
    secrets = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(secrets);
    SessionManager.resetProcessStateForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async =>
              call.method == 'pendingNotificationRequests' ? <dynamic>[] : null,
        );
  });

  tearDown(() async {
    SessionManager.resetProcessStateForTesting();
    SecureStorageService.resetBackendForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          null,
        );
    await db.close();
    await root.delete(recursive: true);
  });

  test(
    'D01 location resolution preserves committed encrypted WAL rows',
    () async {
      final documents = await Directory('${root.path}/documents').create();
      final support = await Directory('${root.path}/support').create();
      final writerFile = File('${root.path}/writer.db');
      final writer = sql.sqlite3.open(writerFile.path);
      final legacy = File('${documents.path}/omnipass.db');
      try {
        DatabaseEncryptionService.applyKey(writer, _key);
        writer.execute('CREATE TABLE fixture(value TEXT)');
        writer.execute("INSERT INTO fixture VALUES('checkpointed')");
        writer.execute('PRAGMA journal_mode=WAL');
        writer.execute('PRAGMA wal_autocheckpoint=0');
        writer.execute("INSERT INTO fixture VALUES('committed-in-wal')");
        expect(writer.select('SELECT * FROM fixture'), hasLength(2));
        for (final suffix in ['', '-wal', '-shm']) {
          await File('${writerFile.path}$suffix').copy('${legacy.path}$suffix');
        }
      } finally {
        writer.close();
      }

      final moved = await resolveDatabaseFile(
        documentsDir: documents,
        supportDir: support,
      );
      expect(moved.path, legacy.path);
      DatabaseEncryptionService.verifyEncryptedDatabase(moved, _key);
      final reader = sql.sqlite3.open(moved.path);
      try {
        DatabaseEncryptionService.applyKey(reader, _key);
        expect(
          reader.select('SELECT value FROM fixture').map((r) => r['value']),
          ['checkpointed', 'committed-in-wal'],
        );
      } finally {
        reader.close();
      }
    },
  );

  test(
    'D01 location resolution preserves pending restore with no legacy main',
    () async {
      final documents = await Directory('${root.path}/documents').create();
      final support = await Directory('${root.path}/support').create();
      final legacy = File('${documents.path}/omnipass.db');
      final saved = File('${legacy.path}.restore-old');
      final raw = sql.sqlite3.open(saved.path);
      try {
        DatabaseEncryptionService.applyKey(raw, _key);
        raw.execute('CREATE TABLE fixture(value TEXT)');
        raw.execute("INSERT INTO fixture VALUES('original')");
      } finally {
        raw.close();
      }
      final state = File('${legacy.path}.restore-state');
      await state.writeAsString(
        '{"version":1,"committed":false,"originals":[""]}',
      );
      final result = await resolveDatabaseFile(
        documentsDir: documents,
        supportDir: support,
      );
      await DatabaseEncryptionService.ensureEncryptedDatabase(result, _key);
      expect(result.path, legacy.path);
      expect(await result.exists(), isTrue);
      expect(await saved.exists(), isFalse);
      expect(await state.exists(), isFalse);
    },
  );

  test(
    'D02 password rotation preserves other accounts and old ciphertext',
    () async {
      final vault = VaultService();
      await vault.setup(_oldPassword);
      final a = credentials('A', vault);
      final b = credentials('B', vault);
      final assetA = await owner(
        'A',
      ).createStoredValueAsset(platformId: 1, name: 'A');
      final assetB = await owner(
        'B',
      ).createStoredValueAsset(platformId: 1, name: 'B');
      await a.add(
        assetId: assetA,
        kind: 'password',
        value: 'synthetic-A-secret',
        isSecret: true,
      );
      await b.add(
        assetId: assetB,
        kind: 'password',
        value: 'synthetic-B-secret',
        isSecret: true,
      );
      final oldSnapshot = (await a.listFor(assetA)).single;
      final oldB = (await b.listFor(assetB)).single;
      expect(await b.reveal(oldB), 'synthetic-B-secret');

      expect(await a.rotateMasterPassword(_oldPassword, _newPassword), isTrue);
      final restarted = VaultService();
      expect(await restarted.unlock(_oldPassword), isFalse);
      expect(await restarted.unlock(_newPassword), isTrue);
      final reopenedA = credentials('A', restarted);
      final reopenedB = credentials('B', restarted);
      expect(
        await reopenedA.reveal((await reopenedA.listFor(assetA)).single),
        'synthetic-A-secret',
      );
      final newB = (await reopenedB.listFor(assetB)).single;
      expect(newB.value, oldB.value);
      expect(await reopenedB.reveal(newB), 'synthetic-B-secret');
      expect(
        await restarted.decryptSecret(oldSnapshot.value),
        'synthetic-A-secret',
      );
      expect((await reopenedA.listFor(assetA)).single.value, oldSnapshot.value);
    },
  );

  test(
    'D02 failed password envelope publication keeps old password and ciphertext',
    () async {
      final vault = _FailBeforeKeyPublication();
      await vault.setup(_oldPassword);
      vault.armed = true;
      final svc = credentials('A', vault);
      final asset = await owner(
        'A',
      ).createStoredValueAsset(platformId: 1, name: 'A');
      await svc.add(
        assetId: asset,
        kind: 'password',
        value: 'synthetic-secret',
        isSecret: true,
      );
      final before = (await svc.listFor(asset)).single.value;
      await expectLater(
        svc.rotateMasterPassword(_oldPassword, _newPassword),
        throwsStateError,
      );
      final after = (await svc.listFor(asset)).single;
      expect(after.value, before);
      final cold = VaultService();
      expect(await cold.unlock(_newPassword), isFalse);
      expect(await cold.unlock(_oldPassword), isTrue);
      expect(await cold.decryptSecret(after.value), 'synthetic-secret');
    },
  );

  test('D03 clear and account deletion both remove credential rows', () async {
    final session = SessionManager(db);
    await session.saveFixtureSession(db, 'A');
    await session.saveFixtureSession(db, 'B');
    for (final id in ['A', 'B']) {
      final asset = await owner(
        id,
      ).createStoredValueAsset(platformId: 1, name: id);
      await credentials(
        id,
        VaultService(),
      ).add(assetId: asset, kind: 'account', value: 'synthetic-$id');
    }
    await session.authService.clearUserData('A');
    await session.authService.deleteAccount(
      userId: 'B',
      password: 'fixture-password',
    );
    expect(await db.getAllAssets(userId: 'A'), isEmpty);
    expect(await db.getUserById('B'), isNull);
    expect(await db.select(db.assetCredential).get(), isEmpty);
  });

  test('D03 credential add rejects foreign or nonexistent parent', () async {
    final asset = await owner(
      'A',
    ).createStoredValueAsset(platformId: 1, name: 'A');
    final b = credentials('B', VaultService());
    await expectLater(
      b.add(assetId: asset, kind: 'account', value: 'cross-owner'),
      throwsStateError,
    );
    await expectLater(
      b.add(assetId: 999999, kind: 'account', value: 'orphan'),
      throwsStateError,
    );
    expect(await db.select(db.assetCredential).get(), isEmpty);
  });

  for (final type in ['duration', 'ticket']) {
    test('D04 valid $type item survives both JSON round trips', () async {
      final service = owner('A');
      final asset = await service.createStoredValueAsset(
        platformId: 1,
        name: type,
      );
      await service.addItem(
        assetId: asset,
        itemType: type,
        name: type,
        unit: type == 'duration' ? '小时' : '张',
        baseline: 3,
        current: 2,
      );
      expect((await service.getItems(asset)).single.itemType, type);
      expect(await owner('B').importFromJson(await service.exportToJson()), 1);
      final file = await service.exportToFile(stagingRoot: root);
      final imported = await owner(
        'C',
      ).importFromJsonStream(File(file.path).openRead(), stagingRoot: root);
      expect(imported.assetCount, 1);
      for (final id in ['B', 'C']) {
        final restored = (await db.getAllAssets(userId: id)).single;
        expect((await owner(id).getItems(restored.id)).single.itemType, type);
      }
    });
  }

  test('D05 both importers support genuine schema20 rows', () async {
    final source = owner('source');
    final asset = await source.createStoredValueAsset(
      platformId: 1,
      name: 'old',
    );
    await source.addItem(
      assetId: asset,
      itemType: 'balance',
      name: 'old',
      unit: '元',
      current: 1,
    );
    final document =
        jsonDecode(await source.exportToJson()) as Map<String, dynamic>;
    useHistoricalTransferSchema(document, 20);
    final text = jsonEncode(document);
    expect(await owner('B').importFromJson(text), 1);
    final imported = await owner(
      'C',
    ).importFromJsonStream(Stream.value(utf8.encode(text)), stagingRoot: root);
    expect(imported.assetCount, 1);
    for (final id in ['B', 'C']) {
      final restored = (await db.getAllAssets(userId: id)).single;
      expect(
        (await owner(id).getItems(restored.id)).single.termInherited,
        isFalse,
      );
    }
  });

  test('D06 both JSON importers reject invalid cash and FX rows', () async {
    final source = owner('source');
    final asset = await source.createStoredValueAsset(
      platformId: 1,
      name: 'valid',
    );
    await source.recharge(asset, 1, paidAmountCents: 100, cashDirection: 'out');
    final document =
        jsonDecode(await source.exportToJson()) as Map<String, dynamic>;
    final row =
        (document['tables']['transaction_ledger'] as List).single as Map;
    row['paid_amount_cents'] = -100;
    row['paid_base_cents'] = -100;
    row['fx_rate_micros'] = -1;
    final text = jsonEncode(document);
    final invalid = throwsA(isA<FormatException>());
    await expectLater(owner('B').importFromJson(text), invalid);
    await expectLater(
      owner('C').importFromJsonStream(
        Stream.value(utf8.encode(text)),
        stagingRoot: root,
      ),
      invalid,
    );
    for (final id in ['B', 'C']) {
      expect(await db.getAllAssets(userId: id), isEmpty);
      final summary = await owner(id).getPaidSummary();
      expect(summary.knownByCurrency, isEmpty);
      expect(summary.baseTotalCents, 0);
    }
  });

  test('D07 v19 CNY amounts stay in CNY aggregate after upgrade', () async {
    final file = File('${root.path}/v19.db');
    final fresh = AppDatabase.test(NativeDatabase(file));
    try {
      final service = owner('A', database: fresh);
      final asset = await service.createStoredValueAsset(
        platformId: 1,
        name: 'old',
      );
      await service.recharge(
        asset,
        200,
        paidAmountCents: 20000,
        cashDirection: 'out',
      );
    } finally {
      await fresh.close();
    }
    final raw = sql.sqlite3.open(file.path);
    try {
      raw.execute('ALTER TABLE transaction_ledger DROP COLUMN paid_base_cents');
      raw.execute('ALTER TABLE transaction_ledger DROP COLUMN fx_rate_micros');
      raw.execute('ALTER TABLE asset_items DROP COLUMN term_inherited');
      raw.userVersion = 19;
    } finally {
      raw.close();
    }
    final reopened = AppDatabase.test(NativeDatabase(file));
    try {
      final summary = await owner('A', database: reopened).getPaidSummary();
      expect(summary.knownByCurrency['CNY'], 20000);
      expect(summary.baseTotalCents, 20000);
      expect(summary.unconvertedCount, 0);
    } finally {
      await reopened.close();
    }
  });

  test('D08 Android-style delivery failure cleans plaintext staging', () async {
    final source = owner('A');
    await source.createStoredValueAsset(
      platformId: 1,
      name: 'synthetic-private',
    );
    final stage = await Directory('${root.path}/stage').create();
    final adapter = SettingsTransferAdapter(
      assetService: source,
      stagingRoot: () async => stage,
      chooseMobileDestination: (_) async => 'content://test/export',
      writeMobileFile: (_, _) async =>
          throw PlatformException(code: 'saf_write'),
    );
    await expectLater(
      adapter.exportToMobileFile('audit.json'),
      throwsA(isA<PlatformException>()),
    );
    final residue = await stage
        .list(recursive: true)
        .where((e) => e is File && e.path.endsWith('.json'))
        .toList();
    expect(residue, isEmpty);
  });

  test(
    'D08 simulated Android chooser cannot deliver after lease invalidates',
    () async {
      final source = owner('A');
      await source.createStoredValueAsset(
        platformId: 1,
        name: 'synthetic-private',
      );
      final stage = await Directory('${root.path}/stage').create();
      final dest = File('${root.path}/delivered.json');
      final adapter = SettingsTransferAdapter(
        assetService: source,
        stagingRoot: () async => stage,
        chooseMobileDestination: (_) async {
          SessionNotificationAction.invalidate();
          return dest.path;
        },
        writeMobileFile: (_, path) async {
          await File(path).copy(dest.path);
        },
      );
      await expectLater(
        adapter.exportToMobileFile('audit.json'),
        throwsA(anything),
      );
      expect(await dest.exists(), isFalse);
      expect(await stage.list().toList(), isEmpty);
    },
  );

  test(
    'D09 secure delete failure still revokes remembered access on logout',
    () async {
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      await session.rememberThisDevice('A');
      secrets.deleteError = StateError('synthetic secure-store failure');
      await session.logout();
      expect(
        (await SharedPreferences.getInstance()).getString('remembered_user_id'),
        isNull,
      );
      SessionManager.resetProcessStateForTesting();
      final cold = SessionManager(db);
      expect(await cold.tryRememberedSession(), isFalse);
      expect(await cold.getCurrentUserId(), isNull);
    },
  );

  test('D10 amount parser rejects oversized decimals without throwing', () {
    expect(AmountInput.parse('999999999999999999999999').isInvalid, isTrue);
    expect(AmountInput.parse('92233720368547758.99').isInvalid, isTrue);
  });

  test('D11 foreign payment direction-only edit preserves FX pair', () async {
    final service = owner('A');
    final asset = await service.createStoredValueAsset(
      platformId: 1,
      name: 'foreign',
    );
    await service.recharge(
      asset,
      1,
      paidAmountCents: 100,
      paidCurrency: 'USD',
      fxRateMicros: 7250000,
      cashDirection: 'out',
    );
    final event = (await service.getTransactions(asset)).single;
    expect(event.paidBaseCents, 725);
    await service.updatePaymentEvent(event.id, cashDirection: 'in');
    final updated = (await service.getTransactions(asset)).single;
    expect(updated.cashDirection, 'in');
    expect(updated.paidBaseCents, event.paidBaseCents);
    expect(updated.fxRateMicros, event.fxRateMicros);
  });

  test(
    'D12 renewing an earlier item preserves a later inherited expiry',
    () async {
      final service = owner('A');
      final today = DateTime.now();
      final oldInherited = DateTime(today.year, today.month, today.day + 90);
      final oldIndependent = DateTime(today.year, today.month, today.day + 2);
      final renewed = DateTime(today.year, today.month, today.day + 14);
      final asset = await service.createStoredValueAsset(
        platformId: 1,
        name: 'mixed terms',
        effectiveUntil: oldInherited,
      );
      final independent = await service.addItem(
        assetId: asset,
        itemType: 'balance',
        name: 'independent',
        unit: '元',
        current: 5,
        expiresAt: oldIndependent,
      );
      final inherited = await service.addItem(
        assetId: asset,
        itemType: 'balance',
        name: 'inherited',
        unit: '元',
        current: 8,
        expiresAt: oldInherited,
        termInherited: true,
      );
      await service.renewAssetExpiry(
        asset,
        renewed,
        itemId: independent,
        expectedExpiresAt: oldIndependent,
      );
      final item = (await service.getItems(
        asset,
      )).singleWhere((it) => it.id == inherited);
      expect(item.expiresAt, oldInherited);
      expect(
        (await service.getItems(
          asset,
        )).singleWhere((it) => it.id == independent).expiresAt,
        renewed,
      );
    },
  );

  test('D13 overdue reminders cannot displace all upcoming reminders', () {
    final now = DateTime(2030, 6, 20, 8);
    final input = [
      for (var id = 1; id <= 60; id++)
        ExpiringAssetRef(
          assetId: id,
          name: 'overdue',
          expireAt: DateTime(2030, 6, 19),
        ),
      ExpiringAssetRef(
        assetId: 61,
        name: 'upcoming',
        expireAt: DateTime(2030, 6, 22),
      ),
    ];
    final capped = buildReminderPlans(
      assets: input,
      days: 3,
      now: now,
      plannedFireAts: {},
    );
    final uncapped = buildReminderPlans(
      assets: input,
      days: 3,
      now: now,
      plannedFireAts: {},
      maxPlans: 1000,
    );
    expect(uncapped.any((r) => r.assetId == 61), isTrue);
    expect(capped, hasLength(60));
    expect(capped.any((r) => r.assetId == 61), isTrue);
  });

  test(
    'D14 slow remembered A cannot replace a newer password login by B',
    () async {
      final backend = _PauseRememberedRead();
      SecureStorageService.setBackendForTesting(backend);
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      await session.rememberThisDevice('A');
      SessionManager.resetProcessStateForTesting();
      final cold = SessionManager(db);
      backend.armed = true;
      final pending = cold.tryRememberedSession();
      await backend.entered.future.timeout(const Duration(seconds: 5));
      try {
        await cold.saveFixtureSession(db, 'B');
        await cold.rememberThisDevice('B');
        expect(await cold.getCurrentUserId(), 'B');
      } finally {
        backend.resume.complete();
      }
      expect(await pending, isFalse);
      expect(await cold.getCurrentUserId(), 'B');
    },
  );

  testWidgets('D15 password-every-view gate prompts even with a cached key', (
    tester,
  ) async {
    final vault = VaultService();
    await tester.runAsync(() async {
      await vault.setupWithDeviceKey();
      await vault.setPasswordForExisting(_oldPassword);
      await vault.setRequirePassword(true);
      expect(await vault.unlock(_oldPassword), isTrue);
    });
    expect(vault.requirePassword, isTrue);
    bool? allowed;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [vaultServiceProvider.overrideWithValue(vault)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) {
                return TextButton(
                  onPressed: () async {
                    allowed = await ensureVaultUnlocked(context, ref);
                  },
                  child: const Text('probe'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('probe'));
    await tester.pumpAndSettle();
    expect(allowed, isNull);
    expect(find.text('解锁密码'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(allowed, isFalse);
  });

  test('D16 overflowing decimal input is rejected', () {
    final parsed = AmountInput.parse('184467440737095516.17');
    expect(parsed.isInvalid, isTrue);
    expect(parsed.cents, isNull);
  });

  test('D16 large FX calculation keeps exact cents', () async {
    final service = owner('A');
    final asset = await service.createStoredValueAsset(
      platformId: 1,
      name: 'FX',
    );
    await service.recharge(
      asset,
      1,
      paidAmountCents: 100000000000,
      paidCurrency: 'USD',
      fxRateMicros: 1000000000,
      cashDirection: 'out',
    );
    final row = (await service.getTransactions(asset)).single;
    expect(row.paidBaseCents, 100000000000000);
  });

  test(
    'D17 credential reveal rejects an A row after a real switch to B',
    () async {
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'A');
      final vault = VaultService();
      await vault.setupWithDeviceKey();
      final service = AssetCredentialService(
        db,
        vault: vault,
        currentUserId: () async => (await session.getCurrentUserId())!,
      );
      final asset = await owner(
        'A',
      ).createStoredValueAsset(platformId: 1, name: 'A');
      await service.add(
        assetId: asset,
        kind: 'password',
        value: 'synthetic-A-only',
        isSecret: true,
      );
      final stale = (await service.listFor(asset)).single;
      await session.saveFixtureSession(db, 'B');
      expect(await session.getCurrentUserId(), 'B');
      expect(await service.listFor(asset), isEmpty);
      await expectLater(
        service.reveal(stale),
        throwsA(isA<ExpiredBusinessIntent>()),
      );
    },
  );

  test(
    'D18 stale payment edit cannot overwrite a newer FX-only correction',
    () async {
      final service = owner('A');
      final asset = await service.createStoredValueAsset(
        platformId: 1,
        name: 'FX',
      );
      await service.recharge(
        asset,
        1,
        paidAmountCents: 100,
        paidCurrency: 'USD',
        fxRateMicros: 7250000,
        cashDirection: 'out',
      );
      final initial = (await service.getTransactions(asset)).single;
      final snapshot = PaymentEventSnapshot.fromRow(initial);
      await service.updatePaymentEvent(
        initial.id,
        paidBaseCents: 800,
        expected: snapshot,
      );
      expect((await service.getTransactions(asset)).single.paidBaseCents, 800);
      await expectLater(
        service.updatePaymentEvent(
          initial.id,
          paidBaseCents: 700,
          expected: snapshot,
        ),
        throwsStateError,
      );
      expect((await service.getTransactions(asset)).single.paidBaseCents, 800);
    },
  );

  test('D19 a v20 A10 receipt survives both v21 round trips', () async {
    final service = owner('A');
    final asset = await service.createPointsAsset(
      platformId: 1,
      name: 'legacy points',
      initialPoints: 100,
    );
    final item = await service.addItem(
      assetId: asset,
      itemType: 'points',
      unit: '分',
      name: 'zero',
    );
    final preview = (await service.previewPointsReconciliation(asset))!;
    final result = await service.applyPointsReconciliation(
      PointsReconciliationPlan(
        operationId: 'synthetic-v20-receipt',
        preview: preview,
        changes: [PointsReconciliationChange(itemId: item, current: 80)],
      ),
      confirmed: true,
    );
    expect(result, PointsReconciliationStatus.applied);
    expect(await service.exportToJson(), contains('synthetic-v20-receipt'));
    final receipt =
        (await db.select(db.pointsReconciliationOperations).get()).single;
    final evidence = jsonDecode(receipt.evidenceJson) as Map<String, dynamic>;
    expect(evidence['schemaVersion'], 14);
    for (final row in evidence['items'] as List) {
      (row as Map).remove('term_inherited');
    }
    // v20 evidence predates the explicit legacy-source marker introduced in v23.
    // Strip it as well so this fixture is a coherent historical schema.
    for (final row in evidence['extensions'] as List) {
      (row as Map).remove('legacy_source');
    }
    final legacyEvidence = jsonEncode(_sortJsonKeys(evidence));
    final plan = jsonDecode(receipt.planJson) as Map<String, dynamic>;
    plan['digest'] = sha256.convert(utf8.encode(legacyEvidence)).toString();
    await db.customStatement(
      'UPDATE points_reconciliation_operations '
      'SET evidence_json = ?, plan_json = ? WHERE id = ?',
      [legacyEvidence, jsonEncode(_sortJsonKeys(plan)), receipt.id],
    );
    expect((await service.getItems(asset)).single.current, 80);
    expect(await owner('B').importFromJson(await service.exportToJson()), 1);
    final artifact = await service.exportToFile(stagingRoot: root);
    final imported = await owner(
      'C',
    ).importFromJsonStream(File(artifact.path).openRead(), stagingRoot: root);
    expect(imported.assetCount, 1);
    expect(
      (await db.select(db.pointsReconciliationOperations).get()).map(
        (r) => r.userId,
      ),
      unorderedEquals(['A', 'B', 'C']),
    );
    expect((await service.getItems(asset)).single.current, 80);
  });
}
