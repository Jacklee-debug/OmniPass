import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/auth_service.dart';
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
    SecureStorageService.resetBackendForTesting();
    await db.close();
  });

  test(
    'account deletion removes only its recovery hash including legacy preferences',
    () async {
      final user = await auth.register(
        username: 'alice',
        email: 'alice@example.test',
        password: 'old-password',
      );
      await RecoveryCodeService.save('alice', 'ABCD-EFGH-JKLM');
      await RecoveryCodeService.save('bob', 'WXYZ-2345-6789');
      backend.values['pairing_keys'] = 'historical-escrow';
      final bobHash = backend.values['recovery_code_hash:bob'];
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('secure_recovery_code_hash:alice', 'legacy-alice');
      await prefs.setString('secure_recovery_code_hash:bob', 'legacy-bob');

      await auth.deleteAccount(userId: user.id, password: 'old-password');

      expect(await db.getUserById(user.id), isNull);
      expect(backend.values['recovery_code_hash:alice'], isNull);
      expect(backend.deletedKeys, ['recovery_code_hash:alice']);
      expect(prefs.getString('secure_recovery_code_hash:alice'), isNull);
      expect(backend.values['recovery_code_hash:bob'], bobHash);
      expect(prefs.getString('secure_recovery_code_hash:bob'), 'legacy-bob');
      expect(backend.values['pairing_keys'], 'historical-escrow');
    },
  );

  test(
    'secure-storage deletion failure propagates and leaves account intact',
    () async {
      final user = await auth.register(
        username: 'alice',
        email: 'alice@example.test',
        password: 'old-password',
      );
      await RecoveryCodeService.save('alice', 'ABCD-EFGH-JKLM');
      final error = StateError('Mock Keychain unavailable');
      backend.deleteError = error;
      await expectLater(
        auth.deleteAccount(userId: user.id, password: 'old-password'),
        throwsA(same(error)),
      );
      expect(await db.getUserById(user.id), isNotNull);
      expect(backend.values['recovery_code_hash:alice'], isNotNull);
    },
  );

  test('wrong deletion password does not remove recovery material', () async {
    final user = await auth.register(
      username: 'alice',
      email: 'alice@example.test',
      password: 'old-password',
    );
    await RecoveryCodeService.save('alice', 'ABCD-EFGH-JKLM');
    await expectLater(
      auth.deleteAccount(userId: user.id, password: 'wrong-password'),
      throwsA(isA<Exception>()),
    );
    expect(backend.deletedKeys, isEmpty);
    expect(backend.values['recovery_code_hash:alice'], isNotNull);
  });

  test(
    'reset validates this account code and accepts normalized correct code',
    () async {
      final user = await auth.register(
        username: 'alice',
        email: 'alice@example.test',
        password: 'old-password',
      );
      await RecoveryCodeService.save('alice', 'ABCD-EFGH-JKLM');
      await RecoveryCodeService.save('bob', 'WXYZ-2345-6789');
      for (final code in ['', 'wrong-code', 'WXYZ-2345-6789']) {
        await expectLater(
          auth.resetPassword(
            username: ' alice ',
            email: 'ALICE@EXAMPLE.TEST',
            newPassword: 'new-password',
            recoveryCode: code,
          ),
          throwsA(isA<Exception>()),
        );
        expect(
          (await db.getUserById(user.id))!.passwordHash,
          user.passwordHash,
        );
      }
      await auth.resetPassword(
        username: ' alice ',
        email: 'ALICE@EXAMPLE.TEST',
        newPassword: 'new-password',
        recoveryCode: ' abcd-efgh-jklm ',
      );
      expect(
        auth.verifyPassword(
          'new-password',
          (await db.getUserById(user.id))!.passwordHash,
        ),
        isTrue,
      );
      expect(await RecoveryCodeService.hasCode('alice'), isTrue);
    },
  );

  test('storage read failure never falls back to legacy recovery', () async {
    final user = await auth.register(
      username: 'alice',
      email: 'alice@example.test',
      password: 'old-password',
    );
    final error = StateError('Mock Keychain unavailable');
    backend.readError = error;
    await expectLater(
      auth.resetPassword(
        username: user.username,
        email: user.email,
        newPassword: 'new-password',
      ),
      throwsA(same(error)),
    );
    expect((await db.getUserById(user.id))!.passwordHash, user.passwordHash);
  });

  test(
    'legacy account without recovery hash retains explicit local-only policy',
    () async {
      final user = await auth.register(
        username: 'legacy',
        email: 'legacy@example.test',
        password: 'old-password',
      );
      await auth.resetPassword(
        username: user.username,
        email: user.email,
        newPassword: 'new-password',
      );
      expect(
        auth.verifyPassword(
          'new-password',
          (await db.getUserById(user.id))!.passwordHash,
        ),
        isTrue,
      );
    },
  );

  test(
    'service refuses reset without the configured account recovery code',
    () async {
      final user = await auth.register(
        username: 'alice',
        email: 'alice@example.test',
        password: 'old-password',
      );
      await RecoveryCodeService.save(user.username, 'ABCD-EFGH-JKLM');
      await expectLater(
        auth.resetPassword(
          username: user.username,
          email: user.email,
          newPassword: 'new-password',
        ),
        throwsA(isA<Exception>()),
      );
      final stored = (await db.getUserById(user.id))!;
      expect(auth.verifyPassword('old-password', stored.passwordHash), isTrue);
    },
  );
}
