import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract interface class SecureStorageBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
}

class _FlutterSecureStorageBackend implements SecureStorageBackend {
  _FlutterSecureStorageBackend() : _storage = _createPlatformStorage();

  static FlutterSecureStorage _createPlatformStorage() {
    if (Platform.isMacOS) {
      return const FlutterSecureStorage(
        mOptions: MacOsOptions(usesDataProtectionKeychain: false),
      );
    }
    // Keep the existing namespace and cipher defaults. A key/migration failure
    // must propagate, never erase the namespace containing the database key.
    return const FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false),
    );
  }

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

class SecureStorageService {
  SecureStorageService._();

  static final SecureStorageBackend _defaultBackend =
      _FlutterSecureStorageBackend();
  static SecureStorageBackend _backend = _defaultBackend;

  /// Trust v2 uses the backend directly: no preference migration and no key
  /// creation. The caller must treat a missing value as unknown/disabled.
  static Future<String?> readStrict(String key) => _backend.read(key);

  /// Exact readback is required; this does not promise power-loss durability.
  static Future<void> writeStrict(String key, String value) async {
    await _backend.write(key, value);
    if (await _backend.read(key) != value) {
      throw StateError('trust secure write readback mismatch');
    }
  }

  static Future<void> deleteStrict(String key) async {
    await _backend.delete(key);
    if (await _backend.read(key) != null) {
      throw StateError('trust secure delete readback mismatch');
    }
  }

  static const String _legacyPrefix = 'secure_';

  /// SharedPreferences removes its cached entry before the platform write.
  /// Reload the persisted view; cache-null alone is never deletion evidence.
  /// Readback is an API-level check, not a power-loss durability guarantee.
  static Future<void> _removeLegacy(SharedPreferences prefs, String key) async {
    await prefs.reload();
    if (!prefs.containsKey(key)) return;
    final removed = await prefs.remove(key);
    await prefs.reload();
    if (!removed || prefs.containsKey(key)) {
      throw StateError('旧明文秘密未能清除，请修复存储后重试');
    }
  }

  /// Reads a secret only after any old plaintext copy has been removed.
  /// A previous failed migration may already have written the secure value.
  static Future<String?> read(String key) async {
    final value = await _backend.read(key);
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (value != null) {
      await _removeLegacy(prefs, '$_legacyPrefix$key');
      return value;
    }
    final legacyValue = prefs.getString('$_legacyPrefix$key');
    if (legacyValue == null) return null;

    await writeStrict(key, legacyValue);
    await _removeLegacy(prefs, '$_legacyPrefix$key');
    return legacyValue;
  }

  static Future<void> write(String key, String value) async {
    await writeStrict(key, value);
    final prefs = await SharedPreferences.getInstance();
    await _removeLegacy(prefs, '$_legacyPrefix$key');
  }

  static Future<void> delete(String key) async {
    await deleteStrict(key);
    final prefs = await SharedPreferences.getInstance();
    await _removeLegacy(prefs, '$_legacyPrefix$key');
  }

  static Future<void> deleteAll() async {
    await _backend.deleteAll();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final keys = prefs
        .getKeys()
        .where((key) => key.startsWith(_legacyPrefix))
        .toList();
    for (final key in keys) {
      await _removeLegacy(prefs, key);
    }
  }

  /// Returns a persistent random 256-bit key, creating it on first use.
  static Future<String> getOrCreateKey(String keyName) async {
    final existing = await read(keyName);
    if (existing != null) {
      try {
        if (base64Url.decode(base64Url.normalize(existing)).length == 32) {
          return existing;
        }
      } on FormatException {
        // Fail closed below rather than silently replacing a database key.
      }
      throw StateError('安全存储中的数据库密钥无效，拒绝使用未加密数据库');
    }

    final bytes = List<int>.generate(32, (_) => Random.secure().nextInt(256));
    final key = base64Url.encode(bytes).replaceAll('=', '');
    await write(keyName, key);
    return key;
  }

  @visibleForTesting
  static void setBackendForTesting(SecureStorageBackend backend) {
    _backend = backend;
  }

  @visibleForTesting
  static void resetBackendForTesting() {
    _backend = _defaultBackend;
  }
}
