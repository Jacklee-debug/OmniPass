import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';

class BrokenStorage implements SecureStorageBackend {
  int writes = 0;
  int deletes = 0;
  @override
  Future<String?> read(String key) async =>
      throw PlatformException(code: 'synthetic-keystore-mismatch');
  @override
  Future<void> write(String key, String value) async {
    writes++;
  }

  @override
  Future<void> delete(String key) async {
    deletes++;
  }

  @override
  Future<void> deleteAll() async {
    deletes++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'SURF-02 application explicitly disables destructive Android error reset',
    () {
      final source = File(
        'lib/core/security/secure_storage_service.dart',
      ).readAsStringSync();
      expect(source, contains('aOptions: AndroidOptions(resetOnError: false)'));
      // The locked 11.2.0 constructor/serialization is exercised, not a guessed API.
      expect(
        const AndroidOptions(resetOnError: false).toMap()['resetOnError'],
        'false',
      );
    },
  );
  test(
    'SURF-02 failed key read propagates without generating or deleting any key',
    () async {
      final backend = BrokenStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      await expectLater(
        SecureStorageService.getOrCreateKey('database_encryption_key'),
        throwsA(isA<PlatformException>()),
      );
      expect(backend.writes, 0);
      expect(backend.deletes, 0);
    },
  );
}
