// 账号密码加密：默认设备钥匙自动解锁，可选「每次查看都要密码」。
//
// 覆盖：设备钥匙启用、锁定后自动解锁、开启密码门后设备钥匙失效、
//      给老库补密码钥匙不重新生成 DEK、v1 老库升级、改密后旧密文仍可解。
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/security/vault_service.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MockSecureStorageBackend storage;
  late VaultService vault;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    storage = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(storage);
    vault = VaultService(context: DatabaseContext(DatabaseSpaceId.legacy));
  });

  tearDown(() => SecureStorageService.resetBackendForTesting());

  test('默认启用：不设密码也能加密，锁上后自动解锁', () async {
    expect(await vault.isConfigured(), isFalse);
    await vault.setupWithDeviceKey();

    final cipher = await vault.encryptSecret('p@ssw0rd');
    expect(VaultService.looksEncrypted(cipher), isTrue);

    vault.lock();
    expect(vault.isUnlocked, isFalse);
    expect(await vault.unlockWithDevice(), isTrue);
    expect(await vault.decryptSecret(cipher), 'p@ssw0rd');
  });

  test('开启「每次查看都要密码」后设备钥匙失效，密码可用', () async {
    await vault.setupWithDeviceKey();
    final cipher = await vault.encryptSecret('secret');

    await vault.setPasswordForExisting('my-pass-123');
    await vault.setRequirePassword(true);

    vault.lock();
    expect(await vault.unlockWithDevice(), isFalse, reason: '开关打开后不该自动解锁');
    expect(await vault.unlock('my-pass-123'), isTrue);
    expect(await vault.decryptSecret(cipher), 'secret', reason: '补密码钥匙不能换 DEK');

    // 关掉开关时若处于锁定状态，设备钥匙要等下次用密码解锁时才补回
    vault.lock();
    await vault.setRequirePassword(false);
    expect(await vault.unlock('my-pass-123'), isTrue);
    vault.lock();
    expect(await vault.unlockWithDevice(), isTrue);
  });

  test('改密保持设备钥匙和原密文', () async {
    await vault.setupWithDeviceKey();
    final cipher = await vault.encryptSecret('before-rotate');

    final deviceKey = storage.values['vault_dek'];
    final rotation = await vault.prepareRotation('new-pass-456');
    await vault.commitRotation(rotation);

    vault.lock();
    expect(await vault.unlock('new-pass-456'), isTrue);
    expect(await vault.decryptSecret(cipher), 'before-rotate');
    expect(await vault.unlock('my-old-pass'), isFalse);

    vault.lock();
    expect(await vault.unlockWithDevice(), isTrue);
    expect(await vault.decryptSecret(cipher), 'before-rotate');
    expect(storage.values['vault_dek'], deviceKey);
  });

  test('v1 老库：密码解锁后升级，密文不动', () async {
    // 按 v1 的方式造状态：只有盐/校验器，密文直接由密码派生密钥加密
    final legacyTool = VaultService(
      context: DatabaseContext(DatabaseSpaceId.legacy),
    );
    final derived = await legacyTool.deriveLegacyForTest('legacy-pass');
    final cipher = await legacyTool.encryptWith(
      derived.key,
      'old-secret',
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('vault_salt', derived.salt);
    await prefs.setString('vault_verifier', derived.verifier);
    await prefs.setInt('vault_iterations', 120000);

    final reopened = VaultService(
      context: DatabaseContext(DatabaseSpaceId.legacy),
    );
    expect(await reopened.unlock('legacy-pass'), isTrue);
    expect(await reopened.decryptSecret(cipher), 'old-secret');

    // 升级后设备钥匙可用，密文依旧
    reopened.lock();
    expect(await reopened.unlockWithDevice(), isTrue);
    expect(await reopened.decryptSecret(cipher), 'old-secret');
  });
}
