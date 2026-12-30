import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'support/auth_secure_storage_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MockSecureStorageBackend backend;
  setUp(() {
    backend = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(backend);
    SharedPreferences.setMockInitialValues({
      'secure_trust:v2/install/owner/id/root/1': 'legacy-secret',
    });
  });
  tearDown(SecureStorageService.resetBackendForTesting);
  test(
    'strict trust reads never migrate preferences or create missing keys',
    () async {
      const key = 'trust:v2/install/owner/id/root/1';
      expect(await SecureStorageService.readStrict(key), isNull);
      expect(backend.values, isEmpty);
      expect(
        (await SharedPreferences.getInstance()).getString('secure_$key'),
        'legacy-secret',
      );
    },
  );
  test(
    'strict write verifies backend and never removes legacy preferences',
    () async {
      const key = 'trust:v2/install/owner/id/anchor/1';
      await SecureStorageService.writeStrict(key, 'prepared');
      expect(await SecureStorageService.readStrict(key), 'prepared');
      backend.writeError = StateError('offline');
      await expectLater(
        SecureStorageService.writeStrict(key, 'committed'),
        throwsStateError,
      );
      expect(await SecureStorageService.readStrict(key), 'prepared');
    },
  );
  test('strict deletion is scoped and read back', () async {
    backend.values.addAll({'trust:v2/a': 'a', 'trust:v2/b': 'b'});
    await SecureStorageService.deleteStrict('trust:v2/a');
    expect(backend.values, {'trust:v2/b': 'b'});
  });
}
