import 'dart:math';

import 'package:bcrypt/bcrypt.dart';

import 'secure_storage_service.dart';

/// 账户恢复码：忘记密码时的第二验证因素。
///
/// 恢复码仅在生成时明文展示一次，落盘只存 bcrypt 哈希（key 按用户名隔离）。
/// 老账户未生成过恢复码时（`hasCode` 为 false），忘记密码仍走旧流程。
class RecoveryCodeService {
  RecoveryCodeService._();

  /// 无歧义字符集（去掉 0/O/1/I）。
  static const String _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  static const int _groupSize = 4;
  static const int _groups = 3;

  static String _keyFor(String username) => 'recovery_code_hash:$username';

  /// 生成形如 `ABCD-EFGH-JKLM` 的恢复码。
  static String generate({Random? random}) {
    final rng = random ?? Random.secure();
    final groups = List.generate(_groups, (_) {
      return List.generate(
        _groupSize,
        (_) => _alphabet[rng.nextInt(_alphabet.length)],
      ).join();
    });
    return groups.join('-');
  }

  /// 保存恢复码（只存哈希）。
  static Future<void> save(String username, String code) async {
    final normalized = code.trim().toUpperCase();
    await SecureStorageService.write(
      _keyFor(username),
      BCrypt.hashpw(normalized, BCrypt.gensalt()),
    );
  }

  /// Delete only this account's hash; storage failures propagate to the caller.
  static Future<void> delete(String username) =>
      SecureStorageService.delete(_keyFor(username));

  /// 该账户是否已设置恢复码。
  static Future<bool> hasCode(String username) async =>
      await SecureStorageService.read(_keyFor(username)) != null;

  /// 校验恢复码；未设置或不匹配均返回 false。
  static Future<bool> verify(String username, String code) async {
    final stored = await SecureStorageService.read(_keyFor(username));
    if (stored == null) return false;
    try {
      return BCrypt.checkpw(code.trim().toUpperCase(), stored);
    } on FormatException {
      return false;
    }
  }
}
