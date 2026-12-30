/// 账号密码加密（二级锁）：AES-256-GCM 数据密钥 + 两把「钥匙」。
///
/// 设计边界：
///  - 数据永远用一把随机 **数据密钥（DEK）** 加密；DEK 本身被两把钥匙分别包裹：
///    ① 设备钥匙：存在系统钥匙串 / Android Keystore，冷启动即可自动解锁（默认）；
///    ② 密码钥匙：PBKDF2-SHA256 120k 从「加密密码」派生，命中「每次查看都要密码」；
///  - 明文密码不写日志、不进 prefs、不进导出；
///  - 未配置时不允许写入 secret 条目，避免「有密码但没锁」；
///  - 老版本（v1：数据直接用密码派生密钥加密）在首次用密码解锁时平滑升级：
///    把派生密钥当作 DEK，补写设备钥匙，密文一行不动。
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, listEquals, visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../../database/app_database.dart'
    show CommitAdmissionEpoch, CommitAdmissionGuard;
import '../../services/database_context.dart';
import 'secure_storage_service.dart';

class VaultLockedException implements Exception {
  const VaultLockedException();
  @override
  String toString() => '账号密码未解锁：请先解锁再查看或修改密码';
}

typedef _PasswordEnvelope = ({
  String salt,
  String verifier,
  int iterations,
  String wrapped,
});

class VaultService {
  VaultService({DatabaseContext? context})
    : _context = context ?? DatabaseContext(DatabaseSpaceId.legacy);

  final DatabaseContext _context;

  static const _saltBase = 'vault_salt';
  static const _verifierBase = 'vault_verifier';
  static const _iterationsBase = 'vault_iterations';
  static const _wrappedBase = 'vault_dek_wrapped';
  static const _passwordEnvelopeBase = 'vault_password_envelope';
  static const _versionBase = 'vault_version';
  static const _requirePasswordBase = 'vault_require_password';
  static const _deviceKeyBase = 'vault_dek';

  static const _iterations = 120000;
  static const _prefix = 'enc:v1:';
  static const _currentVersion = 2;

  String get _saltKey => _context.prefsKey(_saltBase);
  String get _verifierKey => _context.prefsKey(_verifierBase);
  String get _iterationsKey => _context.prefsKey(_iterationsBase);
  String get _wrappedKey => _context.prefsKey(_wrappedBase);
  String get _passwordEnvelopeKey => _context.prefsKey(_passwordEnvelopeBase);
  String get _versionKey => _context.prefsKey(_versionBase);
  String get _requirePasswordKey => _context.prefsKey(_requirePasswordBase);
  String get _deviceKeyName => _context.prefsKey(_deviceKeyBase);

  SecretKey? _key;
  final _lockEpoch = CommitAdmissionEpoch();
  final _lockChanges = ValueNotifier<int>(0);
  _PasswordEnvelope? _verifiedEnvelope;
  int get lockGeneration => _lockEpoch.value;
  ValueListenable<int> get lockChanges => _lockChanges;

  CommitAdmissionGuard unlockedGuard(int generation) {
    final guard = CommitAdmissionGuard(
      leases: [_lockEpoch.capture(generation)],
      ranges: const [],
      invalidLease: const VaultLockedException(),
      invalidTime: const VaultLockedException(),
    );
    guard.check();
    if (!isUnlocked) throw const VaultLockedException();
    return guard;
  }

  bool _requirePassword = false;

  bool get isUnlocked => _key != null;

  /// 开启后自动解锁失效：查看/修改密码必须重新输入加密密码。
  bool get requirePassword => _requirePassword;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// 是否已配置（v1 只认盐 + 校验器；v2 还认设备钥匙）。
  Future<bool> isConfigured() async {
    final prefs = await _prefs;
    _requirePassword = prefs.getBool(_requirePasswordKey) ?? false;
    if (prefs.containsKey(_passwordEnvelopeKey) ||
        (prefs.getString(_wrappedKey) ?? '').isNotEmpty) {
      return true;
    }
    if ((prefs.getString(_saltKey) ?? '').isNotEmpty &&
        (prefs.getString(_verifierKey) ?? '').isNotEmpty) {
      return true;
    }
    return (await SecureStorageService.readStrict(_deviceKeyName)) != null;
  }

