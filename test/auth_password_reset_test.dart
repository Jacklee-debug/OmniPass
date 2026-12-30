import 'package:drift/native.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/auth_secure_storage_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late AuthService authService;
  late MockSecureStorageBackend backend;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(backend);
    db = AppDatabase.test(NativeDatabase.memory());
    authService = AuthService(db);
  });

  tearDown(() async {
    SecureStorageService.resetBackendForTesting();
    await db.close();
  });

  for (final state in ['no-hash', 'hash', 'read-error']) {
    test('pending reset fails closed: $state', () async {
      final user = await authService.registerPending(
        username: 'pending',
        email: 'pending@example.test',
        password: 'original123',
      );
      if (state == 'hash') {
        await RecoveryCodeService.save(user.username, 'ABCD-EFGH-JKLM');
      }
      if (state == 'read-error') {
        backend.readErrors['registration_pending:${user.id}'] = StateError(
          'marker unavailable',
        );
      }
      await expectLater(
        authService.resetPassword(
          username: user.username,
          email: user.email,
          newPassword: 'attacker123',
        ),
        throwsA(anything),
      );
      expect((await db.getUserById(user.id))!.passwordHash, user.passwordHash);
      if (state == 'hash') {
        await authService.resetPassword(
          username: user.username,
          email: user.email,
          newPassword: 'recovered123',
          recoveryCode: 'ABCD-EFGH-JKLM',
        );
        expect(
          authService.verifyPassword(
            'recovered123',
            (await db.getUserById(user.id))!.passwordHash,
          ),
          isTrue,
        );
      }
    });
  }

  test('password reset verifies the registered username and email', () async {
    final suffix = DateTime.now().microsecondsSinceEpoch.toString();
    final oldPassword = 'old-$suffix';
    final newPassword = 'new-$suffix';
    final user = await authService.register(
      username: 'recover_$suffix',
      email: 'recover_$suffix@example.test',
      password: oldPassword,
    );

    await authService.resetPassword(
      username: user.username,
      email: user.email,
      newPassword: newPassword,
    );

    final updatedUser = await db.getUserById(user.id);
    expect(updatedUser, isNotNull);
    expect(
      authService.verifyPassword(newPassword, updatedUser!.passwordHash),
      isTrue,
    );
    expect(
      authService.verifyPassword(oldPassword, updatedUser.passwordHash),
      isFalse,
    );
  });

  test(
    'updating a display name without an email keeps the stored email',
    () async {
      final suffix = DateTime.now().microsecondsSinceEpoch.toString();
      final email = 'profile_$suffix@example.test';
      final user = await authService.register(
        username: 'profile_$suffix',
        email: email,
        password: 'old-$suffix',
      );

      await authService.updateProfile(
        userId: user.id,
        displayName: 'Updated profile',
        email: null,
      );

      final updatedUser = await db.getUserById(user.id);
      expect(updatedUser?.displayName, 'Updated profile');
      expect(updatedUser?.email, email);
    },
  );

  test(
    'password reset rejects an email that does not match the account',
    () async {
      final suffix = DateTime.now().microsecondsSinceEpoch.toString();
      final user = await authService.register(
        username: 'recover_$suffix',
        email: 'recover_$suffix@example.test',
        password: 'old-$suffix',
      );

      await expectLater(
        authService.resetPassword(
          username: user.username,
          email: 'wrong_$suffix@example.test',
          newPassword: 'new-$suffix',
        ),
        throwsA(isA<Exception>()),
      );
    },
  );

  test(
    'persisted recovery requirement rejects a missing hash fail closed',
    () async {
      final user = await authService.register(
        username: 'protected',
        email: 'protected@example.test',
        password: 'old-password',
      );
      // Models secure-storage state left by an interrupted account deletion.
      // Even a damaged marker must not be treated as an absent requirement.
      for (final marker in ['1', '', 'invalid']) {
        backend.values['auth_recovery_required:${user.id}'] = marker;
        for (final code in [null, 'ABCD-EFGH-JKLM']) {
          await expectLater(
            AuthService(db).resetPassword(
              username: user.username,
              email: user.email,
              newPassword: 'attacker-password',
              recoveryCode: code,
            ),
            throwsA(isA<Exception>()),
          );
          expect(
            (await db.getUserById(user.id))!.passwordHash,
            user.passwordHash,
          );
        }
      }
    },
  );

  test('recovery marker read failure never enables legacy reset', () async {
    final user = await authService.register(
      username: 'protected',
      email: 'protected@example.test',
      password: 'old-password',
    );
    final error = StateError('Injected recovery marker read failure');
    backend.readErrors['auth_recovery_required:${user.id}'] = error;
    // The hash lookup succeeds with null; failure is specifically the marker.
    expect(await RecoveryCodeService.hasCode(user.username), isFalse);
    await expectLater(
      authService.resetPassword(
        username: user.username,
        email: user.email,
        newPassword: 'attacker-password',
      ),
      throwsA(same(error)),
    );
    expect((await db.getUserById(user.id))!.passwordHash, user.passwordHash);
  });

  test(
    'recovery requirement remains scoped to the original account ID',
    () async {
      final user = await authService.register(
        username: 'legacy',
        email: 'legacy@example.test',
        password: 'old-password',
      );
      backend.values['auth_recovery_required:other-account-id'] = '1';
      await authService.resetPassword(
        username: user.username,
        email: user.email,
        newPassword: 'legacy-reset-password',
      );
      expect(
        authService.verifyPassword(
          'legacy-reset-password',
          (await db.getUserById(user.id))!.passwordHash,
        ),
        isTrue,
      );
    },
  );

  test(
    'persisted requirement still accepts a valid reissued recovery code',
    () async {
      final user = await authService.register(
        username: 'protected',
        email: 'protected@example.test',
        password: 'old-password',
      );
      backend.values['auth_recovery_required:${user.id}'] = '1';
      await RecoveryCodeService.save(user.username, 'WXYZ-2345-6789');
      await authService.resetPassword(
        username: user.username,
        email: user.email,
        newPassword: 'valid-reset-password',
        recoveryCode: ' wxyz-2345-6789 ',
      );
      expect(
        authService.verifyPassword(
          'valid-reset-password',
          (await db.getUserById(user.id))!.passwordHash,
        ),
        isTrue,
      );
      expect(backend.values['auth_recovery_required:${user.id}'], '1');
    },
  );
}
