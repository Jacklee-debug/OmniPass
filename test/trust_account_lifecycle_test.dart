import 'dart:convert';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/auth_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AuthService auth;
  late MockSecureStorageBackend backend;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(backend);
    db = AppDatabase.test(NativeDatabase.memory());
    auth = AuthService(db);
  });
  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
  });
  test(
    'password change durably denies trust and advances exact account fence',
    () async {
      final u = await auth.register(
        username: 'alice',
        email: 'alice@example.test',
        password: 'old-password',
      );
      await db.customStatement(
        "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
        [u.id],
      );
      await auth.changePassword(
        userId: u.id,
        currentPassword: 'old-password',
        newPassword: 'new-password',
      );
      final row =
          (await db
                  .customSelect('SELECT * FROM trust_account_fences')
                  .getSingle())
              .data;
      expect(row['auth_generation'], 2);
      expect(row['status'], 'suspended');
      expect(
        backend
            .values['trust:v2/account/${base64Url.encode(utf8.encode(u.id))}/deny'],
        isNotNull,
      );
      expect(
        (await auth.login(username: 'alice', password: 'new-password')).id,
        u.id,
      );
    },
  );
  test(
    'recovery reset suspends trust, preserving independent password login',
    () async {
      final u = await auth.register(
        username: 'reset-account',
        email: 'reset@example.test',
        password: 'old-password',
      );
      await db.customStatement(
        "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
        [u.id],
      );
      await auth.resetPassword(
        username: u.username,
        email: u.email,
        newPassword: 'new-password',
      );
      expect(
        (await db
                .customSelect('SELECT * FROM trust_account_fences')
                .getSingle())
            .data['status'],
        'suspended',
      );
    },
  );
  test(
    'account deletion retires its fence while business clear leaves trust alone',
    () async {
      final u = await auth.register(
        username: 'delete-account',
        email: 'delete@example.test',
        password: 'old-password',
      );
      await db.customStatement(
        "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
        [u.id],
      );
      await auth.clearUserData(u.id);
      expect(
        (await db
                .customSelect('SELECT * FROM trust_account_fences')
                .getSingle())
            .data['status'],
        'active',
      );
      await auth.deleteAccount(userId: u.id, password: 'old-password');
      expect(
        (await db
                .customSelect('SELECT * FROM trust_account_fences')
                .getSingle())
            .data['status'],
        'deleted',
      );
      expect(
        backend.values.keys.any((k) => k.startsWith('trust:v2/account/')),
        isTrue,
      );
    },
  );
  test('trust deny persistence failure aborts password update', () async {
    final u = await auth.register(
      username: 'fail-account',
      email: 'fail@example.test',
      password: 'old-password',
    );
    await db.customStatement(
      "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
      [u.id],
    );
    backend.writeError = StateError('injected');
    await expectLater(
      auth.changePassword(
        userId: u.id,
        currentPassword: 'old-password',
        newPassword: 'new-password',
      ),
      throwsA(same(backend.writeError)),
    );
    expect((await db.getUserById(u.id))!.passwordHash, u.passwordHash);
  });
}
