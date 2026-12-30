/// 权益凭据：账号 / 邮箱 / 网址 / 主机 / 端口 / API Key / 密码。
///
/// 密码类条目写入前必须由 [VaultService] 加密；未解锁时写入直接拒绝
/// （不允许出现"有密码但没锁"的库）。读取时密文原样返回，展示前再解密。
library;

import 'package:drift/drift.dart';

import '../core/security/vault_service.dart';
import '../database/app_database.dart';
import 'session_notification_action.dart';

/// 允许的凭据类型（锁死清单，避免用户造词）。
const List<String> credentialKinds = [
  'account',
  'email',
  'phone',
  'password',
  'url',
  'host',
  'port',
  'apiKey',
  'note',
];

/// These credential types always require the vault.
bool credentialKindRequiresVault(String kind) =>
    kind == 'password' || kind == 'apiKey';

/// 类型显示名。
const Map<String, String> credentialKindLabels = {
  'account': '登录账号',
  'email': '登录邮箱',
  'phone': '登录手机',
  'password': '密码',
  'url': '网址 / 控制台',
  'host': 'IP / 主机',
  'port': '端口',
  'apiKey': 'API Key',
  'note': '备注',
};

class AssetCredentialService {
  AssetCredentialService(
    this._db, {
    VaultService? vault,
    required Future<String> Function() currentUserId,
  }) : _vault = vault ?? VaultService(),
       _currentUserId = currentUserId;

  final AppDatabase _db;
  final VaultService _vault;
  final Future<String> Function() _currentUserId;

  CommitAdmissionGuard _guard(CommitAdmissionLease? lease) =>
      CommitAdmissionGuard(
        leases: [lease ?? SessionNotificationAction.captureBusinessLease()],
        ranges: const [],
        invalidLease: const ExpiredBusinessIntent(),
        invalidTime: const ExpiredBusinessIntent(),
      );

  Future<T> _withOwner<T>(
    Future<T> Function(String owner, CommitAdmissionGuard guard) action, {
    CommitAdmissionLease? sessionLease,
  }) async {
    final guard = _guard(sessionLease);
    final owner = await _currentUserId();
    guard.check();
    if (owner.isEmpty) throw const ExpiredBusinessIntent();
    final result = await action(owner, guard);
    await _checkOwner(owner, guard);
    return result;
  }

  Future<void> _checkOwner(String owner, CommitAdmissionGuard guard) async {
    if (await _currentUserId() != owner) throw const ExpiredBusinessIntent();
    guard.check();
  }

  Future<T> _mutate<T>(
    Future<T> Function(String owner) action, {
    CommitAdmissionLease? sessionLease,
  }) => _withOwner(
    (owner, guard) => _db.transaction(() async {
      await _db.requireCommitAdmission(guard);
      await _checkOwner(owner, guard);
      final result = await action(owner);
      await _checkOwner(owner, guard);
      return result;
    }),
    sessionLease: sessionLease,
  );

  Future<List<AssetCredentialData>> listFor(int assetId) => _withOwner((
    owner,
    _,
  ) async {
    if (!await _ownsAsset(owner, assetId)) return [];
    final rows =
        await (_db.select(_db.assetCredential)
              ..where((c) => c.assetId.equals(assetId) & c.userId.equals(owner))
              ..orderBy([(c) => OrderingTerm.asc(c.id)]))
            .get();
    return [
      for (final row in rows)
        if (_isLegacySecret(row) ||
            (row.isSecret && !VaultService.looksEncrypted(row.value)))
          row.copyWith(value: '')
        else
          row,
    ];
  });

  /// 新增一条凭据。密码类必须已解锁主密码。
  Future<int> add({
    required int assetId,
    required String kind,
    String? label,
    required String value,
    bool isSecret = false,
    CommitAdmissionLease? sessionLease,
  }) {
    final generation = _vault.lockGeneration;
    return _mutate((owner) async {
      _validate(kind: kind, value: value);
      if (!await _ownsAsset(owner, assetId)) {
        throw StateError('权益不存在或不属于当前账户');
      }
      final secret = isSecret || credentialKindRequiresVault(kind);
      final stored = await _encode(value, secret, generation);
      return _db
          .into(_db.assetCredential)
          .insert(
            AssetCredentialCompanion.insert(
              userId: owner,
              assetId: assetId,
              kind: kind,
              label: Value(label?.trim()),
              value: stored,
              isSecret: Value(secret),
            ),
          );
    }, sessionLease: sessionLease);
  }

  Future<void> updateValue(
    int id, {
    required String value,
    String? label,
    bool? isSecret,
    CommitAdmissionLease? sessionLease,
  }) {
    final generation = _vault.lockGeneration;
    return _mutate((owner) async {
      final row = await _row(id, owner);
      final secret = isSecret == true || isProtected(row);
      _validate(kind: row.kind, value: value);
      final stored = await _encode(value, secret, generation);
      await (_db.update(
        _db.assetCredential,
      )..where((c) => c.id.equals(id) & c.userId.equals(owner))).write(
        AssetCredentialCompanion(
          value: Value(stored),
          label: Value(label?.trim() ?? row.label),
          isSecret: Value(secret),
          updatedAt: Value(DateTime.now()),
        ),
      );
    }, sessionLease: sessionLease);
  }

