import 'dart:convert';

import 'package:bcrypt/bcrypt.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';
import '../database/app_database.dart';
import '../core/security/recovery_code_service.dart';
import '../core/security/secure_storage_service.dart';
import 'trust_lifecycle.dart';
import 'session_notification_action.dart';

export 'account_identity.dart';

class AuthService {
  final AppDatabase _db;

  final Future<bool> Function(String userId)? _syncAfterClear;
  AuthService(this._db, {Future<bool> Function(String userId)? syncAfterClear})
    : _syncAfterClear = syncAfterClear;

  static final _passwordUpdates = <String, int>{};

  static bool passwordUpdateInProgress(String userId) =>
      _passwordUpdates.containsKey(userId);

  static String rememberedCredentialFingerprint(String passwordHash) =>
      sha256.convert(utf8.encode(passwordHash)).toString();

  // Account identity, not username: a newly registered namesake is not locked
  // by a deleted account's recovery requirement.
  static String _recoveryRequiredKey(String userId) =>
      'auth_recovery_required:$userId';

  String hashPassword(String password) {
    return BCrypt.hashpw(password, BCrypt.gensalt());
  }

  bool verifyPassword(String password, String hash) {
    return BCrypt.checkpw(password, hash);
  }

  /// Legacy direct account creation remains code-free; production registration
  /// uses registerPending so an interruption cannot masquerade as legacy.
  Future<User> registerPending({
    required String username,
    required String email,
    required String password,
    String? displayName,
  }) => _register(
    username: username,
    email: email,
    password: password,
    displayName: displayName,
    pending: true,
  );

  Future<User> register({
    required String username,
    required String email,
    required String password,
    String? displayName,
  }) => _register(
    username: username,
    email: email,
    password: password,
    displayName: displayName,
    pending: false,
  );

