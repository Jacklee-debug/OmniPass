// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:io';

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
import 'package:omnipass/features/asset/presentation/asset_detail_page.dart';
import 'package:omnipass/services/asset_credential_service.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';

final class _LoggedIn extends SessionManager {
  _LoggedIn(super.db);
  @override
  Future<bool> isLoggedIn() async => true;
  @override
  Future<String?> getCurrentUserId() async => 'A';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'V08 full encrypted backup contains credentials while JSON and CSV omit them',
    () async {
      final root = await Directory.systemTemp.createTemp('op-audit-backup-');
      addTearDown(() => root.delete(recursive: true));
      final support = await Directory('${root.path}/support').create();
      final live = File('${support.path}/OmniPass/omnipass.db');
      await live.parent.create();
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
      SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
      addTearDown(SecureStorageService.resetBackendForTesting);

      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open(File file) => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      final db = open(live);
      final assets = AssetService(db, currentUserId: () async => 'A');
      final id = await assets.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      final vault = VaultService();
      await vault.setup('synthetic-master-password');
      final credentials = AssetCredentialService(
        db,
        currentUserId: () async => 'A',
        vault: vault,
      );
      await credentials.add(
        assetId: id,
        kind: 'account',
        value: 'synthetic-account-only',
      );
      await credentials.add(
        assetId: id,
        kind: 'password',
        value: 'synthetic-vault-secret',
        isSecret: true,
      );
      final exported = await assets.exportToJson();
      expect(exported, isNot(contains('asset_credential')));
      expect(exported, isNot(contains('synthetic-account-only')));
      expect(exported, isNot(contains('synthetic-vault-secret')));
      final csv = await assets.exportToCsv();
      expect(csv, isNot(contains('synthetic-account-only')));
      expect(csv, isNot(contains('synthetic-vault-secret')));
      await db.close();
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {},
          reopenAndVerify: () async {},
        ),
      );
      final file = File(await service.createBackup());
      expect(await DatabaseEncryptionService.hasPlaintextHeader(file), isFalse);
      final backup = open(file);
      addTearDown(backup.close);
      final backedUp = AssetCredentialService(
        backup,
        currentUserId: () async => 'A',
        vault: vault,
      );
      final rows = await backedUp.listFor(id);
      expect(
        rows.singleWhere((row) => row.kind == 'account').value,
        'synthetic-account-only',
      );
      final secret = rows.singleWhere((row) => row.kind == 'password');
      expect(secret.isSecret, isTrue);
      expect(secret.value, startsWith('enc:v1:'));
      expect(await backedUp.reveal(secret), 'synthetic-vault-secret');
    },
  );

  testWidgets(
    'V09 API keys are masked, and V10 stale editing cannot retain or save a draft',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      SharedPreferences.setMockInitialValues({});
      SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
      addTearDown(SecureStorageService.resetBackendForTesting);
      final vault = VaultService();
      final assets = AssetService(db, currentUserId: () async => 'A');
      final credentials = AssetCredentialService(
        db,
        currentUserId: () async => 'A',
        vault: vault,
      );
      final id = await assets.createStoredValueAsset(
        platformId: 1,
        name: 'fixture',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            assetServiceProvider.overrideWithValue(assets),
            assetCredentialServiceProvider.overrideWithValue(credentials),
            vaultServiceProvider.overrideWithValue(vault),
            sessionManagerProvider.overrideWithValue(_LoggedIn(db)),
            isProProvider.overrideWithValue(true),
          ],
          child: MaterialApp(home: AssetDetailPage(assetId: id)),
        ),
      );
      await tester.pumpAndSettle();
      final section = find.text('账号与访问');
      await tester.ensureVisible(section);
      await tester.tap(section);
      await tester.pumpAndSettle();
      final add = find.widgetWithText(TextButton, '添加');
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      await tester.tap(find.text('登录账号').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('API Key').last);
      await tester.pumpAndSettle();
      const token = 'synthetic-api-key-for-audit';
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
      await tester.enterText(fields.last, token);
      await tester.tap(find.widgetWithText(TextButton, '保存').last);
      await tester.pumpAndSettle();
      final row = (await credentials.listFor(id)).single;
      expect(row.kind, 'apiKey');
      expect(row.isSecret, isTrue);
      expect(row.value, startsWith('enc:v1:'));
      expect(find.text(token), findsNothing);
      expect(find.byTooltip('复制'), findsNothing);
      expect(find.text('本机完整加密备份包含凭据；JSON 和 CSV 导出不包含凭据。'), findsOneWidget);

      await tester.tap(find.byTooltip('显示'));
      await tester.pumpAndSettle();
      expect(find.text(token), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('API Key'));
      await tester.pumpAndSettle();
      expect(find.text('编辑：API Key'), findsOneWidget);
      expect(tester.widget<TextField>(fields.last).obscureText, isTrue);
      await tester.enterText(fields.first, 'synthetic-old-session-label');
      await tester.enterText(fields.last, 'synthetic-old-session-draft');
      SessionNotificationAction.invalidate();
      await tester.pumpAndSettle();
      expect(find.text('编辑：API Key'), findsNothing);
      expect(find.text('synthetic-old-session-label'), findsNothing);
      expect(fields, findsNothing);
      expect(find.widgetWithText(TextButton, '保存'), findsNothing);
      expect(find.text('会话已失效，请重新操作'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect((await credentials.listFor(id)).single.value, row.value);
    },
  );
}