  /// 密码轮换只替换数据密钥的包裹，不改变账户凭据或历史备份密文。
  Future<bool> rotateMasterPassword(
    String oldPassword,
    String newPassword, {
    CommitAdmissionLease? sessionLease,
  }) => _withOwner((owner, guard) async {
    final rotation = await _vault.preparePasswordChange(
      oldPassword,
      newPassword,
      sessionGuard: guard,
    );
    if (rotation == null) return false;
    await _checkOwner(owner, guard);
    await _vault.commitRotation(rotation);
    return true;
  }, sessionLease: sessionLease);

  Future<void> updateLabel(
    int id,
    String? label, {
    CommitAdmissionLease? sessionLease,
  }) => _mutate((owner) async {
    await _row(id, owner);
    await (_db.update(
      _db.assetCredential,
    )..where((c) => c.id.equals(id) & c.userId.equals(owner))).write(
      AssetCredentialCompanion(
        label: Value(label?.trim()),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }, sessionLease: sessionLease);

  Future<void> delete(int id, {CommitAdmissionLease? sessionLease}) =>
      _mutate((owner) async {
        await (_db.delete(
          _db.assetCredential,
        )..where((c) => c.id.equals(id) & c.userId.equals(owner))).go();
      }, sessionLease: sessionLease);

  /// 重新读取当前账户的凭据，旧行对象本身不能授权读取明文。
  Future<String> reveal(
    AssetCredentialData row, {
    CommitAdmissionLease? sessionLease,
  }) async {
    final generation = _vault.lockGeneration;
    final ownsTransaction = !_db.isInScopedConnection;
    CommitAdmissionGuard? vaultGuard;
    final value = await _mutate((owner) async {
      if (row.userId != owner) throw const ExpiredBusinessIntent();
      final current = await _row(row.id, owner);
      if (current.assetId != row.assetId) throw const ExpiredBusinessIntent();
      if (!isProtected(current)) return current.value;
      final guard = _vault.unlockedGuard(generation);
      vaultGuard = guard;
      await _db.requireCommitAdmission(guard);
      if (_isLegacySecret(current)) {
        if (!ownsTransaction) {
          throw StateError('迁移历史凭据需要独立提交');
        }
        // Migrate only after a successful unlock. Re-read and encrypt inside the
        // guarded transaction so a failed write cannot reveal or lose the value.
        final encrypted = await _vault.encryptSecret(current.value);
        guard.check();
        await (_db.update(_db.assetCredential)
              ..where((c) => c.id.equals(current.id) & c.userId.equals(owner)))
            .write(
              AssetCredentialCompanion(
                value: Value(encrypted),
                isSecret: const Value(true),
                updatedAt: Value(DateTime.now()),
              ),
            );
        return current.value;
      }
      if (!VaultService.looksEncrypted(current.value)) {
        throw const FormatException('凭据密文已损坏');
      }
      final value = await _vault.decryptSecret(current.value);
      guard.check();
      return value;
    }, sessionLease: sessionLease);
    vaultGuard?.check();
    return value;
  }

  bool isProtected(AssetCredentialData row) =>
      credentialKindRequiresVault(row.kind) ||
      row.isSecret ||
      VaultService.looksEncrypted(row.value);

  static bool _isLegacySecret(AssetCredentialData row) =>
      credentialKindRequiresVault(row.kind) && !row.isSecret;

  Future<bool> _ownsAsset(String owner, int id) async {
    return (await (_db.select(_db.assetBase)
              ..where((a) => a.id.equals(id) & a.userId.equals(owner)))
            .getSingleOrNull()) !=
        null;
  }

  Future<AssetCredentialData> _row(int id, String owner) async {
    final row =
        await (_db.select(_db.assetCredential)
              ..where((c) => c.id.equals(id) & c.userId.equals(owner)))
            .getSingleOrNull();
    if (row == null || !await _ownsAsset(owner, row.assetId)) {
      throw StateError('凭据不存在或不属于当前账户');
    }
    return row;
  }

  Future<String> _encode(String value, bool secret, int generation) async {
    if (!secret) return value;
    if (!await _vault.isConfigured()) {
      throw StateError('未设置主密码：请先在设置里设置主密码再保存密码');
    }
    final guard = _vault.unlockedGuard(generation);
    await _db.requireCommitAdmission(guard);
    guard.check();
    return _vault.encryptSecret(value);
  }

  void _validate({required String kind, required String value}) {
    if (!credentialKinds.contains(kind)) {
      throw ArgumentError('不支持的凭据类型：$kind');
    }
    if (value.trim().isEmpty) {
      throw ArgumentError('凭据内容不能为空');
    }
    if (value.length > 500) {
      throw ArgumentError('凭据内容过长（上限 500 字）');
    }
  }
}
