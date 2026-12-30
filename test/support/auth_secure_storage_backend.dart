import 'package:omnipass/core/security/secure_storage_service.dart';

/// In-memory backend for auth tests; never touches Keychain/Keystore.
class MockSecureStorageBackend implements SecureStorageBackend {
  final values = <String, String>{};
  Object? readError;
  final readErrors = <String, Object>{};
  Object? writeError;
  Object? deleteError;
  final deletedKeys = <String>[];

  @override
  Future<String?> read(String key) async {
    if (readError != null) throw readError!;
    final error = readErrors[key];
    if (error != null) throw error;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (writeError != null) throw writeError!;
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (deleteError != null) throw deleteError!;
    deletedKeys.add(key);
    values.remove(key);
  }

  @override
  Future<void> deleteAll() async =>
      throw StateError('Never delete another account secrets');
}
