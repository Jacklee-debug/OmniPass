import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/security/vault_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/features/asset/presentation/asset_credential_section.dart';
import 'package:omnipass/services/asset_credential_service.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final updating in [false, true]) {
    test(
      'protected ${updating ? 'update' : 'insert'} cannot commit after lock',
      () async {
        SharedPreferences.setMockInitialValues({});
        SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
        addTearDown(SecureStorageService.resetBackendForTesting);
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final vault = VaultService();
        await vault.setupWithDeviceKey();
        final asset = await AssetService(
          db,
          currentUserId: () async => 'A',
        ).createStoredValueAsset(platformId: 1, name: 'test');
        final originalService = AssetCredentialService(
          db,
          vault: vault,
          currentUserId: () async => 'A',
        );
        if (updating) {
          await originalService.add(
            assetId: asset,
            kind: 'apiKey',
            value: 'original-secret',
          );
        }
        final before = await db.select(db.assetCredential).get();
        var reads = 0;
        final service = AssetCredentialService(
          db,
          vault: vault,
          currentUserId: () async {
            if (++reads == 3) {
              vault.lock();
              expect(await vault.unlockWithDevice(), isTrue);
            }
            return 'A';
          },
        );
        final write = updating
            ? service.updateValue(before.single.id, value: 'pending-secret')
            : service.add(
                assetId: asset,
                kind: 'apiKey',
                value: 'pending-secret',
              );
        await expectLater(write, throwsA(isA<VaultLockedException>()));
        expect(reads, 3);
        expect(await db.select(db.assetCredential).get(), before);
      },
    );
  }

  test(
    'protected write is rolled back when the native commit waits for lock',
    () async {
      SharedPreferences.setMockInitialValues({});
      SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
      addTearDown(SecureStorageService.resetBackendForTesting);
      final boundary = _CredentialCommitBoundary();
      final db = AppDatabase.test(
        NativeDatabase.memory().interceptWith(boundary),
      );
      addTearDown(db.close);
      final vault = VaultService();
      await vault.setupWithDeviceKey();
      final asset = await AssetService(
        db,
        currentUserId: () async => 'A',
      ).createStoredValueAsset(platformId: 1, name: 'fixture');
      final service = AssetCredentialService(
        db,
        vault: vault,
        currentUserId: () async => 'A',
      );
      boundary.beforeCommit = vault.lock;
      await expectLater(
        service.add(assetId: asset, kind: 'password', value: 'fixture-secret'),
        throwsA(isA<VaultLockedException>()),
      );
      expect(await db.select(db.assetCredential).get(), isEmpty);
      expect(await vault.unlockWithDevice(), isTrue);
      await service.add(
        assetId: asset,
        kind: 'password',
        value: 'fixture-secret',
      );
      expect(
        await service.reveal((await service.listFor(asset)).single),
        'fixture-secret',
      );
    },
  );

  testWidgets('locked credential editor clears draft and rejects old save', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    addTearDown(SecureStorageService.resetBackendForTesting);
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final vault = VaultService();
    await vault.setupWithDeviceKey();
    final asset = await AssetService(
      db,
      currentUserId: () async => 'A',
    ).createStoredValueAsset(platformId: 1, name: 'fixture');
    final service = AssetCredentialService(
      db,
      vault: vault,
      currentUserId: () async => 'A',
    );
    await service.add(assetId: asset, kind: 'apiKey', value: 'original-key');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          isProProvider.overrideWithValue(true),
          vaultServiceProvider.overrideWithValue(vault),
          assetCredentialServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          home: Scaffold(body: AssetCredentialSection(assetId: asset)),
        ),
      ),
    );
    await tester.tap(find.text('账号与访问'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('API Key'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.last, 'unsaved-key');
    final save = tester
        .widget<TextButton>(find.widgetWithText(TextButton, '保存'))
        .onPressed!;
    vault.lock();
    save();
    await tester.pumpAndSettle();
    expect(fields, findsNothing);
    expect(find.text('保险箱已锁定，请重新解锁'), findsOneWidget);
    expect(await vault.unlockWithDevice(), isTrue);
    save();
    await tester.pumpAndSettle();
    expect(fields, findsNothing);
    expect(
      await service.reveal((await service.listFor(asset)).single),
      'original-key',
    );
  });

  test(
    'typed commands reject an asset of the wrong kind without writing',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = AssetService(db, currentUserId: () async => 'A');
      final points = await service.createPointsAsset(
        platformId: 1,
        name: 'points',
        initialPoints: 200,
      );
      final balance = await service.createStoredValueAsset(
        platformId: 1,
        name: 'balance',
        initialBalance: 200,
      );
      final before = await db.select(db.assetBase).get();
      final ledger = await db.select(db.transactionLedger).get();
      final receipts = await db.select(db.commandReceipt).get();
      for (final action in [
        () => service.earnPoints(balance, 10, operationId: 'wrong-earn'),
        () => service.redeemPoints(balance, 10, operationId: 'wrong-redeem'),
        () => service.recharge(
          points,
          10,
          operationId: 'wrong-recharge',
          cashDirection: 'out',
          paidAmountCents: 1000,
        ),
        () => service.consume(points, 10, operationId: 'wrong-consume'),
      ]) {
        await expectLater(action(), throwsStateError);
      }
      expect(await db.select(db.assetBase).get(), before);
      expect(await db.select(db.transactionLedger).get(), ledger);
      expect(await db.select(db.commandReceipt).get(), receipts);
      await service.earnPoints(points, 10, operationId: 'wrong-earn');
      await service.recharge(
        balance,
        10,
        operationId: 'wrong-recharge',
        cashDirection: 'out',
        paidAmountCents: 1000,
      );
      await service.redeemPoints(points, 10);
      await service.consume(balance, 10);
      expect((await service.getAssetDetail(points))!.asset.remainingValue, 200);
      expect(
        (await service.getAssetDetail(balance))!.asset.remainingValue,
        200,
      );
    },
  );

  test(
    'manual backup cannot publish after its initiating session expires',
    () async {
      SharedPreferences.setMockInitialValues({});
      SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
      addTearDown(SecureStorageService.resetBackendForTesting);
      final root = await Directory.systemTemp.createTemp('op-manual-backup-');
      addTearDown(() => root.delete(recursive: true));
      final support = await Directory('${root.path}/support').create();
      final live = File('${support.path}/OmniPass/omnipass.db');
      await live.parent.create();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      messenger.setMockMethodCallHandler(
        paths,
        (call) async => call.method == 'getApplicationSupportDirectory'
            ? support.path
            : root.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
      final key = await DatabaseEncryptionService.getOrCreateKey();
      final db = AppDatabase.test(
        NativeDatabase(
          live,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      await db.customSelect('SELECT 1').getSingle();
      await db.close();
      final backupDir = await Directory('${root.path}/backups').create();
      var revoke = true;
      var reopens = 0;
      var finishes = 0;
      final backup = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {
            if (revoke) SessionNotificationAction.invalidate();
          },
          reopenAndVerify: () async => reopens++,
          finishMaintenance: () async => finishes++,
        ),
      );
      await backup.setBackupDirOverride(backupDir.path);
      await expectLater(
        backup.createBackup(),
        throwsA(isA<ExpiredBusinessIntent>()),
      );
      expect(await backupDir.list().toList(), isEmpty);
      expect(reopens, 1);
      expect(finishes, 1);
      revoke = false;
      expect(await File(await backup.createBackup()).exists(), isTrue);
    },
  );

  test(
    'encrypted restore candidate rejects credential owner mismatch or orphan',
    () async {
      SharedPreferences.setMockInitialValues({});
      SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
      addTearDown(SecureStorageService.resetBackendForTesting);
      final root = await Directory.systemTemp.createTemp(
        'op-credential-candidate-',
      );
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/candidate.db');
      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open() => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      final db = open();
      final asset = await AssetService(
        db,
        currentUserId: () async => 'A',
      ).createStoredValueAsset(platformId: 1, name: 'test');
      await db
          .into(db.assetCredential)
          .insert(
            AssetCredentialCompanion.insert(
              userId: 'A',
              assetId: asset,
              kind: 'account',
              value: 'fixture-account',
            ),
          );
      await db.close();
      await verifyDatabaseCandidate(file, key);
      for (final (owner, assetId) in [('B', asset), ('A', asset + 1)]) {
        final editing = open();
        await editing.customStatement(
          'UPDATE asset_credential SET user_id=?, asset_id=?',
          [owner, assetId],
        );
        await editing.close();
        await expectLater(
          verifyDatabaseCandidate(file, key),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          verifyDatabaseCandidateStructure(file, key: key),
          throwsA(isA<FormatException>()),
        );
      }
    },
  );

  test('encrypted restore rejects an unreadable ledger value', () async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    addTearDown(SecureStorageService.resetBackendForTesting);
    final root = await Directory.systemTemp.createTemp('op-ledger-candidate-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/candidate.db');
    final key = await DatabaseEncryptionService.getOrCreateKey();
    AppDatabase open() => AppDatabase.test(
      NativeDatabase(
        file,
        setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
      ),
    );
    final db = open();
    final service = AssetService(db, currentUserId: () async => 'A');
    final asset = await service.createStoredValueAsset(
      platformId: 1,
      name: 'fixture',
      initialBalance: 10,
    );
    await service.recharge(asset, 20);
    await db.close();
    await verifyDatabaseCandidate(file, key);
    final damaged = open();
    await damaged.customStatement(
      "UPDATE transaction_ledger SET tx_amount='not-a-quantity'",
    );
    await expectLater(
      AssetService(
        damaged,
        currentUserId: () async => 'A',
      ).getAssetDetail(asset),
      throwsA(isA<TypeError>()),
    );
    await damaged.close();
    DatabaseEncryptionService.verifyEncryptedDatabase(file, key);
    await expectLater(
      verifyDatabaseCandidate(file, key),
      throwsA(isA<FormatException>()),
    );
    await expectLater(
      verifyDatabaseCandidateStructure(file, key: key),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'password mode retries removing a device key after interrupted cleanup',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = MockSecureStorageBackend();
      SecureStorageService.setBackendForTesting(storage);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final vault = VaultService();
      await vault.setup('fixture-password');
      final encrypted = await vault.encryptSecret('fixture-credential');

      storage.deleteError = StateError('synthetic secure storage failure');
      await expectLater(vault.setRequirePassword(true), throwsStateError);
      final reopened = VaultService();
      expect(await reopened.unlockWithDevice(), isFalse);
      expect(storage.values['vault_dek'], isNotNull);
      expect(await reopened.unlock('fixture-password'), isTrue);
      expect(await reopened.decryptSecret(encrypted), 'fixture-credential');

      storage.deleteError = null;
      expect(await VaultService().unlock('wrong-password'), isFalse);
      expect(storage.values['vault_dek'], isNotNull);
      final cold = VaultService();
      expect(await cold.unlock('fixture-password'), isTrue);
      expect(storage.values['vault_dek'], isNull);
      expect(await cold.decryptSecret(encrypted), 'fixture-credential');
    },
  );
}

final class _CredentialCommitBoundary extends QueryInterceptor {
  void Function()? beforeCommit;

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    final hook = beforeCommit;
    beforeCommit = null;
    hook?.call();
    await inner.send();
  }
}
