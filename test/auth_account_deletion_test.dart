import 'package:drift/native.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'support/auth_secure_storage_backend.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/auth_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _DeletionFailureDatabase db;
  late AuthService authService;
  late MockSecureStorageBackend backend;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(backend);
    db = _DeletionFailureDatabase();
    authService = AuthService(db);
  });

  tearDown(() async {
    SecureStorageService.resetBackendForTesting();
    await db.close();
  });

  test(
    'deleting an account removes its asset records and extensions',
    () async {
      final suffix = DateTime.now().microsecondsSinceEpoch.toString();
      final password = 'test-only-$suffix';
      final user = await authService.register(
        username: 'delete_$suffix',
        email: 'delete_$suffix@example.test',
        password: password,
      );
      final platformId = await db.insertMerchant(
        MerchantsCompanion.insert(
          name: 'Delete-test platform',
          category: 'test',
        ),
      );
      final assetService = AssetService(db, currentUserId: () async => user.id);
      final assetId = await assetService.createStoredValueAsset(
        platformId: platformId,
        name: 'Test asset',
        initialBalance: 50,
      );
      final tagId = await db.insertTag(
        TagCompanion.insert(userId: user.id, name: 'Test tag'),
        userId: user.id,
      );
      await db.assignTag(assetId, tagId, userId: user.id);

      await authService.deleteAccount(userId: user.id, password: password);

      expect(await db.getUserById(user.id), isNull);
      expect(await db.getAllAssets(userId: user.id), isEmpty);
      expect(
        await db.getStoredValueExtension(assetId, userId: user.id),
        isNull,
      );
      expect(await db.getAllTags(userId: user.id), isEmpty);
    },
  );

  for (final stage in [
    _DeletionFailure.clearUserData,
    _DeletionFailure.deleteUser,
  ]) {
    test(
      '$stage failure after hash deletion never enables codeless reset',
      () async {
        final user = await authService.register(
          username: 'protected',
          email: 'protected@example.test',
          password: 'old-password',
        );
        await RecoveryCodeService.save(user.username, 'ABCD-EFGH-JKLM');
        final tagId = await db.insertTag(
          TagCompanion.insert(userId: user.id, name: 'Must survive rollback'),
          userId: user.id,
        );
        db.failure = stage;

        await expectLater(
          authService.deleteAccount(userId: user.id, password: 'old-password'),
          throwsA(same(db.failureError)),
        );

        // The external hash deletion succeeded, but SQLite rolled back.
        expect(
          backend.deletedKeys,
          contains('recovery_code_hash:${user.username}'),
        );
        expect(await RecoveryCodeService.hasCode(user.username), isFalse);
        expect(
          (await db.getUserById(user.id))!.passwordHash,
          user.passwordHash,
        );
        expect((await db.getAllTags(userId: user.id)).single.id, tagId);

        // Reload only secure-storage values, not process/service/preferences state.
        final persistedValues = Map<String, String>.from(backend.values);
        backend = MockSecureStorageBackend()..values.addAll(persistedValues);
        SecureStorageService.setBackendForTesting(backend);
        SharedPreferences.setMockInitialValues({});
        final restartedAuth = AuthService(db);
        // A second failed deletion must not clear the marker when no hash remains.
        await expectLater(
          restartedAuth.deleteAccount(
            userId: user.id,
            password: 'old-password',
          ),
          throwsA(same(db.failureError)),
        );
        for (final code in [null, 'ABCD-EFGH-JKLM', 'wrong-code']) {
          await expectLater(
            restartedAuth.resetPassword(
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
      },
    );
  }

  test(
    'marker write failure aborts before deleting recovery material',
    () async {
      final user = await authService.register(
        username: 'protected',
        email: 'protected@example.test',
        password: 'old-password',
      );
      await RecoveryCodeService.save(user.username, 'ABCD-EFGH-JKLM');
      final originalHash =
          backend.values['recovery_code_hash:${user.username}'];
      final tagId = await db.insertTag(
        TagCompanion.insert(userId: user.id, name: 'Must not be cleared'),
        userId: user.id,
      );
      final error = StateError('Injected marker persistence failure');
      backend.writeError = error;

      await expectLater(
        authService.deleteAccount(userId: user.id, password: 'old-password'),
        throwsA(same(error)),
      );

      expect(backend.deletedKeys, isEmpty);
      expect(
        backend.values['recovery_code_hash:${user.username}'],
        originalHash,
      );
      expect((await db.getUserById(user.id))!.passwordHash, user.passwordHash);
      expect((await db.getAllTags(userId: user.id)).single.id, tagId);
    },
  );

  test(
    'successful deletion does not lock a new namesake legacy account',
    () async {
      final deletedUser = await authService.register(
        username: 'namesake',
        email: 'namesake@example.test',
        password: 'old-password',
      );
      await RecoveryCodeService.save(deletedUser.username, 'ABCD-EFGH-JKLM');
      await authService.deleteAccount(
        userId: deletedUser.id,
        password: 'old-password',
      );
      expect(await db.getUserById(deletedUser.id), isNull);
      expect(await RecoveryCodeService.hasCode(deletedUser.username), isFalse);

      final newUser = await authService.register(
        username: deletedUser.username,
        email: deletedUser.email,
        password: 'new-user-password',
      );
      expect(newUser.id, isNot(deletedUser.id));
      await AuthService(db).resetPassword(
        username: newUser.username,
        email: newUser.email,
        newPassword: 'legacy-reset-password',
      );
      expect(
        authService.verifyPassword(
          'legacy-reset-password',
          (await db.getUserById(newUser.id))!.passwordHash,
        ),
        isTrue,
      );
    },
  );

  for (final stage in [
    _DeletionFailure.clearUserData,
    _DeletionFailure.deleteUser,
  ]) {
    test(
      '$stage failure preserves genuine legacy recovery compatibility',
      () async {
        final user = await authService.register(
          username: 'legacy',
          email: 'legacy@example.test',
          password: 'old-password',
        );
        db.failure = stage;
        await expectLater(
          authService.deleteAccount(userId: user.id, password: 'old-password'),
          throwsA(same(db.failureError)),
        );
        expect(backend.values, isEmpty);
        await AuthService(db).resetPassword(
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
  }
}

enum _DeletionFailure { clearUserData, deleteUser }

/// Uses only memory SQLite. Fail after real writes to exercise rollback.
class _DeletionFailureDatabase extends AppDatabase {
  _DeletionFailureDatabase() : super.test(NativeDatabase.memory());

  _DeletionFailure? failure;
  final failureError = StateError('Injected database deletion failure');

  @override
  Future<void> clearUserData(String userId) async {
    await super.clearUserData(userId);
    if (failure == _DeletionFailure.clearUserData) throw failureError;
  }

  @override
  Future<int> deleteUser(String id) async {
    final result = await super.deleteUser(id);
    if (failure == _DeletionFailure.deleteUser) throw failureError;
    return result;
  }
}
