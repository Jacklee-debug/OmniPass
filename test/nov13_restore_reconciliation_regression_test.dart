import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/asset/presentation/points_reconciliation_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/auth_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/trust_lifecycle.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';
import 'support/authenticated_fixture.dart';

final class _DelayedItems extends AppDatabase {
  _DelayedItems() : super.test(NativeDatabase.memory());
  final captured = Completer<void>();
  final resume = Completer<void>();
  bool armed = false;

  @override
  Future<List<AssetItem>> getItemsByAsset(
    int assetId, {
    required String userId,
  }) async {
    final items = await super.getItemsByAsset(assetId, userId: userId);
    if (armed) {
      armed = false;
      captured.complete();
      await resume.future;
    }
    return items;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('V06 prove a login on the exact candidate before replacement', () async {
    final root = await Directory.systemTemp.createTemp('op-recovery-route-');
    addTearDown(() => root.delete(recursive: true));
    final support = await Directory('${root.path}/support').create();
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

    final oldFile = File('${root.path}/old-backup.db');
    AppDatabase open(File file) => AppDatabase.test(
      NativeDatabase(
        file,
        setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
      ),
    );
    final oldDatabase = open(oldFile);
    try {
      await AuthService(oldDatabase).register(
        username: 'older-user',
        email: 'older@example.test',
        password: 'older-password',
      );
    } finally {
      await oldDatabase.close();
    }

    final container = ProviderContainer();
    addTearDown(() async {
      await container.read(appDatabaseProvider).close();
      container.dispose();
    });
    final session = container.read(sessionManagerProvider);
    final live = container.read(appDatabaseProvider);
    await session.saveFixtureSession(live, 'new-owner');
    expect(await session.getCurrentUserId(), 'new-owner');
    await container
        .read(assetServiceProvider)
        .createStoredValueAsset(platformId: 1, name: 'new-owner current asset');

    final service = container.read(backupServiceProvider);
    await service.setBackupDirOverride(root.path);
    final selectableOld = await oldFile.copy(
      '${root.path}/omnipass_20261112_010101_000.db',
    );
    final first = (await service.getRestoreCandidates()).single;
    expect(first.path, selectableOld.path);
    final liveFile = File('${support.path}/OmniPass/omnipass.db');
    final original = await liveFile.readAsBytes();
    for (final credentials in [
      (username: 'fixture-new-owner', password: 'fixture-password'),
      (username: 'older-user', password: 'wrong-password'),
    ]) {
      await expectLater(
        service.restoreBackup(first.path, accountLogin: credentials),
        throwsA(isA<BackupRestoreLoginUnavailable>()),
      );
      expect(await liveFile.readAsBytes(), original);
      expect(await session.getCurrentUserId(), 'new-owner');
      expect(
        await SecureStorageService.readStrict(TrustLifecycle.restoreDenyKey),
        isNull,
      );
      expect(
        (await service.getRestoreCandidates()).any(
          (entry) => entry.isPreRestore,
        ),
        isFalse,
      );
    }

    await service.restoreBackup(
      first.path,
      accountLogin: (username: 'older-user', password: 'older-password'),
    );
    final restoredSession = container.read(sessionManagerProvider);
    expect(await restoredSession.getCurrentUserId(), isNull);
    expect(await restoredSession.authService.getUserById('new-owner'), isNull);
    final older = await restoredSession.login('older-user', 'older-password');
    expect(await restoredSession.getCurrentUserId(), older.id);

    final rollback = (await service.getRestoreCandidates()).singleWhere(
      (entry) => entry.isPreRestore,
    );
    await service.restoreBackup(
      rollback.path,
      accountLogin: (
        username: 'fixture-new-owner',
        password: 'fixture-password',
      ),
    );
    final originalUser = await container
        .read(sessionManagerProvider)
        .login('fixture-new-owner', 'fixture-password');
    expect(originalUser.id, 'new-owner');
    expect(
      (await container.read(assetServiceProvider).getAllAssetsWithPlatform())
          .single
          .asset
          .name,
      'new-owner current asset',
    );
    await container.read(sessionManagerProvider).logout();
  });

  testWidgets(
    'V07 session revocation hides evidence, drafts and the confirmation dialog',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      var owner = 'A';
      final service = AssetService(db, currentUserId: () async => owner);
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'historical',
        initialPoints: 321,
      );
      final itemId = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'owner A evidence',
        unit: '积分',
        current: 0,
        baseline: 321,
      );
      final initial = (await service.previewPointsReconciliation(id))!;
      expect(initial.isCandidate, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          home: PointsReconciliationPage(assetId: id, service: service),
        ),
      );
      await tester.pumpAndSettle();
      final oldEvidence = find.textContaining('旧父余额：321');
      expect(oldEvidence, findsOneWidget);

      await tester.enterText(find.byKey(ValueKey('current-$itemId')), '123');
      final checkbox = find.byKey(ValueKey('confirm-$itemId'));
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
      final save = find.text('确认采用绝对值');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('明确确认保存'), findsOneWidget);
      expect(find.textContaining('current=123'), findsOneWidget);

      owner = 'B';
      SessionNotificationAction.invalidate();
      await tester.pumpAndSettle();
      expect(find.text('明确确认保存'), findsNothing);
      expect(find.textContaining('current=123'), findsNothing);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(oldEvidence, findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('会话已失效'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(await service.previewPointsReconciliation(id), isNull);
      expect(
        await service.applyPointsReconciliation(
          PointsReconciliationPlan(
            operationId: 'revoked-ui',
            preview: initial,
            changes: [PointsReconciliationChange(itemId: itemId, current: 123)],
          ),
          confirmed: true,
        ),
        PointsReconciliationStatus.rejected,
      );
      expect((await db.getItemById(itemId, userId: 'A'))!.current, 0);
    },
  );
  testWidgets('V07 an in-flight preview cannot repopulate a revoked page', (
    tester,
  ) async {
    final db = _DelayedItems();
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final id = await service.createPointsAsset(
      platformId: 1,
      name: 'in flight',
      initialPoints: 432,
    );
    await service.addItem(
      assetId: id,
      itemType: 'points',
      name: 'old evidence',
      unit: '积分',
      current: 0,
    );
    db.armed = true;
    await tester.pumpWidget(
      MaterialApp(
        home: PointsReconciliationPage(assetId: id, service: service),
      ),
    );
    await db.captured.future;
    SessionNotificationAction.invalidate();
    db.resume.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('旧父余额：432'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('会话已失效'), findsOneWidget);
  });
}