  static final _setupTails = <String, Future<void>>{};

  Future<void> _initialize(Future<void> Function(int epoch) initialize) async {
    final epoch = lockGeneration;
    final name = _deviceKeyName;
    final previous = _setupTails[name] ?? Future<void>.value();
    final next = previous.then((_) async {
      if (epoch != lockGeneration) throw const VaultLockedException();
      await initialize(epoch);
    });
    final tail = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _setupTails[name] = tail;
    try {
      await next;
    } finally {
      if (identical(_setupTails[name], tail)) _setupTails.remove(name);
    }
  }

  /// 默认启用。并发请求重新检查配置，复用已经发布的设备钥匙。
  Future<void> setupWithDeviceKey() => _initialize((epoch) async {
    if (await isConfigured()) {
      if (epoch != lockGeneration || !await unlockWithDevice()) {
        throw const VaultLockedException();
      }
      return;
    }
    final prefs = await _prefs;
    if (epoch != lockGeneration) throw const VaultLockedException();
    if (!await prefs.setInt(_versionKey, _currentVersion) ||
        !await prefs.setBool(_requirePasswordKey, false)) {
      throw StateError('无法保存保险箱设置');
    }
    if (epoch != lockGeneration) throw const VaultLockedException();
    final dek = SecretKey(_randomBytes(32));
    await _writeDeviceKey(dek);
    if (epoch != lockGeneration) throw const VaultLockedException();
    _requirePassword = false;
    _key = dek;
  });

  /// 首次设置密码。已有保险箱必须走解锁或改密流程。
  Future<void> setup(String password) => _initialize((epoch) async {
    if (await isConfigured()) throw StateError('保险箱已配置，请先解锁');
    final dek = SecretKey(_randomBytes(32));
    final envelope = await _preparePasswordEnvelope(
      password,
      dek,
      epoch: epoch,
      expected: null,
    );
    if (epoch != lockGeneration) throw const VaultLockedException();
    await commitRotation(envelope);
    if (epoch != lockGeneration) throw const VaultLockedException();
    await _writeSettings(() async {
      final prefs = await _prefs;
      await prefs.reload();
      if (epoch != lockGeneration ||
          _readPasswordEnvelope(prefs) != envelope._envelope) {
        throw const VaultLockedException();
      }
      _requirePassword = prefs.getBool(_requirePasswordKey) ?? false;
      if (_requirePassword) throw const VaultLockedException();
      await _writeDeviceKey(dek);
      if (epoch != lockGeneration) throw const VaultLockedException();
      _key = dek;
    });
  });

  /// 是否已有可识别的加密密码包裹（含 v1 的密码派生记录）。
  Future<bool> hasPassword() async =>
      _readPasswordEnvelope(await _prefs) != null;

