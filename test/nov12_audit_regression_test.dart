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
import 'package:omnipass/database/database_verification.dart';
import 'package:omnipass/features/asset/presentation/asset_ledger_section.dart';
import 'package:omnipass/features/asset/presentation/asset_list_page.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/services/session_notification_action.dart';

final class LedgerDatabase extends AppDatabase {
  LedgerDatabase() : super.test(NativeDatabase.memory());
  Completer<void>? entered, release;
  bool failOnce = false;
  int reads = 0;

  @override
  Future<List<TransactionLedgerData>> getTransactionsByAsset(
    int id, {
    required String userId,
  }) async {
    reads++;
    if (failOnce) {
      failOnce = false;
      throw StateError('synthetic transient read failure');
    }
    entered?.complete();
    await release?.future;
    return super.getTransactionsByAsset(id, userId: userId);
  }
}

final class ListDatabase extends AppDatabase {
  ListDatabase() : super.test(NativeDatabase.memory());
  final entered = Completer<void>();
  final release = Completer<void>();
  bool armed = false;

  @override
  Future<List<AssetBaseData>> getAllAssets({required String userId}) async {
    final rows = await super.getAllAssets(userId: userId);
    if (armed) {
      armed = false;
      entered.complete();
      await release.future;
    }
    return rows;
  }
}

final class PausedKeyBackend implements SecureStorageBackend {
  final values = <String, String>{};
  final entered = Completer<void>();
  final release = Completer<void>();
  bool armed = false;

  @override
  Future<String?> read(String key) async {
    if (armed && key == DatabaseEncryptionService.databaseKeyName) {
      armed = false;
      entered.complete();
      await release.future;
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<void> deleteAll() async => values.clear();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('N01 revocation rejects in-flight list and ledger results', () async {
    final ledger = LedgerDatabase();
    final list = ListDatabase();
    addTearDown(ledger.close);
    addTearDown(list.close);
    var owner = 'A';
    final ledgerService = AssetService(
      ledger,
      currentUserId: () async => owner,
    );
    final listService = AssetService(list, currentUserId: () async => owner);
    final id = await ledgerService.createSubscriptionAsset(
      platformId: 1,
      name: 'A subscription',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'CNY',
    );
    await listService.createStoredValueAsset(platformId: 1, name: 'A only');
    ledger.entered = Completer<void>();
    ledger.release = Completer<void>();
    list.armed = true;
    final listFuture = listService.getAllAssetsWithPlatform();
    final ledgerFuture = ledgerService.getTransactions(id);
    await Future.wait([list.entered.future, ledger.entered!.future]);
    final listRejected = expectLater(
      listFuture,
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    final ledgerRejected = expectLater(
      ledgerFuture,
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    owner = 'B';
    SessionNotificationAction.invalidate();
    list.release.complete();
    ledger.release!.complete();
    await Future.wait([listRejected, ledgerRejected]);
    ledger.entered = null;
    ledger.release = null;
    expect(await ledgerService.getTransactions(id), isEmpty);
    expect(await listService.getAllAssetsWithPlatform(), isEmpty);
  });

  testWidgets('N01 new session never paints the prior list cache', (
    tester,
  ) async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    var owner = 'A';
    final service = AssetService(db, currentUserId: () async => owner);
    await service.createStoredValueAsset(
      platformId: 1,
      name: 'A only previous',
    );
    final container = ProviderContainer(
      overrides: [assetServiceProvider.overrideWithValue(service)],
    );
    addTearDown(container.dispose);
    Widget page(Widget child) => UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: child),
    );

    await tester.pumpWidget(page(const AssetListPage()));
    await tester.pumpAndSettle();
    expect(find.text('A only previous'), findsOneWidget);
    owner = 'B';
    SessionNotificationAction.invalidate();
    await tester.pump();
    expect(find.text('A only previous'), findsNothing);

    await tester.pumpWidget(page(const SizedBox.shrink()));
    await service.createStoredValueAsset(platformId: 1, name: 'B current');
    await tester.pumpWidget(page(const AssetListPage()));
    expect(find.text('A only previous'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('B current'), findsOneWidget);
  });

  test('N02 preflight rejects missing or reversed tag primary keys', () async {
    final tmp = await Directory.systemTemp.createTemp('op-schema-probe-');
    addTearDown(() => tmp.delete(recursive: true));
    final file = File('${tmp.path}/candidate.db');
    final key = List.filled(32, 'ab').join();
    AppDatabase open() => AppDatabase.test(
      NativeDatabase(
        file,
        setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
      ),
    );
    final db = open();
    final service = AssetService(db, currentUserId: () async => 'A');
    final assetId = await service.createStoredValueAsset(
      platformId: 1,
      name: 'A',
    );
    await db.customStatement(
      "INSERT INTO tag(id,user_id,name) VALUES (42,'A','test')",
    );
    await db.close();
    await verifyDatabaseCandidate(file, key);
    final changed = open();
    await changed.customStatement('DROP TABLE asset_tag');
    await changed.customStatement(
      'CREATE TABLE asset_tag (asset_id INTEGER NOT NULL, tag_id INTEGER NOT NULL, '
      'created_at INTEGER NOT NULL DEFAULT 1)',
    );
    await changed.customStatement(
      'INSERT INTO asset_tag(asset_id,tag_id) VALUES (?,42),(?,42)',
      [assetId, assetId],
    );
    await changed.close();

    DatabaseEncryptionService.verifyEncryptedDatabase(file, key);
    final wrongKey = throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('主键 asset_tag'),
      ),
    );
    await expectLater(verifyDatabaseCandidate(file, key), wrongKey);

    final reversed = open();
    await reversed.customStatement('DROP TABLE asset_tag');
    await reversed.customStatement(
      'CREATE TABLE asset_tag (asset_id INTEGER NOT NULL, tag_id INTEGER NOT NULL, '
      'created_at INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(tag_id, asset_id))',
    );
    await reversed.close();
    await expectLater(verifyDatabaseCandidate(file, key), wrongKey);
  });

