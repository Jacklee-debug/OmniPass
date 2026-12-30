// Regression coverage for the independent build 7 audit findings.
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/features/home/presentation/home_page.dart';
import 'package:intl/intl.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';
import 'support/temp_workspace.dart';

AssetService serviceFor(AppDatabase db, [String owner = 'A']) =>
    AssetService(db, currentUserId: () async => owner);

final class _LoggedIn extends SessionManager {
  _LoggedIn(super.db, this.owner);

  final String owner;

  @override
  Future<bool> isLoggedIn() async => true;

  @override
  Future<String?> getCurrentUserId() async => owner;
}

final class _HoldDetailLedger extends AppDatabase {
  _HoldDetailLedger() : super.test(NativeDatabase.memory());

  final entered = Completer<void>();
  final release = Completer<void>();
  bool armed = false;

  @override
  Future<List<TransactionLedgerData>> getTransactionsByAsset(
    int assetId, {
    required String userId,
  }) async {
    if (armed) {
      armed = false;
      entered.complete();
      await release.future;
    }
    return super.getTransactionsByAsset(assetId, userId: userId);
  }
}

final class _HoldMigrationItems extends AppDatabase {
  _HoldMigrationItems() : super.test(NativeDatabase.memory());

  final entered = Completer<void>();
  final release = Completer<void>();
  int? pauseAfterReads;

  @override
  Future<List<AssetItem>> getItemsByAsset(
    int assetId, {
    required String userId,
  }) async {
    final items = await super.getItemsByAsset(assetId, userId: userId);
    final remaining = pauseAfterReads;
    if (remaining == null) return items;
    if (remaining > 0) {
      pauseAfterReads = remaining - 1;
    } else {
      pauseAfterReads = null;
      entered.complete();
      await release.future;
    }
    return items;
  }
}

final class _BackupFixture {
  const _BackupFixture(this.root, this.live, this.selected, this.key);

  final Directory root;
  final File live;
  final File selected;
  final String key;

  AppDatabase open(File file) => AppDatabase.test(
    NativeDatabase(
      file,
      setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
    ),
  );

