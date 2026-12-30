import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/backup_service.dart';
import 'package:omnipass/services/trust_lifecycle.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' as sql;
import 'support/temp_workspace.dart';
import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late MockSecureStorageBackend backend;
  late String key;
  setUp(() async {
    dir = await createTestDirectory('trust-restore-');
    SharedPreferences.setMockInitialValues({});
    backend = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(backend);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => dir.path,
        );
    key = await DatabaseEncryptionService.getOrCreateKey();
    for (final name in ['omnipass.db', 'backup.db']) {
      final db = AppDatabase.test(NativeDatabase(
        File('${dir.path}/$name'),
        setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
      ));
      try {
        await db.customStatement('CREATE TABLE fixture(value TEXT)');
        await db.customStatement('INSERT INTO fixture VALUES (?)', [name]);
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
    await dir.delete(recursive: true);
  });
  test(
    'restore strict deny must persist before checkpoint and any replacement',
    () async {
      var closed = 0;
      final service = BackupService(
        lifecycle: BackupDatabaseLifecycle(
          checkpointAndClose: () async {
            closed++;
          },
          reopenAndVerify: () async {},
        ),
      );
      backend.writeError = StateError('secure unavailable');
      await expectLater(
        service.restoreBackup('${dir.path}/backup.db'),
        throwsStateError,
      );
      expect(closed, 0);
      final raw = sql.sqlite3.open('${dir.path}/omnipass.db');
      DatabaseEncryptionService.applyKey(raw, key);
      expect(
        raw.select('SELECT value FROM fixture').single['value'],
        'omnipass.db',
      );
      raw.close();
    },
  );
  test('successful restore retains committedDisabled secure fence', () async {
    final service = BackupService(
      lifecycle: BackupDatabaseLifecycle(
        checkpointAndClose: () async {
          expect(backend.values['trust:v2/restore/deny'], isNotNull);
        },
        reopenAndVerify: () async {},
      ),
    );
    await service.restoreBackup('${dir.path}/backup.db');
    expect(
      backend.values['trust:v2/restore/deny'],
      contains('committedDisabled'),
    );
  });
  test(
    'restored active trust is persistently suspended before normal work resumes',
    () async {
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      await db.customStatement(
        "INSERT INTO trust_account_fences VALUES ('A',1,'active',NULL)",
      );
      await TrustLifecycle.disableRestoredDatabase(db);
      expect(
        (await db
                .customSelect('SELECT * FROM trust_account_fences')
                .getSingle())
            .data['status'],
        'suspended',
      );
    },
  );
}
