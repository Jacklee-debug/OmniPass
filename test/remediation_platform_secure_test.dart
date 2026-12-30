import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Mock only the locked transitive platform interface; production deps unchanged.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class MemorySecrets implements SecureStorageBackend {
  final values = <String, String>{};
  bool rejectReadback = false;
  @override
  Future<String?> read(String key) async => rejectReadback ? null : values[key];
  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    values.clear();
  }
}

class PersistentPrefs extends InMemorySharedPreferencesStore {
  PersistentPrefs()
    : super.withData({
        'flutter.secure_key': 'old-secret',
        'flutter.ordinary': 'keep',
      });
  String mode = 'false';
  @override
  Future<bool> remove(String key) async {
    if (mode == 'throw') throw StateError('synthetic remove failure');
    if (mode == 'lie') return true;
    if (mode == 'false') return false;
    return super.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MemorySecrets backend;
  late PersistentPrefs prefs;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    prefs = PersistentPrefs();
    SharedPreferencesStorePlatform.instance = prefs;
    backend = MemorySecrets();
    SecureStorageService.setBackendForTesting(backend);
  });
  tearDown(SecureStorageService.resetBackendForTesting);

  for (final mode in ['false', 'throw', 'lie']) {
    test(
      'SURF-01 migration rejects $mode persistent removal despite empty cache',
      () async {
        prefs.mode = mode;
        await expectLater(SecureStorageService.read('key'), throwsStateError);
        expect(backend.values['key'], 'old-secret');
        expect((await prefs.getAll())['flutter.secure_key'], 'old-secret');
        // A successful secure write on the first attempt must not bypass cleanup on retry.
        await expectLater(SecureStorageService.read('key'), throwsStateError);
      },
    );
  }
  for (final operation in ['write', 'delete', 'deleteAll']) {
    test(
      'SURF-01 $operation rejects false and preserves durable witness',
      () async {
        final action = switch (operation) {
          'write' => SecureStorageService.write('key', 'new-secret'),
          'delete' => SecureStorageService.delete('key'),
          _ => SecureStorageService.deleteAll(),
        };
        await expectLater(action, throwsStateError);
        expect((await prefs.getAll())['flutter.secure_key'], 'old-secret');
      },
    );
  }
  test('SURF-01 successful migration removes only the legacy secret', () async {
    prefs.mode = 'ok';
    expect(await SecureStorageService.read('key'), 'old-secret');
    expect((await prefs.getAll())['flutter.secure_key'], isNull);
    expect((await prefs.getAll())['flutter.ordinary'], 'keep');
  });
  test(
    'SURF-01 secure write must read back before deleting the only old copy',
    () async {
      prefs.mode = 'ok';
      backend.rejectReadback = true;
      await expectLater(SecureStorageService.read('key'), throwsStateError);
      expect((await prefs.getAll())['flutter.secure_key'], 'old-secret');
    },
  );
}