  BackupService service() => BackupService(
    lifecycle: BackupDatabaseLifecycle(
      checkpointAndClose: () async {},
      reopenAndVerify: () async {
        final db = open(live);
        try {
          await verifyDatabaseReadWrite(db);
        } finally {
          await db.close();
        }
      },
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(
    () => SharedPreferences.setMockInitialValues({
      'auto_backup': false,
      'expiry_reminder_enabled': false,
    }),
  );

  Future<_BackupFixture> backupFixture() async {
    final root = await createTestDirectory('omnipass-build7-probe-');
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
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    addTearDown(SecureStorageService.resetBackendForTesting);
    final fixture = _BackupFixture(
      root,
      live,
      File('${root.path}/selected.db'),
      await DatabaseEncryptionService.getOrCreateKey(),
    );
    final db = fixture.open(live);
    try {
      await serviceFor(
        db,
      ).createStoredValueAsset(platformId: 1, name: 'original');
    } finally {
      await db.close();
    }
    return fixture;
  }

  Future<void> showHome(
    WidgetTester tester,
    AppDatabase db,
    String owner,
  ) async {
    tester.view.physicalSize = const Size(1200, 1700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        key: ValueKey(owner),
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionManagerProvider.overrideWithValue(_LoggedIn(db, owner)),
          assetServiceProvider.overrideWithValue(serviceFor(db, owner)),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
  }

  test(
    'B01 retention preserves the new encrypted copy and unrelated files',
    () async {
      final fixture = await backupFixture();
      final source = fixture.open(fixture.selected);
      try {
        await serviceFor(
          source,
        ).createStoredValueAsset(platformId: 1, name: 'restored');
      } finally {
        await source.close();
      }
      final unrelated = await File(
        '${fixture.live.parent.path}/omnipass_before_restore_0_notes.txt',
      ).writeAsString('synthetic non-backup data');
      final control = await File(
        '${fixture.live.parent.path}/ordinary_notes.txt',
      ).writeAsString('synthetic control');
      final impostor = await File(
        '${fixture.live.parent.path}/omnipass_before_restore_z-not-a-db.txt',
      ).writeAsString('synthetic name sorts after the real backup');
      final invalid = await File(
        '${fixture.live.parent.path}/omnipass_before_restore_99991231_235959_999.db',
      ).writeAsString('ordinary file with a valid timestamped name');
      final oldCopy = await fixture.live.copy(
        '${fixture.live.parent.path}/omnipass_before_restore_20250101_010101_000.db',
      );
      final selected = await fixture.selected.copy(
        '${fixture.live.parent.path}/omnipass_before_restore_20250102_010101_000.db',
      );
      final originalSelected = await selected.readAsBytes();
      final originalLive = await fixture.live.readAsBytes();

      await fixture.service().restoreBackup(selected.path);
      expect(await unrelated.readAsString(), 'synthetic non-backup data');
      expect(await impostor.exists(), isTrue);
      expect(
        await invalid.readAsString(),
        'ordinary file with a valid timestamped name',
      );
      expect(await control.readAsString(), 'synthetic control');
      expect(await selected.readAsBytes(), originalSelected);
      expect(await oldCopy.exists(), isFalse);
      final rollbackCopy = await fixture.live.parent
          .list()
          .where(
            (file) =>
                file.path.contains('omnipass_before_restore_') &&
                file.path.endsWith('.db') &&
                file.path != selected.path &&
                file.path != invalid.path,
          )
          .single;
      expect(await File(rollbackCopy.path).readAsBytes(), originalLive);
      final installed = fixture.open(fixture.live);
      try {
        expect(
          (await serviceFor(
            installed,
          ).getAllAssetsWithPlatform()).single.asset.name,
          'restored',
        );
      } finally {
        await installed.close();
      }
    },
  );

  testWidgets(
    'B02 each account and restored data gets checked despite the old global flag',
    (tester) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final second = serviceFor(db, 'B');
      final id = await second.createPointsAsset(
        platformId: 1,
        name: 'old miles',
      );
      await second.addItem(
        assetId: id,
        itemType: 'mileage',
        name: 'legacy miles',
        unit: '里程',
        current: 40,
      );

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('legacy_asset_type_migration_v1', true);
      await showHome(tester, db, 'A');
      expect((await second.getAssetDetail(id))!.asset.assetType, 'points');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      SessionNotificationAction.invalidate();

      await showHome(tester, db, 'B');
      expect((await second.getAssetDetail(id))!.asset.assetType, 'mileage');
      expect(await second.reclassifyLegacyAssetTypes(dryRun: true), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      // Model a legacy row returning with an earlier backup of this same account.
      await db.updateAsset(
        AssetBaseCompanion(id: Value(id), assetType: const Value('points')),
        userId: 'B',
      );
      await showHome(tester, db, 'B');
      expect((await second.getAssetDetail(id))!.asset.assetType, 'mileage');
    },
  );

  testWidgets(
    'B03 homepage separates subscription renewal from ancillary expiry',
    (tester) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = serviceFor(db);
      final now = DateTime.now();
      final ancillaryEnd = DateTime(now.year, now.month, now.day + 5);
      final serviceEnd = DateTime(now.year, now.month, now.day + 90);
      final id = await service.createSubscriptionAsset(
        platformId: 1,
        name: 'long service with ancillary expiry',
        currentPeriodEnd: serviceEnd,
        nextRenewDate: serviceEnd,
        autoRenew: true,
      );
      await service.addItem(
        assetId: id,
        itemType: 'service',
        name: 'service term',
        expiresAt: serviceEnd,
      );
      await service.addItem(
        assetId: id,
        itemType: 'credit',
        name: 'short ancillary credit',
        expiresAt: ancillaryEnd,
        unit: '元',
        current: 10,
      );

      expect(
        (await service.getExpiringAssets()).single.asset.effectiveUntil,
        ancillaryEnd,
      );
      expect(await service.getRenewalAssets(), isEmpty);
      await showHome(tester, db, 'A');
      expect(find.text('待续费'), findsNothing);
      expect(find.textContaining('·short ancillary credit'), findsOneWidget);
      expect(tester.takeException(), isNull);

      final newServiceEnd = DateTime(now.year, now.month, now.day + 12);
      await db.customStatement(
        'UPDATE asset_subscription SET next_renew_date = ? WHERE asset_id = ?',
        [newServiceEnd.millisecondsSinceEpoch ~/ 1000, id],
      );
      await showHome(tester, db, 'A');
      expect(find.text('待续费'), findsOneWidget);
      expect(find.textContaining('·short ancillary credit'), findsOneWidget);
      expect(
        find.text(DateFormat('MM/dd').format(newServiceEnd)),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'B04 a missing unit is distinct from a known zero in points reconciliation',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = serviceFor(db);
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'two incompatible point units',
        initialPoints: 100,
        pointsUnit: '消费积分',
      );
      final item = await service.addItem(
        assetId: id,
        itemType: 'points',
        name: 'tier points',
        unit: '等级积分',
        current: 100,
      );
      expect(
        (await service.previewPointsReconciliation(id))!.isCandidate,
        isFalse,
      );

      await service.updateItem(
        item,
        const AssetItemsCompanion(unit: Value('消费积分')),
      );
      expect(
        (await service.previewPointsReconciliation(id))!.isCandidate,
        isFalse,
      );
      await service.updateItem(
        item,
        const AssetItemsCompanion(current: Value(0)),
      );
      expect(
        (await service.previewPointsReconciliation(id))!.isCandidate,
        isTrue,
      );
    },
  );

  test('B05 an in-flight detail read is rejected after revocation', () async {
    final db = _HoldDetailLedger();
    addTearDown(db.close);
    var owner = 'A';
    final service = AssetService(db, currentUserId: () async => owner);
    final id = await service.createStoredValueAsset(
      platformId: 1,
      name: 'owner A',
      remark: 'synthetic private note',
    );
    db.armed = true;
    final inFlight = service.getAssetDetail(id);
    await db.entered.future.timeout(const Duration(seconds: 3));
    SessionNotificationAction.invalidate();
    owner = 'B';
    db.release.complete();

    await expectLater(inFlight, throwsA(isA<ExpiredBusinessIntent>()));
    expect(await service.getAssetDetail(id), isNull);
  });

  testWidgets(
    'B08 first-run conversion keeps genuine points and recognizes historical miles',
    (tester) async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final service = serviceFor(db);
      final mixed = await service.createPointsAsset(
        platformId: 1,
        name: 'genuine points with ancillary credit',
        initialPoints: 100,
      );
      await service.addItem(
        assetId: mixed,
        itemType: 'points',
        name: 'original points',
        unit: '积分',
        current: 100,
      );
      await service.addItem(
        assetId: mixed,
        itemType: 'credit',
        name: 'ancillary credit',
        unit: '元',
        current: 50,
      );
      final legacy = await service.createPointsAsset(
        platformId: 1,
        name: 'historical miles alias',
      );
      await service.addItem(
        assetId: legacy,
        itemType: 'miles',
        name: 'miles',
        unit: '里程',
        current: 40,
      );
      expect(
        (await service.getAssetDetail(mixed))!.extension,
        isA<AssetPoint>(),
      );
      expect(await service.previewPointsReconciliation(mixed), isNotNull);

      await showHome(tester, db, 'A');
      final mixedAfter = (await service.getAssetDetail(mixed))!;
      expect(mixedAfter.asset.assetType, 'points');
      expect(mixedAfter.extension, isA<AssetPoint>());
      expect(await service.previewPointsReconciliation(mixed), isNotNull);
      expect(await db.getPointsExtension(mixed, userId: 'A'), isNotNull);
      expect(
        (await service.getAssetDetail(legacy))!.asset.assetType,
        'mileage',
      );
    },
  );

  test(
    'B07 revocation during conversion rolls back already converted rows',
    () async {
      final db = _HoldMigrationItems();
      addTearDown(db.close);
      var owner = 'A';
      final service = AssetService(db, currentUserId: () async => owner);
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'old miles',
      );
      await service.addItem(
        assetId: id,
        itemType: 'mileage',
        name: 'legacy miles',
        unit: '里程',
        current: 40,
      );

      final other = await service.createPointsAsset(
        platformId: 1,
        name: 'old credit',
      );
      await service.addItem(
        assetId: other,
        itemType: 'credit',
        name: 'old credit',
      );
      db.pauseAfterReads = 1;
      final migration = service.reclassifyLegacyAssetTypes();
      await db.entered.future.timeout(const Duration(seconds: 3));
      SessionNotificationAction.invalidate();
      owner = 'B';
      db.release.complete();
      await expectLater(migration, throwsA(isA<ExpiredBusinessIntent>()));
      expect(
        (await serviceFor(db, 'A').getAssetDetail(id))!.asset.assetType,
        'points',
      );
      expect(
        (await serviceFor(db, 'A').getAssetDetail(other))!.asset.assetType,
        'points',
      );
      expect(await service.getAssetDetail(id), isNull);
    },
  );

