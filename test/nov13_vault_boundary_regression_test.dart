// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/security/vault_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/asset_credential_section.dart';
import 'package:omnipass/features/asset/presentation/vault_gate.dart';
import 'package:omnipass/services/asset_credential_service.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late VaultService vault;
  late AssetCredentialService credentials;
  late MockSecureStorageBackend storage;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    storage = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(storage);
    db = AppDatabase.test(NativeDatabase.memory());
    vault = VaultService();
    credentials = AssetCredentialService(
      db,
      currentUserId: () async => 'A',
      vault: vault,
    );
  });
  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
  });

  Widget host(Widget child) => ProviderScope(
    overrides: [
      isProProvider.overrideWithValue(true),
      assetCredentialServiceProvider.overrideWithValue(credentials),
      vaultServiceProvider.overrideWithValue(vault),
    ],
    child: MaterialApp(home: Scaffold(body: child)),
  );

  testWidgets(
    'V11 lock scrubs revealed text and rejects a retained copy callback',
    (tester) async {
      await vault.setupWithDeviceKey();
      final assets = AssetService(db, currentUserId: () async => 'A');
      final id = await assets.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      await credentials.add(
        assetId: id,
        kind: 'apiKey',
        value: 'synthetic-revealed-key',
      );
      await tester.pumpWidget(host(AssetCredentialSection(assetId: id)));
      await tester.tap(find.text('账号与访问'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('显示'));
      await tester.pumpAndSettle();
      expect(find.text('synthetic-revealed-key'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);
      final copy = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '复制'))
          .onPressed!;
      String? clipboard;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );

      vault.lock();
      copy();
      await tester.pumpAndSettle();
      expect(vault.isUnlocked, isFalse);
      expect(clipboard, isNull);
      expect(find.text('synthetic-revealed-key'), findsNothing);
      expect(find.widgetWithText(TextButton, '复制'), findsNothing);
      expect(find.text('保险箱已锁定，请重新解锁'), findsOneWidget);
      final row = (await credentials.listFor(id)).single;
      await expectLater(
        credentials.reveal(row),
        throwsA(isA<VaultLockedException>()),
      );
      expect(await vault.unlockWithDevice(), isTrue);
      copy();
      await tester.pumpAndSettle();
      expect(clipboard, isNull);
      expect(find.text('synthetic-revealed-key'), findsNothing);
    },
  );

  test(
    'V11 locking during the final owner lookup rejects an in-flight reveal',
    () async {
      await vault.setupWithDeviceKey();
      final assets = AssetService(db, currentUserId: () async => 'A');
      final id = await assets.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      await credentials.add(
        assetId: id,
        kind: 'apiKey',
        value: 'synthetic-in-flight-key',
      );
      final row = (await credentials.listFor(id)).single;
      var ownerChecks = 0;
      final service = AssetCredentialService(
        db,
        vault: vault,
        currentUserId: () async {
          ownerChecks++;
          // Entry and pre-transaction checks have passed. Lock during the
          // post-action identity check, before the service publishes its result.
          if (ownerChecks == 4) {
            vault.lock();
            expect(await vault.unlockWithDevice(), isTrue);
          }
          return 'A';
        },
      );
      await expectLater(
        service.reveal(row),
        throwsA(isA<VaultLockedException>()),
      );
      expect(ownerChecks, 4);
      expect(vault.isUnlocked, isTrue);
      expect(await credentials.reveal(row), 'synthetic-in-flight-key');
    },
  );

  testWidgets(
    'V12 session revocation scrubs password fields and rejects stale confirmation',
    (tester) async {
      await tester.runAsync(() => vault.setup('fixture-original'));
      await tester.pumpWidget(
        host(
          Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showChangeMasterPasswordDialog(context, ref),
              child: const Text('open rotation'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open rotation'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'fixture-original');
      await tester.enterText(fields.at(1), 'fixture-replacement');
      await tester.enterText(fields.at(2), 'fixture-replacement');
      final confirm = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '确定'))
          .onPressed!;
      SessionNotificationAction.invalidate();
      vault.lock();
      confirm();
      await tester.pumpAndSettle();
      expect(fields, findsNothing);
      expect(find.text('会话已失效，请重新操作'), findsOneWidget);
      expect(find.text('主密码已修改'), findsNothing);
      await tester.runAsync(() async {
        expect(await vault.unlock('fixture-original'), isTrue);
        expect(await vault.unlock('fixture-replacement'), isFalse);
      });
    },
  );

  testWidgets('V13 settings first establishes and then requires a password', (
    tester,
  ) async {
    await vault.setupWithDeviceKey();
    await tester.pumpWidget(
      host(
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => showVaultSettingsDialog(context, ref),
            child: const Text('open settings'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text('设置加密密码'), findsWidgets);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(storage.values['vault_dek'], isNotNull);
    await tester.enterText(find.byType(TextField).at(0), 'fixture-password');
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    await tester.runAsync(() async {
      await tester.tap(find.text('确定'));
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (storage.values.containsKey('vault_dek') &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(vault.requirePassword, isTrue);
    expect(vault.isUnlocked, isFalse);
    expect(storage.values['vault_dek'], isNull);
    expect(find.text('保险箱已锁定，请重新解锁'), findsOneWidget);
    await tester.runAsync(() async {
      expect(await VaultService().unlock('fixture-password'), isTrue);
    });
  });

  testWidgets('V13 existing-password mode requires fresh confirmation', (
    tester,
  ) async {
    await tester.runAsync(() => vault.setup('fixture-password'));
    vault.lock();
    expect(await vault.unlockWithDevice(), isTrue);
    await tester.pumpWidget(
      host(
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => showVaultSettingsDialog(context, ref),
            child: const Text('open settings'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open settings'));
    await tester.pumpAndSettle();
    final changeMode = tester
        .widget<SwitchListTile>(find.byType(SwitchListTile))
        .onChanged!;
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text('解锁密码'), findsOneWidget);
    expect(vault.requirePassword, isFalse);
    expect(storage.values['vault_dek'], isNotNull);
    await tester.enterText(find.byType(TextField), 'fixture-password');
    await tester.runAsync(() async {
      await tester.tap(find.text('解锁'));
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (storage.values.containsKey('vault_dek') &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 15));
        await tester.pump();
      }
    });
    await tester.pumpAndSettle();
    expect(vault.requirePassword, isTrue);
    expect(storage.values['vault_dek'], isNull);

    changeMode(false);
    await tester.pumpAndSettle();
    expect(find.text('保险箱已锁定，请重新解锁'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(vault.requirePassword, isTrue);
    expect(storage.values['vault_dek'], isNull);
  });

  test(
    'V13 enabling without a password preserves the working device key',
    () async {
      await vault.setupWithDeviceKey();
      final cipher = await vault.encryptSecret(
        'synthetic-only-device-key-secret',
      );
      expect(await vault.hasPassword(), isFalse);
      final originalKey = storage.values['vault_dek'];
      expect(originalKey, isNotNull);
      await expectLater(vault.setRequirePassword(true), throwsStateError);
      expect(storage.values['vault_dek'], originalKey);
      final reopened = VaultService();
      expect(await reopened.unlockWithDevice(), isTrue);
      expect(reopened.requirePassword, isFalse);
      expect(
        await reopened.decryptSecret(cipher),
        'synthetic-only-device-key-secret',
      );
    },
  );

  test(
    'V11 locking before commit rolls back legacy credential migration',
    () async {
      await vault.setupWithDeviceKey();
      final id = await AssetService(
        db,
        currentUserId: () async => 'A',
      ).createStoredValueAsset(platformId: 1, name: 'fixture');
      await db
          .into(db.assetCredential)
          .insert(
            AssetCredentialCompanion.insert(
              userId: 'A',
              assetId: id,
              kind: 'apiKey',
              value: 'synthetic-legacy-key',
            ),
          );
      final row = (await credentials.listFor(id)).single;
      expect(row.value, isEmpty);
      var ownerChecks = 0;
      final service = AssetCredentialService(
        db,
        vault: vault,
        currentUserId: () async {
          if (++ownerChecks == 3) vault.lock();
          return 'A';
        },
      );
      await expectLater(
        service.reveal(row),
        throwsA(isA<VaultLockedException>()),
      );
      final stored = await db.select(db.assetCredential).getSingle();
      expect(stored.value, 'synthetic-legacy-key');
      expect(stored.isSecret, isFalse);
      expect(await vault.unlockWithDevice(), isTrue);
      expect(await credentials.reveal(row), 'synthetic-legacy-key');
      expect(
        (await db.select(db.assetCredential).getSingle()).isSecret,
        isTrue,
      );
    },
  );

  test('V12 revocation while rotation waits rejects publication', () async {
    final blocked = _BlockedRotationVault();
    await blocked.setup('fixture-original');
    blocked.blockNext = true;
    final service = AssetCredentialService(
      db,
      currentUserId: () async => 'A',
      vault: blocked,
    );
    final lease = SessionNotificationAction.captureBusinessLease();
    final rotating = service.rotateMasterPassword(
      'fixture-original',
      'fixture-replacement',
      sessionLease: lease,
    );
    final rejected = expectLater(
      rotating,
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    await blocked.ready.future;
    SessionNotificationAction.invalidate();
    blocked.resume.complete();
    await rejected;
    blocked.lock();
    expect(await blocked.unlock('fixture-original'), isTrue);
    expect(await blocked.unlock('fixture-replacement'), isFalse);
  });

  test(
    'V12 a stale first-password intent cannot replace an existing password',
    () async {
      await vault.setupWithDeviceKey();
      await vault.setPasswordForExisting('fixture-original');
      await expectLater(
        vault.setPasswordForExisting('fixture-replacement'),
        throwsStateError,
      );
      vault.lock();
      expect(await vault.unlock('fixture-original'), isTrue);
      expect(await vault.unlock('fixture-replacement'), isFalse);
    },
  );

  test('V13 password must unwrap the working DEK before mode switch', () async {
    await vault.setup('fixture-original');
    final cipher = await vault.encryptSecret('synthetic-working-key-secret');
    final prefs = await SharedPreferences.getInstance();
    final originalEnvelope = prefs.getString('vault_password_envelope')!;
    final originalKey = storage.values['vault_dek'];
    SharedPreferences.setMockInitialValues({});
    storage.values.clear();
    await VaultService().setup('fixture-other-password');
    final otherPrefs = await SharedPreferences.getInstance();
    final otherEnvelope = otherPrefs.getString('vault_password_envelope')!;
    storage.values['vault_dek'] = originalKey!;
    final reopened = VaultService();
    expect(await reopened.unlockWithDevice(), isTrue);
    expect(await reopened.unlock('fixture-other-password'), isFalse);
    await expectLater(reopened.setRequirePassword(true), throwsStateError);
    expect(storage.values['vault_dek'], originalKey);
    expect(
      await reopened.decryptSecret(cipher),
      'synthetic-working-key-secret',
    );

    final damaged = jsonDecode(otherEnvelope) as Map<String, dynamic>;
    damaged['wrapped'] = base64Encode(List<int>.filled(72, 0));
    await otherPrefs.setString('vault_password_envelope', jsonEncode(damaged));
    expect(await reopened.unlock('fixture-other-password'), isFalse);
    await expectLater(reopened.setRequirePassword(true), throwsStateError);
    expect(storage.values['vault_dek'], originalKey);

    await otherPrefs.setString('vault_password_envelope', originalEnvelope);
    expect(await reopened.unlock('fixture-original'), isTrue);
    await reopened.setRequirePassword(true);
    expect(storage.values['vault_dek'], isNull);
    expect(await VaultService().unlockWithDevice(), isFalse);
    final cold = VaultService();
    expect(await cold.unlock('fixture-original'), isTrue);
    expect(await cold.decryptSecret(cipher), 'synthetic-working-key-secret');
  });
}

class _BlockedRotationVault extends VaultService {
  final ready = Completer<void>();
  final resume = Completer<void>();
  bool blockNext = false;

  @override
  Future<void> commitRotation(VaultRotation rotation) async {
    if (blockNext) {
      blockNext = false;
      ready.complete();
      await resume.future;
    }
    await super.commitRotation(rotation);
  }
}