  _PasswordEnvelope? _readPasswordEnvelope(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_passwordEnvelopeKey);
      final envelope = raw == null
          ? null
          : jsonDecode(raw) as Map<String, dynamic>;
      final salt = envelope == null
          ? prefs.getString(_saltKey) ?? ''
          : envelope['salt'] as String;
      final verifier = envelope == null
          ? prefs.getString(_verifierKey) ?? ''
          : envelope['verifier'] as String;
      final iterations = envelope == null
          ? prefs.getInt(_iterationsKey) ?? _iterations
          : envelope['iterations'] as int;
      final wrapped = envelope == null
          ? prefs.getString(_wrappedKey) ?? ''
          : envelope['wrapped'] as String;
      if (base64Decode(salt).length != 16 ||
          base64Decode(verifier).length != 16 ||
          iterations != _iterations ||
          (wrapped.isEmpty
              ? raw != null
              : base64Decode(wrapped).length != 72)) {
        return null;
      }
      return (
        salt: salt,
        verifier: verifier,
        iterations: iterations,
        wrapped: wrapped,
      );
    } on Object {
      return null;
    }
  }

  bool _hasPasswordRecord(SharedPreferences prefs) =>
      prefs.containsKey(_passwordEnvelopeKey) ||
      prefs.containsKey(_saltKey) ||
      prefs.containsKey(_verifierKey) ||
      prefs.containsKey(_wrappedKey);

  /// 给只有设备钥匙的库补一把密码钥匙，沿用现有的数据密钥。
  Future<void> setPasswordForExisting(
    String password, {
    CommitAdmissionGuard? sessionGuard,
  }) async {
    await commitRotation(
      await prepareRotation(password, sessionGuard: sessionGuard),
    );
  }

  /// 用密码解锁。新密码包裹单键发布，仍可读取 v1/v2 设置。
  Future<bool> unlock(
    String password, {
    CommitAdmissionGuard? sessionGuard,
  }) async =>
      await _unlockPassword(password, sessionGuard: sessionGuard) != null;

  Future<({int epoch, _PasswordEnvelope envelope})?> _unlockPassword(
    String password, {
    CommitAdmissionGuard? sessionGuard,
  }) async {
    final epoch = lockGeneration;
    final prefs = await _prefs;
    final envelope = _readPasswordEnvelope(prefs);
    if (envelope == null) return null;

    final kek = await _derive(
      password,
      base64Decode(envelope.salt),
      envelope.iterations,
    );
    if (await _verifierOf(kek) != envelope.verifier ||
        epoch != lockGeneration) {
      return null;
    }
    final dek = envelope.wrapped.isEmpty
        ? kek
        : await _unwrap(kek, envelope.wrapped);
    if (dek == null) return null;
    return _writeSettings(() async {
      await prefs.reload();
      if (epoch != lockGeneration || _readPasswordEnvelope(prefs) != envelope) {
        return null;
      }
      final requirePassword = prefs.getBool(_requirePasswordKey) ?? false;
      final bytes = await dek.extractBytes();
      final encodedKey = base64Encode(bytes);
      final unlocked = _key;
      if (unlocked != null &&
          !listEquals(await unlocked.extractBytes(), bytes)) {
        return null;
      }
      if (!requirePassword) {
        final deviceKey = await SecureStorageService.readStrict(_deviceKeyName);
        if (deviceKey != null && deviceKey != encodedKey) {
          // An unrelated envelope cannot replace the working device key.
          return null;
        }
        sessionGuard?.check();
        if (epoch != lockGeneration) return null;
        if (deviceKey == null) {
          await SecureStorageService.writeStrict(_deviceKeyName, encodedKey);
        }
      } else if (envelope.wrapped.isNotEmpty) {
        // If a previous switch was interrupted after publishing password mode,
        // retry removal only after authenticating the envelope and matching the
        // remaining device key. A storage outage can still allow password access.
        final deviceKey = await _readResidualDeviceKey();
        if (deviceKey != null) {
          if (deviceKey != encodedKey) return null;
          sessionGuard?.check();
          if (epoch != lockGeneration) return null;
          await _removeDeviceKeyIfAvailable();
        }
      }
      var verified = envelope;
      if (envelope.wrapped.isEmpty) {
        verified = await _upgradeFromLegacy(
          prefs,
          envelope,
          kek,
          epoch,
          sessionGuard,
        );
      }
      sessionGuard?.check();
      if (epoch != lockGeneration) return null;
      _requirePassword = requirePassword;
      _key = dek;
      _verifiedEnvelope = verified;
      return (epoch: epoch, envelope: verified);
    });
  }

  Future<String?> _readResidualDeviceKey() async {
    try {
      return await SecureStorageService.readStrict(_deviceKeyName);
    } on Object {
      return null;
    }
  }

  Future<void> _removeDeviceKeyIfAvailable() async {
    try {
      await SecureStorageService.deleteStrict(_deviceKeyName);
    } on Object {
      // Password mode already blocks automatic unlock. Retry on password use.
    }
  }

  /// 用设备钥匙自动解锁（默认路径，不弹密码）。
  Future<bool> unlockWithDevice() {
    final epoch = lockGeneration;
    return _writeSettings(() async {
      final prefs = await _prefs;
      _requirePassword = prefs.getBool(_requirePasswordKey) ?? false;
      if (_requirePassword) return false;
      final raw = await SecureStorageService.readStrict(_deviceKeyName);
      if (raw == null || epoch != lockGeneration) return false;
      try {
        final bytes = base64Decode(raw);
        if (bytes.length != 32) return false;
        _key = SecretKey(bytes);
        _verifiedEnvelope = null;
        return true;
      } on FormatException {
        return false;
      }
    });
  }

  static final _settingsTails = <String, Future<void>>{};

  Future<T> _writeSettings<T>(Future<T> Function() write) async {
    final name = _deviceKeyName;
    final next = (_settingsTails[name] ?? Future<void>.value()).then(
      (_) => write(),
    );
    final tail = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _settingsTails[name] = tail;
    try {
      return await next;
    } finally {
      if (identical(_settingsTails[name], tail)) _settingsTails.remove(name);
    }
  }

  /// The current DEK must have a verified password envelope before deleting
  /// the device key. A successfully published mode change finishes its cleanup.
  Future<void> setRequirePassword(
    bool value, {
    CommitAdmissionGuard? sessionGuard,
  }) {
    final epoch = lockGeneration;
    return _writeSettings(() async {
      final prefs = await _prefs;
      await prefs.reload();
      final current = prefs.getBool(_requirePasswordKey) ?? false;
      if (value && !current) {
        final key = _key;
        final envelope = _readPasswordEnvelope(prefs);
        if (envelope == null ||
            envelope.wrapped.isEmpty ||
            envelope != _verifiedEnvelope ||
            key == null) {
          throw StateError('请先验证加密密码，确保凭据仍可解锁');
        }
        final deviceKey = await SecureStorageService.readStrict(_deviceKeyName);
        if (deviceKey != null &&
            deviceKey != base64Encode(await key.extractBytes())) {
          throw StateError('加密密码与当前设备钥匙不匹配');
        }
      }
      sessionGuard?.check();
      if (epoch != lockGeneration) throw const VaultLockedException();
      _requirePassword = current;
      if (value == current) return;
      if (!await prefs.setBool(_requirePasswordKey, value)) {
        await prefs.reload();
        throw StateError('无法保存凭据密码设置');
      }
      await prefs.reload();
      if (prefs.getBool(_requirePasswordKey) != value) {
        throw StateError('无法确认保险箱模式已保存');
      }
      _requirePassword = value;
      if (value) {
        lock();
        await SecureStorageService.deleteStrict(_deviceKeyName);
        return;
      }
      final key = _key;
      if (key != null) await _writeDeviceKey(key);
    });
  }

  void lock() {
    _lockEpoch.invalidate();
    _key = null;
    _verifiedEnvelope = null;
    _lockChanges.value = lockGeneration;
  }

  Future<bool> changePassword(String oldPassword, String newPassword) async {
    final rotation = await preparePasswordChange(oldPassword, newPassword);
    if (rotation == null) return false;
    await commitRotation(rotation);
    return true;
  }

  /// 更改已有密码必须验证它，提交时仍需匹配当时验证的包裹。
  Future<VaultRotation?> preparePasswordChange(
    String oldPassword,
    String newPassword, {
    CommitAdmissionGuard? sessionGuard,
  }) async {
    final verified = await _unlockPassword(
      oldPassword,
      sessionGuard: sessionGuard,
    );
    if (verified == null) return null;
    sessionGuard?.check();
    unlockedGuard(verified.epoch);
    return _preparePasswordEnvelope(
      newPassword,
      _key!,
      epoch: verified.epoch,
      expected: verified.envelope,
      sessionGuard: sessionGuard,
    );
  }

  /// 仅为还没有密码包裹的设备钥匙设置第一把密码钥匙。
  Future<VaultRotation> prepareRotation(
    String newPassword, {
    CommitAdmissionGuard? sessionGuard,
  }) async {
    final dek = _key;
    if (dek == null) throw const VaultLockedException();
    final epoch = lockGeneration;
    final prefs = await _prefs;
    if (_hasPasswordRecord(prefs)) {
      throw StateError('加密密码已设置，请使用改密流程');
    }
    sessionGuard?.check();
    unlockedGuard(epoch);
    return _preparePasswordEnvelope(
      newPassword,
      dek,
      epoch: epoch,
      expected: null,
      sessionGuard: sessionGuard,
    );
  }

  Future<VaultRotation> _preparePasswordEnvelope(
    String password,
    SecretKey dek, {
    required int epoch,
    required _PasswordEnvelope? expected,
    CommitAdmissionGuard? sessionGuard,
  }) async {
    if (password.length < 6) {
      throw ArgumentError('加密密码至少 6 位');
    }
    final salt = _randomBytes(16);
    final kek = await _derive(password, salt, _iterations);
    return VaultRotation._(
      vault: this,
      epoch: epoch,
      expected: expected,
      sessionGuard: sessionGuard,
      envelope: (
        salt: base64Encode(salt),
        verifier: await _verifierOf(kek),
        iterations: _iterations,
        wrapped: await _wrap(kek, dek),
      ),
    );
  }

  /// 盐、校验器和包裹一次发布。失败时原包裹及原密文仍可用。
  Future<void> commitRotation(VaultRotation rotation) =>
      _writeSettings(() async {
        final prefs = await _prefs;
        await prefs.reload();
        final envelope = rotation._envelope;
        final encoded = jsonEncode({
          'salt': envelope.salt,
          'verifier': envelope.verifier,
          'iterations': envelope.iterations,
          'wrapped': envelope.wrapped,
        });
        if (!identical(rotation._vault, this) ||
            rotation._epoch != lockGeneration) {
          throw const VaultLockedException();
        }
        if (_readPasswordEnvelope(prefs) != rotation._expected ||
            (rotation._expected == null && _hasPasswordRecord(prefs))) {
          throw StateError('加密密码已变更，请重新验证后操作');
        }
        rotation._sessionGuard?.check();
        if (!await prefs.setString(_passwordEnvelopeKey, encoded)) {
          await prefs.reload();
          throw StateError('无法保存主密码');
        }
        await prefs.reload();
        if (_readPasswordEnvelope(prefs) != envelope) {
          throw StateError('无法确认主密码已保存');
        }
        if (rotation._epoch == lockGeneration) _verifiedEnvelope = envelope;
      });

  /// 用指定密钥加密（轮换期间对旧/新密钥都适用）。
  Future<String> encryptWith(SecretKey key, String plain) =>
      _encrypt(key, plain);

  /// 用指定密钥解密。
  Future<String> decryptWith(SecretKey key, String stored) =>
      _decrypt(key, stored);

  /// 加密明文（返回 `enc:v1:` 前缀的负载）。未解锁时抛 [VaultLockedException]。
  Future<String> encryptSecret(String plain) async {
    final key = _key;
    if (key == null) throw const VaultLockedException();
    final guard = unlockedGuard(lockGeneration);
    final result = await _encrypt(key, plain);
    guard.check();
    return result;
  }

  Future<String> _encrypt(SecretKey key, String plain) async {
    final algorithm = AesGcm.with256bits();
    final box = await algorithm.encrypt(utf8.encode(plain), secretKey: key);
    final payload = Uint8List.fromList([
      ...box.nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
    return '$_prefix${base64Encode(payload)}';
  }

  /// 解密；不是密文则原样返回（用于兼容历史明文行）。
  Future<String> decryptSecret(String stored) async {
    if (!stored.startsWith(_prefix)) return stored;
    final key = _key;
    if (key == null) throw const VaultLockedException();
    final guard = unlockedGuard(lockGeneration);
    final result = await _decrypt(key, stored);
    guard.check();
    return result;
  }

  Future<String> _decrypt(SecretKey key, String stored) async {
    if (!stored.startsWith(_prefix)) return stored;
    final raw = base64Decode(stored.substring(_prefix.length));
    const nonceLength = 12;
    const macLength = 16;
    if (raw.length <= nonceLength + macLength) {
      throw const FormatException('凭据密文已损坏');
    }
    final box = SecretBox(
      raw.sublist(nonceLength, raw.length - macLength),
      nonce: raw.sublist(0, nonceLength),
      mac: Mac(raw.sublist(raw.length - macLength)),
    );
    final clear = await AesGcm.with256bits().decrypt(box, secretKey: key);
    return utf8.decode(clear);
  }

  static bool looksEncrypted(String value) => value.startsWith(_prefix);

  /// 老库升级：把已验证的派生密钥当 DEK 用，单键发布密码包裹。
  Future<_PasswordEnvelope> _upgradeFromLegacy(
    SharedPreferences prefs,
    _PasswordEnvelope legacy,
    SecretKey kek,
    int epoch,
    CommitAdmissionGuard? sessionGuard,
  ) async {
    final wrapped = await _wrap(kek, kek);
    final verified = (
      salt: legacy.salt,
      verifier: legacy.verifier,
      iterations: legacy.iterations,
      wrapped: wrapped,
    );
    sessionGuard?.check();
    if (epoch != lockGeneration) throw const VaultLockedException();
    if (!await prefs.setString(
      _passwordEnvelopeKey,
      jsonEncode({
        'salt': verified.salt,
        'verifier': verified.verifier,
        'iterations': verified.iterations,
        'wrapped': verified.wrapped,
      }),
    )) {
      await prefs.reload();
      throw StateError('无法更新旧版密码包裹');
    }
    return verified;
  }

  /// 用密码钥匙包裹 DEK。
  Future<String> _wrap(SecretKey kek, SecretKey dek) async {
    final bytes = await dek.extractBytes();
    final encrypted = await _encrypt(kek, base64Encode(bytes));
    return encrypted.substring(_prefix.length);
  }

  /// 解开被包裹的 DEK；失败返回 null（不抛，避免误报为数据损坏）。
  Future<SecretKey?> _unwrap(SecretKey kek, String wrapped) async {
    try {
      final plain = await _decrypt(kek, '$_prefix$wrapped');
      final bytes = base64Decode(plain);
      return bytes.length == 32 ? SecretKey(bytes) : null;
    } on Object {
      return null;
    }
  }

  Future<void> _writeDeviceKey(SecretKey dek) async {
    final bytes = await dek.extractBytes();
    await SecureStorageService.writeStrict(_deviceKeyName, base64Encode(bytes));
  }

  /// 测试用：按 v1 的方式派生一把密码密钥（用于构造老库状态）。
  @visibleForTesting
  Future<({SecretKey key, String salt, String verifier})> deriveLegacyForTest(
    String password,
  ) async {
    final salt = _randomBytes(16);
    final key = await _derive(password, salt, _iterations);
    return (
      key: key,
      salt: base64Encode(salt),
      verifier: await _verifierOf(key),
    );
  }

  Future<SecretKey> _derive(String password, List<int> salt, int iterations) {
    return Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: 256,
    ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);
  }

  Future<String> _verifierOf(SecretKey key) async {
    final bytes = await key.extractBytes();
    return base64Encode(bytes.sublist(0, 16));
  }

  List<int> _randomBytes(int length) {
    final random = Random.secure();
    return [for (var i = 0; i < length; i++) random.nextInt(256)];
  }
}

/// 密码包裹轮换的中间态。数据密钥保持稳定。
final class VaultRotation {
  VaultRotation._({
    required VaultService vault,
    required int epoch,
    required _PasswordEnvelope? expected,
    required CommitAdmissionGuard? sessionGuard,
    required _PasswordEnvelope envelope,
  }) : _vault = vault,
       _epoch = epoch,
       _expected = expected,
       _sessionGuard = sessionGuard,
       _envelope = envelope;

  final VaultService _vault;
  final int _epoch;
  final _PasswordEnvelope? _expected;
  final CommitAdmissionGuard? _sessionGuard;
  final _PasswordEnvelope _envelope;
}