  for (final targetOwner in ['A', 'B', null]) {
    test(
      'B06 restore validates replacement link for owner $targetOwner',
      () async {
        final fixture = await backupFixture();
        final source = fixture.open(fixture.selected);
        try {
          final id = await serviceFor(
            source,
          ).createStoredValueAsset(platformId: 1, name: 'legacy card');
          final replacement = targetOwner == null
              ? 99999
              : await serviceFor(source, targetOwner).createStoredValueAsset(
                  platformId: 1,
                  name: 'replacement card',
                );
          await source.customStatement(
            'UPDATE asset_stored_value SET replaced_by = ? WHERE asset_id = ?',
            [replacement, id],
          );
        } finally {
          await source.close();
        }
        final originalLive = await fixture.live.readAsBytes();
        final selectedBytes = await fixture.selected.readAsBytes();
        if (targetOwner != 'A') {
          await expectLater(
            fixture.service().restoreBackup(fixture.selected.path),
            throwsA(
              isA<FormatException>().having(
                (error) => error.message,
                'message',
                contains('asset_stored_value.replaced_by'),
              ),
            ),
          );
          expect(await fixture.live.readAsBytes(), originalLive);
        } else {
          await fixture.service().restoreBackup(fixture.selected.path);
          final installed = fixture.open(fixture.live);
          try {
            final owner = serviceFor(installed);
            expect(await owner.getAllAssetsWithPlatform(), hasLength(2));
            final artifact = await owner.exportToFile(
              stagingRoot: fixture.root,
            );
            expect(await File(artifact.path).exists(), isTrue);
          } finally {
            await installed.close();
          }
        }
        expect(await fixture.selected.readAsBytes(), selectedBytes);
      },
    );
  }
}