  testWidgets('N03 ledger retries a transient first-read failure', (
    tester,
  ) async {
    final db = LedgerDatabase();
    addTearDown(db.close);
    final service = AssetService(db, currentUserId: () async => 'A');
    final id = await service.createSubscriptionAsset(
      platformId: 1,
      name: 'A subscription',
      cashDirection: 'out',
      paidAmountCents: 19900,
      paidCurrency: 'CNY',
    );
    db.failOnce = true;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [assetServiceProvider.overrideWithValue(service)],
        child: MaterialApp(
          home: Scaffold(body: AssetLedgerSection(assetId: id)),
        ),
      ),
    );
    await tester.tap(find.text('流水'));
    await tester.pumpAndSettle();
    expect(db.reads, 1);
    expect(find.text('流水加载失败，点击重试'), findsOneWidget);
    expect(find.text('暂无流水'), findsNothing);
    await tester.tap(find.text('流水加载失败，点击重试'));
    await tester.pumpAndSettle();
    expect(db.reads, 2);
    expect(find.textContaining('实付 ¥199'), findsOneWidget);
    SessionNotificationAction.invalidate();
    await tester.pumpAndSettle();
    expect(find.textContaining('实付 ¥199'), findsNothing);
  });

  test(
    'N04 reconciliation keeps batches through their expiry day, without rewriting evidence',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final clock = CommitAdmissionClock.mutable(
        wallMilliseconds: DateTime(
          2030,
          1,
          1,
          23,
          59,
          59,
        ).millisecondsSinceEpoch,
      );
      final service = AssetService(
        db,
        currentUserId: () async => 'A',
        reconciliationClock: clock,
      );
      final id = await service.createPointsAsset(
        platformId: 1,
        name: 'legacy',
        initialPoints: 100,
      );
      await service.addItem(
        assetId: id,
        itemType: 'points',
        unit: '积分',
        name: 'zero',
        current: 0,
        baseline: 0,
      );
      await db.customStatement(
        'UPDATE asset_base SET remaining_value=0 WHERE id=?',
        [id],
      );
      await db.customStatement('UPDATE points_batch SET expires_at=?', [
        DateTime(2030, 1, 1).millisecondsSinceEpoch ~/ 1000,
      ]);
      final untilEnd = (await service.previewPointsReconciliation(id))!;
      expect(untilEnd.isCandidate, isTrue);
      clock.wallMilliseconds = DateTime(2030, 1, 2).millisecondsSinceEpoch;
      final dated = (await service.previewPointsReconciliation(id))!;
      expect(dated.isCandidate, isFalse);
      expect((await db.select(db.pointsBatch).getSingle()).status, 'active');
      expect(dated.evidenceJson, contains('"batches":[[1,"expired"]]'));
      await db.customStatement("UPDATE points_batch SET status='expired'");
      final marked = (await service.previewPointsReconciliation(id))!;
      expect(marked.isCandidate, isFalse);
    },
  );
  test('V01 verifies required columns after legacy migration', () async {
    final root = await Directory.systemTemp.createTemp('op-required-schema-');
    addTearDown(() => root.delete(recursive: true));
    final key = List.filled(32, 'ac').join();
    final file = File('${root.path}/backup.db');
    AppDatabase open() => AppDatabase.test(
      NativeDatabase(
        file,
        setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
      ),
    );
    final legacy = open();
    await legacy.customStatement(
      'ALTER TABLE asset_items DROP COLUMN term_inherited',
    );
    await legacy.customStatement('PRAGMA user_version=20');
    await legacy.close();
    await verifyDatabaseCandidate(file, key);

    final changed = open();
    await changed.customStatement('DROP TABLE users');
    await changed.customStatement(
      'CREATE TABLE users (id TEXT NOT NULL PRIMARY KEY, username TEXT UNIQUE, '
      'email TEXT NOT NULL UNIQUE, password_hash TEXT NOT NULL, display_name TEXT, '
      'avatar_url TEXT, created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL)',
    );
    await changed.customStatement(
      "INSERT INTO users VALUES ('A',NULL,'a@example.test',?,NULL,NULL,1,1)",
      [List.filled(60, 'x').join()],
    );
    await changed.close();
    DatabaseEncryptionService.verifyEncryptedDatabase(file, key);
    await expectLater(
      verifyDatabaseCandidate(file, key),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('users.username'),
        ),
      ),
    );
  });

  test('V02 revoked deletion leaves the encrypted backup intact', () async {
    final root = await Directory.systemTemp.createTemp('op-delete-admission-');
    addTearDown(() => root.delete(recursive: true));
    final key = List.filled(32, 'ad').join();
    final backup = File('${root.path}/omnipass_20261112_010101_000.db');
    final db = AppDatabase.test(
      NativeDatabase(
        backup,
        setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
      ),
    );
    await db.customSelect('SELECT COUNT(*) FROM asset_base').get();
    await db.close();
    final before = await backup.readAsBytes();
    final backend = PausedKeyBackend();
    backend.values[DatabaseEncryptionService.databaseKeyName] = key;
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(backend);
    addTearDown(SecureStorageService.resetBackendForTesting);
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(pathChannel, (_) async => root.path);
    addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
    final service = BackupService();
    await service.setBackupDirOverride(root.path);

    final oldConfirmation = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.deleteBackup(backup.path, sessionLease: oldConfirmation),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    backend.armed = true;
    final deletion = expectLater(
      service.deleteBackup(backup.path),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    await backend.entered.future;
    SessionNotificationAction.invalidate();
    backend.release.complete();
    await deletion;
    expect(await backup.readAsBytes(), before);

    await service.deleteBackup(
      backup.path,
      sessionLease: SessionNotificationAction.captureBusinessLease(),
    );
    expect(await backup.exists(), isFalse);
  });

  test(
    'V04 restores the retained copy with a custom backup directory',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'op-restore-undo-audit-',
      );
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
      SecureStorageService.setBackendForTesting(PausedKeyBackend());
      addTearDown(SecureStorageService.resetBackendForTesting);
      SharedPreferences.setMockInitialValues({});

      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open(File file) => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      Future<void> seed(File file, String name) async {
        final database = open(file);
        try {
          await AssetService(
            database,
            currentUserId: () async => 'A',
          ).createStoredValueAsset(platformId: 1, name: name);
        } finally {
          await database.close();
        }
      }

      Future<List<String?>> assetNames(File file) async {
        final database = open(file);
        try {
          return (await database.getAllAssets(
            userId: 'A',
          )).map((asset) => asset.name).toList();
        } finally {
          await database.close();
        }
      }

      final backups = await Directory('${root.path}/backups').create();
      final selected = File('${backups.path}/omnipass_20261112_010101_000.db');
      await seed(live, 'current asset');
      await seed(selected, 'older asset');
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {},
          reopenAndVerify: () async {
            final database = open(live);
            try {
              await verifyDatabaseReadWrite(database);
            } finally {
              await database.close();
            }
          },
        ),
      );
      await service.setBackupDirOverride(backups.path);
      await service.restoreBackup(selected.path);

      expect(await assetNames(live), ['older asset']);
      final beforeRestore = await live.parent
          .list()
          .where(
            (entry) =>
                entry is File &&
                entry.uri.pathSegments.last.startsWith(
                  'omnipass_before_restore_',
                ),
          )
          .single;
      expect(await assetNames(File(beforeRestore.path)), ['current asset']);
      expect((await service.getBackups()).map((file) => file.path), [
        selected.path,
      ]);

      final bogus = File(
        '${live.parent.path}/omnipass_before_restore_20261112_010100_000.db',
      );
      await bogus.writeAsString('not a backup');
      final options = await service.getRestoreCandidates();
      final rollback = options.singleWhere((option) => option.isPreRestore);
      expect(rollback.path, beforeRestore.path);
      expect(
        options.where((option) => !option.isPreRestore).single.path,
        selected.path,
      );
      expect(await service.lastBackupTime(), DateTime(2026, 11, 12, 1, 1, 1));

      // An unavailable custom location must not hide the local recovery copy.
      final unavailable = await File('${root.path}/not-a-directory').create();
      final prefs = await SharedPreferences.getInstance();
      final backupDirPreferenceKey = prefs.getKeys().singleWhere(
        (key) => key.contains('backup_dir_override'),
      );
      await prefs.setString(backupDirPreferenceKey, unavailable.path);
      expect(await service.getRestoreCandidates(), [rollback]);
      await service.setBackupDirOverride(backups.path);
      await service.restoreBackup(rollback.path);
      expect(await assetNames(live), ['current asset']);
      expect(await assetNames(File(rollback.path)), ['current asset']);
      expect(await bogus.readAsString(), 'not a backup');
    },
  );
  test('V05 compares parent, items and batches at the same cutoff', () async {
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final expiry = DateTime(2030, 1, 1);
    final before = DateTime(2030, 1, 1, 23, 59, 59);
    final after = DateTime(2030, 1, 2);
    final clock = CommitAdmissionClock.mutable(
      wallMilliseconds: before.millisecondsSinceEpoch,
    );
    final service = AssetService(
      db,
      currentUserId: () async => 'A',
      reconciliationClock: clock,
    );
    final id = await service.createPointsAsset(
      platformId: 1,
      name: 'equal sources',
      initialPoints: 100,
      effectiveUntil: expiry,
    );
    final itemId = await service.addItem(
      assetId: id,
      itemType: 'points',
      unit: '积分',
      name: 'same points',
      current: 100,
      baseline: 100,
      expiresAt: expiry,
    );
    expect(
      (await service.previewPointsReconciliation(id))!.isCandidate,
      isFalse,
    );
    clock.wallMilliseconds = after.millisecondsSinceEpoch;
    final preview = (await service.previewPointsReconciliation(id))!;
    expect(preview.isCandidate, isFalse);
    expect(preview.evidenceJson, contains('"batches":[[1,"expired"]]'));
    expect(preview.evidenceJson, contains('"items":[[1,"expired"]]'));
    expect(preview.items.single.current, 100);
    expect(await service.getRemainingRights(now: after), isEmpty);
    expect((await db.getAssetById(id, userId: 'A'))!.remainingValue, 100);
    expect((await db.select(db.pointsBatch).getSingle()).remainingAmount, 100);

    // A later item deadline creates a real discrepancy with the expired batch.
    await db.customStatement('UPDATE asset_items SET expires_at=? WHERE id=?', [
      DateTime(2030, 1, 2).millisecondsSinceEpoch ~/ 1000,
      itemId,
    ]);
    expect(
      (await service.previewPointsReconciliation(id))!.isCandidate,
      isTrue,
    );
    clock.wallMilliseconds = DateTime(2030, 1, 3).millisecondsSinceEpoch;
    expect(
      (await service.previewPointsReconciliation(id))!.isCandidate,
      isFalse,
    );
  });
  for (final phase in [
    'preflight',
    'after close',
    'before replacement',
    'normal logout',
  ]) {
    test('N05 restore admission at $phase', () async {
      final root = await Directory.systemTemp.createTemp('op-stale-restore-');
      addTearDown(() => root.delete(recursive: true));
      final support = await Directory('${root.path}/support').create();
      final live = File('${support.path}/OmniPass/omnipass.db');
      await live.parent.create();
      final selected = File('${root.path}/backup.db');
      final backend = PausedKeyBackend();
      SharedPreferences.setMockInitialValues({});
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathProvider,
        (call) async => call.method == 'getApplicationSupportDirectory'
            ? support.path
            : root.path,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
      final key = await DatabaseEncryptionService.getOrCreateKey();
      AppDatabase open(File file) => AppDatabase.test(
        NativeDatabase(
          file,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      Future<void> seed(File file, String name) async {
        final db = open(file);
        try {
          await AssetService(
            db,
            currentUserId: () async => 'A',
          ).createStoredValueAsset(platformId: 1, name: name);
        } finally {
          await db.close();
        }
      }

      await seed(live, 'live current');
      await seed(selected, 'selected old');
      var reopens = 0;
      var finishes = 0;
      var logouts = 0;
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {
            if (phase == 'after close') SessionNotificationAction.invalidate();
          },
          reopenAndVerify: () async {
            reopens++;
            // Production rebuilds the database and session providers here.
            SessionNotificationAction.invalidate();
            final db = open(live);
            try {
              await verifyDatabaseReadWrite(db);
            } finally {
              await db.close();
            }
          },
          afterRestore: () async {
            logouts++;
            SessionNotificationAction.invalidate();
          },
          finishMaintenance: () async => finishes++,
        ),
      );
      backend.armed = phase == 'preflight';
      final pending = service.restoreBackup(
        selected.path,
        beforeReplace: () async {
          if (phase == 'before replacement') {
            SessionNotificationAction.invalidate();
          }
        },
      );
      if (phase == 'normal logout') {
        await pending;
        expect(logouts, 1);
        expect(reopens, 1);
      } else {
        final rejected = expectLater(
          pending,
          throwsA(isA<ExpiredBusinessIntent>()),
        );
        if (phase == 'preflight') {
          await backend.entered.future;
          SessionNotificationAction.invalidate();
          backend.release.complete();
        }
        await rejected;
        expect(logouts, 0);
        expect(reopens, phase == 'preflight' ? 0 : 1);
      }
      expect(finishes, phase == 'preflight' ? 0 : 1);
      expect(await File('${live.path}.restore-state').exists(), isFalse);
      final installed = open(live);
      addTearDown(installed.close);
      expect(
        (await installed.getAllAssets(userId: 'A')).single.name,
        phase == 'normal logout' ? 'selected old' : 'live current',
      );
    });
  }
}