  Future<User> _register({
    required String username,
    required String email,
    required String password,
    String? displayName,
    required bool pending,
  }) async {
    // 检查用户名是否存在
    final existingUser = await _db.getUserByUsername(username);
    if (existingUser != null) throw Exception('用户名已存在');

    // 检查邮箱是否存在
    final existingEmail = await _db.getUserByEmail(email);
    if (existingEmail != null) throw Exception('邮箱已被注册');

    // 验证输入
    if (username.length < 3 || username.length > 30) {
      throw Exception('用户名长度必须在3-30个字符之间');
    }
    if (!email.contains('@')) throw Exception('请输入有效的邮箱地址');
    if (password.length < 6) throw Exception('密码长度至少为6个字符');

    // 创建用户
    final userId = const Uuid().v4();
    final passwordHash = hashPassword(password);
    // Marker first: failure cannot create an unmarked account. An orphan marker
    // after SQLite failure is harmless because immutable IDs are never reused.
    if (pending) {
      await SecureStorageService.write('registration_pending:$userId', '1');
      if (await SecureStorageService.read('registration_pending:$userId') !=
          '1') {
        throw StateError('注册状态保存失败，请重试');
      }
    }

    await _db.insertUser(
      UsersCompanion(
        id: Value(userId),
        username: Value(username),
        email: Value(email),
        passwordHash: Value(passwordHash),
        displayName: Value(displayName ?? username),
      ),
    );

    return User(
      id: userId,
      username: username,
      email: email,
      passwordHash: passwordHash,
      displayName: displayName ?? username,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  }

  Future<User> login({
    required String username,
    required String password,
  }) async {
    final user = await _db.getUserByUsername(username);
    if (user == null) throw Exception('用户名或密码错误');

    if (!verifyPassword(password, user.passwordHash)) {
      throw Exception('用户名或密码错误');
    }

    return user;
  }

  /// 清空指定用户的全部数据（设置页「清空数据」入口）。
  Future<void> clearUserData(String userId) => _db.clearUserData(userId);

  /// 带会话租约的清空。
  ///
  /// P1（2026-10-28 验收 F1）：账户信任代次只覆盖挂起/撤销，不覆盖普通登录、
  /// 同账户重登录、退出。这里改用**会话**代次租约，并把它交给数据库的最终
  /// COMMIT 准入——会话在 COMMIT 前变化时整个事务回滚。
  Future<bool> clearUserDataIfCurrent({
    required String userId,
    required CommitAdmissionLease sessionLease,
  }) async {
    final guard = CommitAdmissionGuard(
      leases: [sessionLease],
      ranges: const [],
      invalidLease: const ExpiredBusinessIntent(),
      invalidTime: const ExpiredBusinessIntent(),
    );
    guard.check();
    await _db.clearUserDataGuarded(userId, guard);
    // 提交后只报告提醒状态。插件失败不能误报清空失败，重试也不得重复删除。
    try {
      guard.check();
      return await _syncAfterClear?.call(userId) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<User?> getUserById(String id) async {
    return await _db.getUserById(id);
  }

  Future<User?> getUserByUsername(String username) async {
    return await _db.getUserByUsername(username);
  }

  Future<User> updateProfile({
    required String userId,
    String? displayName,
    String? email,
  }) async {
    final user = await _db.getUserById(userId);
    if (user == null) throw Exception('用户不存在');

    if (email != null && email != user.email) {
      final existingEmail = await _db.getUserByEmail(email);
      if (existingEmail != null) throw Exception('邮箱已被注册');
    }

    await _db.updateUser(
      UsersCompanion(
        id: Value(userId),
        displayName: Value(displayName ?? user.displayName),
        email: Value(email ?? user.email),
        updatedAt: Value(DateTime.now()),
      ),
    );

    return User(
      id: userId,
      username: user.username,
      email: email ?? user.email,
      passwordHash: user.passwordHash,
      displayName: displayName ?? user.displayName,
      createdAt: user.createdAt,
      updatedAt: DateTime.now(),
    );
  }

  Future<void> changePassword({
    required String userId,
    required String currentPassword,
    required String newPassword,
  }) async {
    final user = await _db.getUserById(userId);
    if (user == null) throw Exception('用户不存在');

    if (!verifyPassword(currentPassword, user.passwordHash)) {
      throw Exception('当前密码错误');
    }

    if (newPassword.length < 6) throw Exception('新密码长度至少为6个字符');

    await _replacePassword(user, newPassword);
  }

  /// Local recovery only, not email ownership verification.
  /// Accounts with a saved recovery hash or a persisted recovery requirement
  /// must supply a valid code; only genuinely code-free legacy accounts retain
  /// username/email matching compatibility.
  Future<void> resetPassword({
    required String username,
    required String email,
    required String newPassword,
    String? recoveryCode,
  }) async {
    if (newPassword.length < 6) {
      throw Exception('新密码长度至少为6个字符');
    }

    final user = await _db.getUserByUsername(username.trim());
    if (user == null ||
        user.email.trim().toLowerCase() != email.trim().toLowerCase()) {
      throw Exception('用户名或邮箱本地信息不匹配');
    }

    // Enforce recovery at the service boundary, not just in the screen.
    // Secure-storage errors propagate; they must not downgrade to legacy mode.
    final pending =
        await SecureStorageService.read('registration_pending:${user.id}') !=
        null;
    final hasCode = await RecoveryCodeService.hasCode(user.username);
    if (pending && !hasCode) {
      throw Exception('注册尚未完成，请使用原密码登录继续注册');
    }
    if (pending ||
        hasCode ||
        await SecureStorageService.read(_recoveryRequiredKey(user.id)) !=
            null) {
      if (recoveryCode == null ||
          !await RecoveryCodeService.verify(user.username, recoveryCode)) {
        throw Exception('恢复码不正确或未提供');
      }
    }

    await _replacePassword(user, newPassword);
  }

  Future<void> _replacePassword(User user, String newPassword) async {
    final id = user.id;
    final hash = hashPassword(newPassword);
    _passwordUpdates.update(id, (count) => count + 1, ifAbsent: () => 1);
    try {
      await TrustLifecycle.suspendAccount(_db, id, reason: 'password');
      final changed =
          await (_db.update(_db.users)..where(
                (row) =>
                    row.id.equals(id) &
                    row.passwordHash.equals(user.passwordHash),
              ))
              .write(
                UsersCompanion(
                  passwordHash: Value(hash),
                  updatedAt: Value(DateTime.now()),
                ),
              );
      if (changed != 1) throw StateError('账户密码已变化，请重新验证');
    } finally {
      final remaining = _passwordUpdates[id]! - 1;
      if (remaining == 0) {
        _passwordUpdates.remove(id);
      } else {
        _passwordUpdates[id] = remaining;
      }
    }
  }

  Future<void> deleteAccount({
    required String userId,
    required String password,
    void Function()? admitDeletion,
  }) async {
    final user = await _db.getUserById(userId);
    if (user == null) throw Exception('用户不存在');

    if (!verifyPassword(password, user.passwordHash)) {
      throw Exception('密码错误');
    }

    admitDeletion?.call();
    await TrustLifecycle.suspendAccount(_db, userId, reason: 'account');
    await _db.transaction(() async {
      // Secure-storage deletion cannot roll back with SQLite. Persist the
      // requirement first, so a DB failure (or crash) cannot make this surviving
      // account look like a code-free legacy account. A failed marker write
      // aborts before deleting the hash. Keep the marker even after DB success;
      // cleanup failure must never erase the evidence needed after rollback.
      if (await RecoveryCodeService.hasCode(user.username)) {
        await SecureStorageService.write(_recoveryRequiredKey(user.id), '1');
      }
      // Delete the canonical account's recovery hash before removing DB rows.
      // A secure-storage failure must abort deletion, not silently succeed.
      await RecoveryCodeService.delete(user.username);
      await _db.clearUserData(userId);
      await _db.deleteUser(userId);
    });
    await TrustLifecycle.finishAccountDeletion(_db, userId);
  }
}
