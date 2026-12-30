import 'dart:async';
import 'dart:convert';
import 'package:omnipass/services/equity_catalog_service.dart';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:drift/drift.dart'
    show
        QueryInterceptor,
        QueryExecutor,
        QueryExecutorUser,
        TransactionExecutor;
import 'support/temp_workspace.dart';
import 'support/authenticated_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:omnipass/features/settings/presentation/settings_center_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

class _MemorySecrets implements SecureStorageBackend {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> deleteAll() async => values.clear();
}

class _CaptureTransactionOpen extends QueryInterceptor {
  TransactionExecutor? attempted;

  @override
  Future<bool> ensureOpen(QueryExecutor executor, QueryExecutorUser user) {
    if (executor is TransactionExecutor) attempted = executor;
    return executor.ensureOpen(user);
  }
}

class _DelayedCloseDatabase extends AppDatabase {
  _DelayedCloseDatabase(this.entered, this.release);
  final Completer<void> entered;
  final Completer<void> release;
  Future<void>? _closing;

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    entered.complete();
    await release.future;
    await super.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String key;
  late File databaseFile;
  late File backupFile;

  setUp(() async {
    // Isolated test workspace, never the user's Documents database;
    // platform key storage is replaced with an in-memory backend.
    directory = await createTestDirectory('omnipass-restore-test-');
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(_MemorySecrets());
    // 库现在落在应用支持目录；文稿目录只放导出/备份。
    final supportDir = Directory('${directory.path}/support')..createSync();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => call.method == 'getApplicationSupportDirectory'
              ? supportDir.path
              : directory.path,
        );
    key = await DatabaseEncryptionService.getOrCreateKey();
    databaseFile = File('${supportDir.path}/OmniPass/omnipass.db');
    await databaseFile.parent.create(recursive: true);
    backupFile = File('${directory.path}/snapshot.db');
    for (final entry in [(databaseFile, 'current'), (backupFile, 'snapshot')]) {
      final db = AppDatabase.test(
        NativeDatabase(
          entry.$1,
          setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
        ),
      );
      try {
        await db.customStatement('CREATE TABLE fixture (value TEXT NOT NULL)');
        await db.customStatement('INSERT INTO fixture VALUES (?)', [entry.$2]);
      } finally {
        await db.close();
      }
    }
  });

  tearDown(() async {
    SecureStorageService.resetBackendForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    await directory.delete(recursive: true);
  });

  for (final owner in ['AAA', 'BBB']) {
    test('恢复旧快照后 $owner 流式导入同编号同名商户不会认领其他模板', () async {
      const name = 'sample-store';
      final source = AppDatabase.test(NativeDatabase.memory());
      final remote = AssetService(source, currentUserId: () async => 'source');
      final rid = await remote.insertMerchant(
        MerchantsCompanion.insert(name: name, category: 'custom'),
      );
      await remote.createStoredValueAsset(platformId: rid, name: 'remote-card');
      final payload = await remote.exportToJson();
      await source.close();
      expect(payload, isNot(contains('A-specific')));
      final c = ProviderContainer();
      try {
        await c
            .read(sessionManagerProvider)
            .saveFixtureSession(c.read(appDatabaseProvider), 'AAA');
        final backup = await BackupService().createBackup();
        final sa = c.read(assetServiceProvider);
        final ca = c.read(catalogServiceProvider);
        final a = await sa.insertMerchant(
          MerchantsCompanion.insert(name: name, category: 'custom'),
        );
        await ca.addCustomItemName('balance', 'A-specific');
        await ca.runMerchantCatalogWrite(
          c.read(appDatabaseProvider),
          (w) => w.save(
            a,
            name,
            {
              '储值预存卡': [
                const EquityItemTemplate(type: 'balance', name: 'A-specific'),
              ],
            },
            knownMerchants: {a: name},
          ),
        );
        expect(
          (await ca.merchantCatalogFor(
            a,
            name,
            knownMerchants: {a: name},
          )).templates['储值预存卡']!.single.name,
          'A-specific',
        );
        await BackupService().restoreBackup(backup);
        final session = c.read(sessionManagerProvider);
        expect(await session.getCurrentUserId(), isNull);
        await session.saveFixtureSession(c.read(appDatabaseProvider), owner);
        final sb = c.read(assetServiceProvider);
        final cb = c.read(catalogServiceProvider);
        final result = await sb.importFromJsonStream(
          Stream.value(utf8.encode(payload)),
          stagingRoot: directory,
          transferLease: await sb.captureTransferLease(),
        );
        expect(result.assetCount, 1);
        final b = (await sb.getAllMerchants())
            .singleWhere((x) => x.name == name)
            .id;
        expect(a, b);
        expect(
          (await sb.getAllAssetsWithPlatform()).single.asset.name,
          'remote-card',
        );
        expect(
          await cb.customItemNames('balance'),
          owner == 'AAA' ? ['A-specific'] : isEmpty,
        );
        expect(
          (await cb.merchantCatalogFor(
            b,
            name,
            knownMerchants: {b: name},
          )).templates,
          isEmpty,
        );
      } finally {
        await c.read(appDatabaseProvider).close();
        c.dispose();
      }
    });
  }

  test(
    'restore discards committed WAL from an interrupted candidate preflight',
    () async {
      final live = File('${directory.path}/stale-candidate.db');
      final writer = sqlite.sqlite3.open(live.path);
      try {
        DatabaseEncryptionService.applyKey(writer, key);
        writer.execute('PRAGMA journal_mode=WAL');
        writer.execute('PRAGMA wal_autocheckpoint=0');
        writer.execute('CREATE TABLE fixture(value TEXT NOT NULL)');
        writer.execute("INSERT INTO fixture VALUES('stale-candidate-in-wal')");
        for (final suffix in const ['', '-wal', '-shm']) {
          await File(
            '${live.path}$suffix',
          ).copy('${databaseFile.path}.restore.tmp$suffix');
        }
      } finally {
        writer.close();
      }
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {},
          reopenAndVerify: () async {
            final restored = sqlite.sqlite3.open(databaseFile.path);
            try {
              DatabaseEncryptionService.applyKey(restored, key);
              expect(
                restored.select('SELECT value FROM fixture').single['value'],
                'snapshot',
              );
            } finally {
              restored.close();
            }
          },
        ),
      );
      await service.restoreBackup(backupFile.path);
      for (final suffix in const ['', '-wal', '-shm']) {
        expect(
          await File('${databaseFile.path}.restore.tmp$suffix').exists(),
          isFalse,
        );
      }
    },
  );

  test(
    'provider restore rebuilds the graph, clears session and can read/write',
    () async {
      final container = ProviderContainer();
      final derived = FutureProvider((ref) async {
        final service = ref.watch(assetServiceProvider);
        return service.getAllAssetsWithPlatform();
      });
      final subscription = container.listen(derived, (_, _) {});
      try {
        final oldDatabase = container.read(appDatabaseProvider);
        final oldSession = container.read(sessionManagerProvider);
        await oldSession.saveFixtureSession(
          container.read(appDatabaseProvider),
          'fixture-user',
        );
        await container
            .read(assetServiceProvider)
            .createStoredValueAsset(platformId: 1, name: 'baseline');
        final backup = await BackupService().createBackup();
        final beforeRestoreDb = container.read(appDatabaseProvider);
        final beforeRestoreSession = container.read(sessionManagerProvider);
        final beforeRestoreService = container.read(assetServiceProvider);
        await beforeRestoreService.createStoredValueAsset(
          platformId: 1,
          name: 'newer',
        );
        container.invalidate(derived);
        expect(await container.read(derived.future), hasLength(2));
        await BackupService().restoreBackup(backup);
        expect(
          container.read(appDatabaseProvider),
          isNot(same(beforeRestoreDb)),
        );
        expect(
          container.read(sessionManagerProvider),
          isNot(same(beforeRestoreSession)),
        );
        expect(
          container.read(assetServiceProvider),
          isNot(same(beforeRestoreService)),
        );
        expect(
          await container.read(sessionManagerProvider).getCurrentUserId(),
          isNull,
        );
        await expectLater(
          container.read(derived.future),
          throwsA(isA<StateError>()),
        );
        final newDatabase = container.read(appDatabaseProvider);
        final authenticated = AssetService(
          newDatabase,
          currentUserId: () async => 'fixture-user',
        );
        expect(
          (await authenticated.getAllAssetsWithPlatform()).map(
            (a) => a.asset.name,
          ),
          ['baseline'],
        );
        await authenticated.createStoredValueAsset(
          platformId: 1,
          name: 'after restore',
        );
        expect(await authenticated.getAllAssetsWithPlatform(), hasLength(2));
        await expectLater(
          oldDatabase.customSelect('SELECT 1').get(),
          throwsA(anything),
        );
      } finally {
        subscription.close();
        // The current close is awaited so the scratch fixture is removable.
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  test(
    'failed application reopen rolls the active file back before reuse',
    () async {
      final incompatible = sqlite.sqlite3.open(backupFile.path);
      DatabaseEncryptionService.applyKey(incompatible, key);
      // quick_check succeeds, but a current-version backup without application
      // tables cannot be opened and used by the application's connection graph.
      incompatible.execute('PRAGMA user_version = 12');
      incompatible.close();
      final container = ProviderContainer();
      try {
        await container
            .read(sessionManagerProvider)
            .saveFixtureSession(
              container.read(appDatabaseProvider),
              'fixture-user',
            );
        await container
            .read(assetServiceProvider)
            .createStoredValueAsset(platformId: 1, name: 'original asset');
        await expectLater(
          container.read(backupServiceProvider).restoreBackup(backupFile.path),
          throwsA(anything),
        );
        final database = container.read(appDatabaseProvider);
        final assets = AssetService(
          database,
          currentUserId: () async => 'fixture-user',
        );
        expect(
          (await assets.getAllAssetsWithPlatform()).map(
            (row) => row.asset.name,
          ),
          ['original asset'],
        );
        await assets.createStoredValueAsset(
          platformId: 1,
          name: 'rollback write',
        );
        expect(await assets.getAllAssetsWithPlatform(), hasLength(2));
      } finally {
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  for (final defect in ['users-only', 'missing-table', 'missing-column']) {
    test(
      'current schema $defect rolls back with assets and session intact',
      () async {
        final container = ProviderContainer();
        try {
          await container
              .read(sessionManagerProvider)
              .saveFixtureSession(
                container.read(appDatabaseProvider),
                'fixture-user',
              );
          await container
              .read(assetServiceProvider)
              .createStoredValueAsset(platformId: 1, name: 'original asset');
          final candidatePath = defect == 'users-only'
              ? '${directory.path}/users-only.db'
              : await container.read(backupServiceProvider).createBackup();
          final candidate = sqlite.sqlite3.open(candidatePath);
          try {
            DatabaseEncryptionService.applyKey(candidate, key);
            if (defect == 'users-only') {
              candidate.execute('CREATE TABLE users (id TEXT)');
            } else if (defect == 'missing-table') {
              candidate.execute('DROP TABLE device_links');
            } else {
              candidate.execute(
                'ALTER TABLE device_links DROP COLUMN device_name',
              );
            }
            candidate.execute(
              'PRAGMA user_version = ${AppDatabase.schemaVersionValue}',
            );
          } finally {
            candidate.close();
          }
          await expectLater(
            container.read(backupServiceProvider).restoreBackup(candidatePath),
            throwsA(
              defect == 'users-only'
                  ? isA<FormatException>()
                  : isA<sqlite.SqliteException>(),
            ),
          );
          expect(
            await container.read(sessionManagerProvider).getCurrentUserId(),
            'fixture-user',
          );
          final assets = container.read(assetServiceProvider);
          expect(
            (await assets.getAllAssetsWithPlatform()).map(
              (row) => row.asset.name,
            ),
            ['original asset'],
          );
          await assets.createStoredValueAsset(
            platformId: 1,
            name: 'rollback write',
          );
          expect(await assets.getAllAssetsWithPlatform(), hasLength(2));
          expect(
            await File('${databaseFile.path}.restore-old').exists(),
            isFalse,
          );
          expect(
            await container
                .read(appDatabaseProvider)
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE name = '__omnipass_restore_probe'",
                )
                .get(),
            isEmpty,
          );
        } finally {
          await container.read(appDatabaseProvider).close();
          container.dispose();
        }
      },
    );
  }

  test(
    'ordinary operations are rejected throughout the closed restore window',
    () async {
      final container = ProviderContainer();
      try {
        final database = container.read(appDatabaseProvider);
        final assets = container.read(assetServiceProvider);
        await container
            .read(sessionManagerProvider)
            .saveFixtureSession(
              container.read(appDatabaseProvider),
              'fixture-user',
            );
        await assets.createStoredValueAsset(platformId: 1, name: 'baseline');
        final backup = await container
            .read(backupServiceProvider)
            .createBackup();
        final cachedDatabase = container.read(appDatabaseProvider);
        final cachedAssets = container.read(assetServiceProvider);
        final maintenanceError = throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('数据库维护'),
          ),
        );
        await container
            .read(backupServiceProvider)
            .restoreBackup(
              backup,
              beforeReplace: () async {
                await expectLater(
                  cachedDatabase.customSelect('SELECT 1').get(),
                  maintenanceError,
                );
                await expectLater(
                  cachedAssets.getAllAssetsWithPlatform(),
                  maintenanceError,
                );
                await expectLater(
                  container
                      .read(appDatabaseProvider)
                      .customStatement('CREATE TABLE forbidden (id INTEGER)'),
                  maintenanceError,
                );
              },
            );
        expect(
          await container.read(sessionManagerProvider).getCurrentUserId(),
          isNull,
        );
        await expectLater(
          database.customSelect('SELECT 1').get(),
          throwsA(anything),
        );
      } finally {
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  test('failed real BEGIN releases its lease before any rollback', () async {
    final container = ProviderContainer();
    final capture = _CaptureTransactionOpen();
    Future<String>? backup;
    var completed = false;
    try {
      final database = container.read(appDatabaseProvider);
      await database.customStatement('BEGIN');
      await expectLater(
        database.runWithInterceptor(
          () => database.transaction(() async => fail('BEGIN must fail first')),
          interceptor: capture,
        ),
        throwsA(
          isA<sqlite.SqliteException>().having(
            (error) => error.message,
            'message',
            contains('within a transaction'),
          ),
        ),
      );
      await database.customStatement('ROLLBACK');
      backup = container.read(backupServiceProvider).createBackup().then((
        path,
      ) {
        completed = true;
        return path;
      });
      // The timeout is the regression assertion, not a timeout on the operation:
      // the finally block can release an old buggy lease and await full cleanup.
      await backup.timeout(const Duration(seconds: 2));
      expect(completed, isTrue);
      DatabaseEncryptionService.verifyEncryptedDatabase(
        File(await backup),
        key,
      );
      try {
        await capture.attempted!.rollback();
      } catch (_) {}
      // A double admission release makes this next empty drain hang.
      final nextBackup = await container
          .read(backupServiceProvider)
          .createBackup()
          .timeout(const Duration(seconds: 2));
      DatabaseEncryptionService.verifyEncryptedDatabase(File(nextBackup), key);
    } finally {
      // A later Drift/caller termination must be harmless for lease accounting.
      try {
        await capture.attempted?.rollback();
      } catch (_) {}
      if (backup != null) await backup;
      await container.read(appDatabaseProvider).close();
      container.dispose();
    }
  });

  test(
    'backup drains an in-flight transaction before checkpoint and close',
    () async {
      final container = ProviderContainer();
      final entered = Completer<void>();
      final release = Completer<void>();
      Future<String>? backup;
      try {
        final database = container.read(appDatabaseProvider);
        await database.customSelect('SELECT COUNT(*) FROM users').get();
        final transaction = database.transaction(() async {
          await database.customStatement(
            'CREATE TABLE drained_transaction (value TEXT)',
          );
          entered.complete();
          await release.future;
          await database.customStatement(
            "INSERT INTO drained_transaction VALUES ('committed')",
          );
        });
        await entered.future;
        backup = container.read(backupServiceProvider).createBackup();
        release.complete();
        await transaction;
        final snapshot = sqlite.sqlite3.open(await backup);
        try {
          DatabaseEncryptionService.applyKey(snapshot, key);
          expect(
            snapshot
                .select('SELECT value FROM drained_transaction')
                .single['value'],
            'committed',
          );
        } finally {
          snapshot.close();
        }
      } finally {
        if (!release.isCompleted) release.complete();
        if (backup != null) {
          try {
            await backup;
          } catch (_) {}
        }
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  test(
    'failed rollback clears the session and leaves a latched safe state',
    () async {
      final container = ProviderContainer();
      try {
        final oldSession = container.read(sessionManagerProvider);
        await oldSession.saveFixtureSession(
          container.read(appDatabaseProvider),
          'fixture-user',
        );
        await container
            .read(appDatabaseProvider)
            .customSelect('SELECT COUNT(*) FROM users')
            .get();
        await expectLater(
          container
              .read(backupServiceProvider)
              .restoreBackup(
                backupFile.path,
                beforeReplace: () async {
                  // Candidate preflight already passed. Fail replacement and
                  // corrupt the isolated original to exercise failed recovery.
                  final original = sqlite.sqlite3.open(databaseFile.path);
                  try {
                    DatabaseEncryptionService.applyKey(original, key);
                    original.execute('DROP TABLE users');
                  } finally {
                    original.close();
                  }
                  throw StateError('synthetic replacement failure');
                },
              ),
          throwsA(isA<BackupRecoveryException>()),
        );
        expect(await oldSession.getCurrentUserId(), isNull);
        final locked = throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('安全锁定'),
          ),
        );
        await expectLater(
          container.read(appDatabaseProvider).customSelect('SELECT 1').get(),
          locked,
        );
        await expectLater(
          container.read(backupServiceProvider).createBackup(),
          throwsA(anything),
        );
        await expectLater(
          container.read(appDatabaseProvider).customSelect('SELECT 1').get(),
          locked,
        );
      } finally {
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  test(
    'failed reopen closes the candidate and restores original sidecars before verification',
    () async {
      final events = <String>[];
      final originals = <String, List<int>>{};
      sqlite.Database? live = sqlite.sqlite3.open(databaseFile.path);
      DatabaseEncryptionService.applyKey(live, key);
      live.execute('PRAGMA journal_mode = WAL');
      live.execute("INSERT INTO fixture VALUES ('original-wal')");
      var attempts = 0;
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {
            events.add('close-original');
            live!.execute('PRAGMA wal_checkpoint(TRUNCATE)');
            for (final suffix in ['-wal', '-shm']) {
              originals[suffix] = await File(
                '${databaseFile.path}$suffix',
              ).readAsBytes();
            }
            live!.close();
            live = null;
            // Persist the exact post-checkpoint sidecar set to exercise retaining
            // sidecars even on platforms that normally remove them during close.
            for (final entry in originals.entries) {
              await File(
                '${databaseFile.path}${entry.key}',
              ).writeAsBytes(entry.value);
            }
          },
          reopenAndVerify: () async {
            attempts++;
            events.add(attempts == 1 ? 'verify-candidate' : 'verify-original');
            if (attempts == 2) {
              expect(live, isNull);
              for (final entry in originals.entries) {
                expect(
                  await File('${databaseFile.path}${entry.key}').readAsBytes(),
                  entry.value,
                );
              }
            }
            live = sqlite.sqlite3.open(databaseFile.path);
            DatabaseEncryptionService.applyKey(live!, key);
            if (attempts == 1) {
              live!.execute('PRAGMA journal_mode = WAL');
              live!.execute("INSERT INTO fixture VALUES ('candidate-wal')");
              throw StateError('injected candidate verification failure');
            }
            expect(
              live!
                  .select('SELECT value FROM fixture')
                  .map((row) => row['value']),
              ['current', 'original-wal'],
            );
            live!.execute(
              "INSERT INTO fixture VALUES ('verified-recovery-write')",
            );
          },
          discardConnection: () async {
            events.add('discard-candidate');
            live?.close();
            live = null;
          },
          finishMaintenance: () async => events.add('release'),
          afterRestore: () async => fail('a failed restore must not complete'),
        ),
      );
      try {
        await expectLater(
          service.restoreBackup(backupFile.path),
          throwsA(isA<StateError>()),
        );
        expect(events, [
          'close-original',
          'verify-candidate',
          'discard-candidate',
          'verify-original',
          'release',
        ]);
        expect(
          live!.select('SELECT value FROM fixture').last['value'],
          'verified-recovery-write',
        );
        expect(
          await File('${databaseFile.path}.restore-old').exists(),
          isFalse,
        );
      } finally {
        live?.close();
      }
    },
  );

  test(
    'restore holds the barrier through verified reopen and session cleanup',
    () async {
      final container = ProviderContainer();
      try {
        await container
            .read(sessionManagerProvider)
            .saveFixtureSession(
              container.read(appDatabaseProvider),
              'fixture-user',
            );
        await container
            .read(assetServiceProvider)
            .createStoredValueAsset(platformId: 1, name: 'baseline');
        final backup = await container
            .read(backupServiceProvider)
            .createBackup();
        final lifecycle = container.read(backupServiceProvider).lifecycle!;
        final blocked = throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('数据库维护'),
          ),
        );
        final events = <String>[];
        await BackupService(
          lifecycle: BackupDatabaseLifecycle(
            checkpointAndClose: lifecycle.checkpointAndClose,
            discardConnection: lifecycle.discardConnection,
            onRecoveryFailure: lifecycle.onRecoveryFailure,
            reopenAndVerify: () async {
              await lifecycle.reopenAndVerify();
              events.add('verified');
              await expectLater(
                container
                    .read(appDatabaseProvider)
                    .customSelect('SELECT 1')
                    .get(),
                blocked,
              );
              expect(
                await container.read(sessionManagerProvider).getCurrentUserId(),
                'fixture-user',
              );
            },
            afterRestore: () async {
              await lifecycle.afterRestore!();
              events.add('session-cleared');
              await expectLater(
                container
                    .read(appDatabaseProvider)
                    .customSelect('SELECT 1')
                    .get(),
                blocked,
              );
              expect(
                await container.read(sessionManagerProvider).getCurrentUserId(),
                isNull,
              );
            },
            finishMaintenance: () async {
              events.add('release');
              await lifecycle.finishMaintenance!();
            },
          ),
        ).restoreBackup(backup);
        expect(events, ['verified', 'session-cleared', 'release']);
        expect(
          await container
              .read(appDatabaseProvider)
              .customSelect('SELECT 1')
              .get(),
          hasLength(1),
        );
      } finally {
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  test(
    'provider listeners cannot inherit the verifier maintenance privilege',
    () async {
      final container = ProviderContainer();
      final probes = <Future<Object>>[];
      try {
        await container
            .read(sessionManagerProvider)
            .saveFixtureSession(
              container.read(appDatabaseProvider),
              'fixture-user',
            );
        await container
            .read(assetServiceProvider)
            .createStoredValueAsset(platformId: 1, name: 'baseline');
        final backup = await container
            .read(backupServiceProvider)
            .createBackup();
        final subscription = container.listen(appDatabaseProvider, (_, next) {
          probes.add(
            next
                .customSelect('SELECT 1')
                .get()
                .then<Object>(
                  (_) => 'business query bypassed maintenance',
                  onError: (Object error) => error,
                ),
          );
        });
        try {
          await container.read(backupServiceProvider).restoreBackup(backup);
          expect(probes, isNotEmpty);
          expect(
            await Future.wait(probes),
            everyElement(
              isA<StateError>().having(
                (error) => error.message,
                'message',
                contains('数据库维护'),
              ),
            ),
          );
        } finally {
          subscription.close();
        }
      } finally {
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  test(
    'partial close recovery awaits the old handle before building a new graph',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      var created = 0;
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWith((ref) {
            created++;
            final database = created == 1
                ? _DelayedCloseDatabase(entered, release)
                : AppDatabase();
            ref.onDispose(database.close);
            return database;
          }),
        ],
      );
      Future<void>? operation;
      try {
        await container
            .read(appDatabaseProvider)
            .customSelect('SELECT COUNT(*) FROM users')
            .get();
        final lifecycle = container.read(backupServiceProvider).lifecycle!;
        operation = expectLater(
          BackupService(
            lifecycle: BackupDatabaseLifecycle(
              // Model a checkpoint/close failure that leaves its old handle alive.
              checkpointAndClose: () async =>
                  throw StateError('checkpoint failed before close'),
              reopenAndVerify: lifecycle.reopenAndVerify,
              discardConnection: lifecycle.discardConnection,
              finishMaintenance: lifecycle.finishMaintenance,
              onRecoveryFailure: lifecycle.onRecoveryFailure,
            ),
          ).createBackup(),
          throwsA(isA<StateError>()),
        );
        await entered.future;
        expect(
          created,
          1,
          reason:
              'must not open a second connection while old close is pending',
        );
        release.complete();
        await operation;
        expect(created, 2);
      } finally {
        if (!release.isCompleted) release.complete();
        if (operation != null) await operation;
        await container.read(appDatabaseProvider).close();
        container.dispose();
      }
    },
  );

  test(
    'restore checkpoints, closes and verifies the reopened encrypted file',
    () async {
      final events = <String>[];
      sqlite.Database? live = sqlite.sqlite3.open(databaseFile.path);
      DatabaseEncryptionService.applyKey(live, key);
      live.execute('PRAGMA journal_mode = WAL');
      live.execute("INSERT INTO fixture VALUES ('newer-wal')");
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {
            events.add('close');
            live!.execute('PRAGMA wal_checkpoint(TRUNCATE)');
            live!.close();
            live = null;
          },
          reopenAndVerify: () async {
            events.add('reopen');
            live = sqlite.sqlite3.open(databaseFile.path);
            DatabaseEncryptionService.applyKey(live!, key);
            expect(
              live!.select('SELECT value FROM fixture').single['value'],
              'snapshot',
            );
            live!.execute("INSERT INTO fixture VALUES ('post-restore-write')");
          },
        ),
      );
      try {
        await service.restoreBackup(
          backupFile.path,
          beforeReplace: () async {},
        );
        expect(events, ['close', 'reopen']);
        expect(
          live!.select('SELECT value FROM fixture').map((row) => row['value']),
          ['snapshot', 'post-restore-write'],
        );
        final preserved = databaseFile.parent
            .listSync()
            .whereType<File>()
            .where((file) => file.path.contains('omnipass_before_restore_'))
            .single;
        expect(
          await DatabaseEncryptionService.hasPlaintextHeader(preserved),
          isFalse,
        );
        final original = sqlite.sqlite3.open(preserved.path);
        try {
          DatabaseEncryptionService.applyKey(original, key);
          expect(
            original
                .select('SELECT value FROM fixture')
                .map((row) => row['value']),
            ['current', 'newer-wal'],
          );
        } finally {
          original.close();
        }
      } finally {
        live?.close();
      }
    },
  );

  test(
    'backup includes committed WAL data only after checkpoint and close',
    () async {
      final events = <String>[];
      sqlite.Database? live = sqlite.sqlite3.open(databaseFile.path);
      DatabaseEncryptionService.applyKey(live, key);
      live.execute('PRAGMA journal_mode = WAL');
      live.execute("INSERT INTO fixture VALUES ('committed-in-wal')");
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {
            events.add('close');
            live!.execute('PRAGMA wal_checkpoint(TRUNCATE)');
            live!.close();
            live = null;
          },
          reopenAndVerify: () async {
            events.add('reopen');
            live = sqlite.sqlite3.open(databaseFile.path);
            DatabaseEncryptionService.applyKey(live!, key);
            live!.execute("INSERT INTO fixture VALUES ('after-backup')");
          },
        ),
      );
      try {
        final path = await service.createBackup();
        expect(events, ['close', 'reopen']);
        final snapshot = sqlite.sqlite3.open(path);
        try {
          DatabaseEncryptionService.applyKey(snapshot, key);
          expect(
            snapshot
                .select('SELECT value FROM fixture')
                .map((row) => row['value']),
            ['current', 'committed-in-wal'],
          );
        } finally {
          snapshot.close();
        }
        expect(
          await DatabaseEncryptionService.hasPlaintextHeader(File(path)),
          isFalse,
        );
      } finally {
        live?.close();
      }
    },
  );

  test('backup and restore share a gate across service instances', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    final lifecycle = BackupDatabaseLifecycle(
      checkpointAndClose: () async {
        if (!entered.isCompleted) entered.complete();
        await release.future;
      },
      reopenAndVerify: () async {},
    );
    final first = BackupService(lifecycle: lifecycle);
    final second = BackupService(lifecycle: lifecycle);
    final restore = first.restoreBackup(backupFile.path);
    await entered.future;
    try {
      await expectLater(second.createBackup(), throwsA(isA<StateError>()));
      await expectLater(
        second.deleteBackup(backupFile.path),
        throwsA(isA<StateError>()),
      );
    } finally {
      release.complete();
      await restore;
    }
    // The gate must also release after completion.
    await second.createBackup();
  });

  test(
    'failed replacement rolls back and reopens the original encrypted database',
    () async {
      var reopened = false;
      var completedRestore = false;
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {},
          reopenAndVerify: () async {
            final db = sqlite.sqlite3.open(databaseFile.path);
            try {
              DatabaseEncryptionService.applyKey(db, key);
              expect(
                db.select('SELECT value FROM fixture').single['value'],
                'current',
              );
              db.execute("INSERT INTO fixture VALUES ('recovery-write')");
              reopened = true;
            } finally {
              db.close();
            }
          },
          afterRestore: () async => completedRestore = true,
        ),
      );
      await expectLater(
        service.restoreBackup(
          backupFile.path,
          beforeReplace: () async {
            // A real file-operation failure after displacement, not a mock success.
            await File('${databaseFile.path}.restore.tmp').delete();
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(reopened, isTrue);
      expect(completedRestore, isFalse);
      DatabaseEncryptionService.verifyEncryptedDatabase(databaseFile, key);
      expect(await backupFile.exists(), isTrue);
      expect(
        databaseFile.parent.listSync().where(
          (entry) => entry.path.contains('before_restore'),
        ),
        hasLength(1),
      );
    },
  );

  test(
    'failed reopen never completes restore and keeps the original encrypted snapshot',
    () async {
      var completedRestore = false;
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {},
          reopenAndVerify: () async =>
              throw StateError('read-write-verification-failed'),
          afterRestore: () async => completedRestore = true,
        ),
      );
      await expectLater(
        service.restoreBackup(backupFile.path),
        throwsA(isA<BackupRecoveryException>()),
      );
      expect(completedRestore, isFalse);
      final active = sqlite.sqlite3.open(databaseFile.path);
      try {
        DatabaseEncryptionService.applyKey(active, key);
        expect(
          active.select('SELECT value FROM fixture').single['value'],
          'current',
        );
      } finally {
        active.close();
      }
      final preserved = databaseFile.parent
          .listSync()
          .whereType<File>()
          .where((entry) => entry.path.contains('before_restore'))
          .single;
      DatabaseEncryptionService.verifyEncryptedDatabase(preserved, key);
      expect(
        await DatabaseEncryptionService.hasPlaintextHeader(preserved),
        isFalse,
      );
    },
  );

  test(
    'saved-file cleanup failure is reported and latches safe state',
    () async {
      final container = ProviderContainer();
      var permissionsLocked = false;
      // Independent LIFO teardown callbacks all run even when an earlier
      // cleanup fails; the test runner retains body and cleanup errors.
      addTearDown(() {
        container.dispose();
        expect(
          BackupService.defaultLifecycle,
          isNull,
          reason: 'fixture must release its default coordinator',
        );
      });
      addTearDown(() => container.read(appDatabaseProvider).close());
      addTearDown(() async {
        for (final path in [directory.path, databaseFile.parent.path]) {
          final result = await Process.run('chmod', ['0700', path]);
          expect(
            result.exitCode,
            0,
            reason: 'restore isolated fixture permissions',
          );
        }
      });
      await container
          .read(sessionManagerProvider)
          .saveFixtureSession(
            container.read(appDatabaseProvider),
            'fixture-user',
          );
      await container
          .read(assetServiceProvider)
          .createStoredValueAsset(platformId: 1, name: 'snapshot asset');
      final backup = await container.read(backupServiceProvider).createBackup();
      await container
          .read(assetServiceProvider)
          .createStoredValueAsset(platformId: 1, name: 'newer asset');
      final lifecycle = container.read(backupServiceProvider).lifecycle!;
      await expectLater(
        BackupService(
          lifecycle: BackupDatabaseLifecycle(
            checkpointAndClose: lifecycle.checkpointAndClose,
            reopenAndVerify: lifecycle.reopenAndVerify,
            discardConnection: lifecycle.discardConnection,
            finishMaintenance: lifecycle.finishMaintenance,
            onRecoveryFailure: lifecycle.onRecoveryFailure,
            afterRestore: () async {
              await lifecycle.afterRestore!();
              final result = await Process.run('chmod', [
                '0500',
                databaseFile.parent.path,
              ]);
              expect(result.exitCode, 0);
              permissionsLocked = true;
            },
          ),
        ).restoreBackup(backup),
        throwsA(
          isA<BackupRestoreFinalizationException>()
              .having(
                (error) => error.cause,
                'cause',
                isA<FileSystemException>(),
              )
              .having(
                (error) => error.toString(),
                'UI message',
                contains('安全锁定'),
              ),
        ),
      );
      expect(permissionsLocked, isTrue);
      expect(
        await container.read(sessionManagerProvider).getCurrentUserId(),
        isNull,
      );
      final saved = File('${databaseFile.path}.restore-old');
      expect(await saved.exists(), isTrue);
      // Committed snapshot stays installed; the retained original is intact.
      for (final entry in [(databaseFile, 1), (saved, 2)]) {
        final disk = sqlite.sqlite3.open(entry.$1.path);
        try {
          DatabaseEncryptionService.applyKey(disk, key);
          expect(
            disk.select('SELECT COUNT(*) AS n FROM asset_base').single['n'],
            entry.$2,
          );
        } finally {
          disk.close();
        }
      }
      await expectLater(
        container.read(appDatabaseProvider).customSelect('SELECT 1').get(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            contains('安全锁定'),
          ),
        ),
      );
      await expectLater(
        container.read(backupServiceProvider).createBackup(),
        throwsA(anything),
      );
      await expectLater(
        container.read(appDatabaseProvider).customSelect('SELECT 1').get(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'persistent latch',
            contains('安全锁定'),
          ),
        ),
      );
    },
  );

  test(
    'wrong key is rejected before closing or touching the current file',
    () async {
      final original = await databaseFile.readAsBytes();
      var closed = false;
      SecureStorageService.setBackendForTesting(_MemorySecrets());
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => closed = true,
          reopenAndVerify: () async {},
        ),
      );
      await expectLater(
        service.restoreBackup(backupFile.path),
        throwsA(anything),
      );
      expect(closed, isFalse);
      expect(await databaseFile.readAsBytes(), original);
    },
  );

  test(
    'close and reopen errors are both reported without replacing the original',
    () async {
      final original = await databaseFile.readAsBytes();
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async => throw StateError('close-failed'),
          reopenAndVerify: () async => throw StateError('reopen-failed'),
        ),
      );
      await expectLater(
        service.restoreBackup(backupFile.path),
        throwsA(
          predicate<Object>(
            (error) =>
                error.toString().contains('close-failed') &&
                error.toString().contains('reopen-failed'),
          ),
        ),
      );
      expect(await databaseFile.readAsBytes(), original);
    },
  );

  test('versioned backup names retain automatic backup scheduling', () {
    expect(
      BackupService.parseBackupTimestamp('omnipass_v11_20261013_093015_123.db'),
      DateTime(2026, 10, 13, 9, 30, 15),
    );
  });

  test(
    'restore refuses a close-only callback without verified reopen',
    () async {
      expect(
        BackupService.defaultLifecycle,
        isNull,
        reason: 'no coordinator is this rejection test precondition',
      );
      final original = await databaseFile.readAsBytes();
      await expectLater(
        BackupService().restoreBackup(
          backupFile.path,
          beforeReplace: () async {},
        ),
        throwsA(isA<StateError>()),
      );
      expect(await databaseFile.readAsBytes(), original);
    },
  );
  // Keep real filesystem and provider cases ahead of the widget binding's
  // fake-async lifecycle. The serial runner otherwise times out later cases.
  testWidgets('settings restore returns to login only after verified reopen', (
    tester,
  ) async {
    final container = ProviderContainer();
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(
          path: '/settings',
          builder: (_, _) => const SettingsCenterPage(),
        ),
        GoRoute(
          path: '/login',
          builder: (_, _) => const Scaffold(body: Text('LOGIN FIXTURE')),
        ),
      ],
    );
    try {
      final restoreCopy = await tester.runAsync(() async {
        final service = container.read(assetServiceProvider);
        await container
            .read(sessionManagerProvider)
            .saveFixtureSession(
              container.read(appDatabaseProvider),
              'fixture-user',
            );
        await service.createStoredValueAsset(platformId: 1, name: 'baseline');
        final backup = await container
            .read(backupServiceProvider)
            .createBackup();
        final copy = await File(backup).copy(
          '${databaseFile.parent.path}/omnipass_before_restore_20261112_010101_000.db',
        );
        return copy.path;
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.runAsync(() async => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      await tester.tap(find.text('数据管理'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('数据备份'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('数据备份'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => tester.tap(find.text('恢复备份')));
      final backupRow = find.text(File(restoreCopy!).uri.pathSegments.last);
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () async => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
        if (backupRow.evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();
      expect(backupRow, findsOneWidget);
      expect(find.text('恢复前副本'), findsOneWidget);
      await tester.tap(backupRow);
      await tester.pumpAndSettle();
      expect(find.text('验证备份账号'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'fixture-password');
      await tester.pump();
      await tester.runAsync(() => tester.tap(find.text('验证并恢复')));
      // 恢复是真实文件 IO：全量串行执行时机器负载高，固定 250ms 会不足。
      // 这里轮询等待恢复完成（最多 10s），避免把机器负载当成产品缺陷。
      for (var i = 0; i < 100; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump();
        if (find.text('LOGIN FIXTURE').evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();
      expect(find.text('LOGIN FIXTURE'), findsOneWidget);
      expect(
        await container.read(sessionManagerProvider).getCurrentUserId(),
        isNull,
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => container.read(appDatabaseProvider).close());
      container.dispose();
      router.dispose();
    }
  });
}
