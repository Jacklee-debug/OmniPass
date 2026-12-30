// 凭据与主密码：只存本机、密码必须加密、未解锁不得读写密码。
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/vault_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:omnipass/services/asset_credential_service.dart';
import 'package:omnipass/services/database_context.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omnipass/core/security/secure_storage_service.dart';

import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late VaultService vault;
  late AssetCredentialService service;
  late int assetId;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    db = AppDatabase.test(NativeDatabase.memory());
    vault = VaultService(context: DatabaseContext(DatabaseSpaceId.legacy));
    service = AssetCredentialService(
      db,
      vault: vault,
      currentUserId: () async => 'A',
    );
    final merchantId =
        (await db.select(db.merchants).get()).first.id;
    assetId = await db.into(db.assetBase).insert(
      AssetBaseCompanion.insert(
        userId: 'A',
        platformId: merchantId,
        assetType: 'subscription',
        name: const Value('测试订阅'),
      ),
    );
  });
  tearDown(() {
    SecureStorageService.resetBackendForTesting();
    db.close();
  });

  test('未设置主密码时：密码类写入被拒，普通账号可以写', () async {
    await expectLater(
      service.add(assetId: assetId, kind: 'password', value: 'p@ss', isSecret: true),
      throwsStateError,
    );
    final id = await service.add(
      assetId: assetId,
      kind: 'account',
      value: 'user@example.com',
    );
    expect(id, greaterThan(0));
  });

  test('设置主密码后可写密码，库里只有密文，reveal 还原明文', () async {
    await vault.setup('master-123');
    await service.add(
      assetId: assetId,
      kind: 'password',
      value: 'S3cret!',
      isSecret: true,
    );
    final row = (await service.listFor(assetId)).single;
    expect(row.value, startsWith('enc:v1:'));
    expect(row.value.contains('S3cret!'), isFalse, reason: '不得明文入库');
    expect(await service.reveal(row), 'S3cret!');
  });

  test('锁定后 reveal 抛 VaultLockedException，解锁后恢复', () async {
    await vault.setup('master-123');
    await service.add(
      assetId: assetId,
      kind: 'password',
      value: 'abc123',
      isSecret: true,
    );
    final row = (await service.listFor(assetId)).single;
    vault.lock();
    await expectLater(service.reveal(row), throwsA(isA<VaultLockedException>()));
    expect(await vault.unlock('wrong'), isFalse);
    expect(await vault.unlock('master-123'), isTrue);
    expect(await service.reveal(row), 'abc123');
  });

  test('改主密码后新密码解锁原密文', () async {
    await vault.setup('old-pass');
    final before = await vault.encryptSecret('unchanged');
    expect(await vault.changePassword('old-pass', 'new-pass'), isTrue);
    vault.lock();
    expect(await vault.unlock('old-pass'), isFalse);
    expect(await vault.unlock('new-pass'), isTrue);
    expect(await vault.decryptSecret(before), 'unchanged');
  });

  test('改主密码：原密文保持可读，旧密码失效', () async {
    await vault.setup('old-pass');
    await service.add(
      assetId: assetId,
      kind: 'password',
      value: 'first-secret',
      isSecret: true,
    );
    await service.add(
      assetId: assetId,
      kind: 'apiKey',
      value: 'second-secret',
      isSecret: true,
    );
    final before = (await service.listFor(assetId))
        .map((r) => r.value)
        .toList(growable: false);

    expect(await service.rotateMasterPassword('wrong', 'new-pass'), isFalse);
    expect(
      (await service.listFor(assetId)).map((r) => r.value).toList(),
      before,
      reason: '旧密码错误时不得改动任何密文',
    );

    expect(await service.rotateMasterPassword('old-pass', 'new-pass'), isTrue);
    final after = (await service.listFor(assetId)).map((r) => r.value).toList();
    expect(after, before, reason: '更改密码只重包裹数据密钥');

    vault.lock();
    expect(await vault.unlock('old-pass'), isFalse);
    expect(await vault.unlock('new-pass'), isTrue);
    final rows = await service.listFor(assetId);
    expect(await service.reveal(rows[0]), 'first-secret');
    expect(await service.reveal(rows[1]), 'second-secret');
  });

  test('API keys require the vault even when a caller requests plain storage', () async {
    await expectLater(
      service.add(assetId: assetId, kind: 'apiKey', value: 'fixture-key'),
      throwsStateError,
    );
    expect(await service.listFor(assetId), isEmpty);
    await vault.setup('master-123');
    final id = await service.add(
      assetId: assetId, kind: 'apiKey', value: 'fixture-key', isSecret: false,
    );
    await service.updateValue(id, value: 'replacement-key', isSecret: false);
    final stored = (await service.listFor(assetId)).single;
    expect(stored.isSecret, isTrue);
    expect(stored.value, startsWith('enc:v1:'));
    expect(await service.reveal(stored), 'replacement-key');
  });

  test('legacy API key is masked and only revealed after successful encryption', () async {
    const original = 'enc:v1:literal-token-from-legacy';
    final id = await db.into(db.assetCredential).insert(
      AssetCredentialCompanion.insert(
        assetId: assetId, userId: 'A', kind: 'apiKey', value: original,
      ),
    );
    final visible = (await service.listFor(assetId)).single;
    expect(service.isProtected(visible), isTrue);
    expect(visible.value, isEmpty);
    await expectLater(service.reveal(visible), throwsA(isA<VaultLockedException>()));
    expect((await db.select(db.assetCredential).getSingle()).value, original);

    await vault.setup('master-123');
    await db.customStatement("""
      CREATE TRIGGER block_migration BEFORE UPDATE OF value ON asset_credential
      BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END
    """);
    await expectLater(service.reveal(visible), throwsA(anything));
    expect((await db.select(db.assetCredential).getSingle()).value, original);
    await db.customStatement('DROP TRIGGER block_migration');

    final lease = SessionNotificationAction.captureBusinessLease();
    SessionNotificationAction.invalidate();
    await expectLater(
      service.updateValue(id, value: 'stale', sessionLease: lease),
      throwsA(isA<ExpiredBusinessIntent>()),
    );
    expect((await db.select(db.assetCredential).getSingle()).value, original);
    expect(await service.reveal(visible), original);
    final stored = await db.select(db.assetCredential).getSingle();
    expect(stored.isSecret, isTrue);
    expect(stored.value, startsWith('enc:v1:'));
    expect(stored.value, isNot(original));
    vault.lock();
    await expectLater(service.reveal(stored), throwsA(isA<VaultLockedException>()));
  });

  test('普通条目明文存储，reveal 原样返回', () async {
    await service.add(assetId: assetId, kind: 'url', value: 'https://example.com');
    final row = (await service.listFor(assetId)).single;
    expect(row.isSecret, isFalse);
    expect(row.value, 'https://example.com');
    expect(await service.reveal(row), 'https://example.com');
  });

  test('非法类型与空内容被拒', () async {
    await expectLater(
      service.add(assetId: assetId, kind: 'weird', value: 'x'),
      throwsArgumentError,
    );
    await expectLater(
      service.add(assetId: assetId, kind: 'account', value: '   '),
      throwsArgumentError,
    );
  });

  test('凭据不进 JSON 导出（密码与网址都不出现）', () async {
    await vault.setup('master-123');
    await service.add(
      assetId: assetId,
      kind: 'password',
      value: 'TOPSECRET-VALUE',
      isSecret: true,
    );
    await service.add(assetId: assetId, kind: 'url', value: 'https://secret.example');
    final assetService = AssetService(db, currentUserId: () async => 'A');
    final json = await assetService.exportToJson();
    expect(json.contains('asset_credential'), isFalse);
    expect(json.contains('TOPSECRET-VALUE'), isFalse);
    expect(json.contains('secret.example'), isFalse);
    expect(json.contains('enc:v1:'), isFalse);
  });

  test('删除受 owner 限制：他人不能删', () async {
    final id = await service.add(assetId: assetId, kind: 'account', value: 'u1');
    final other = AssetCredentialService(
      db,
      vault: vault,
      currentUserId: () async => 'B',
    );
    await other.delete(id);
    expect(await service.listFor(assetId), hasLength(1), reason: 'B 删不掉 A 的条目');
  });
}
