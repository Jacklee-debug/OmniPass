import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemorySecureStorage implements SecureStorageBackend {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<void> deleteAll() async => values.clear();

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MemorySecureStorage secureStore;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    secureStore = _MemorySecureStorage();
    SecureStorageService.setBackendForTesting(secureStore);
  });

  tearDown(() {
    SecureStorageService.resetBackendForTesting();
  });

  group('RecoveryCodeService 恢复码', () {
    test('生成格式为三组四位无歧义字符', () {
      final code = RecoveryCodeService.generate();
      expect(code, matches(RegExp(r'^[A-Z2-9]{4}-[A-Z2-9]{4}-[A-Z2-9]{4}$')));
      expect(code.contains('0'), isFalse);
      expect(code.contains('1'), isFalse);
      expect(code.contains('O'), isFalse);
      expect(code.contains('I'), isFalse);
    });

    test('保存后可校验，错误码拒绝', () async {
      final code = RecoveryCodeService.generate();
      expect(await RecoveryCodeService.hasCode('alice'), isFalse);
      expect(await RecoveryCodeService.verify('alice', code), isFalse);

      await RecoveryCodeService.save('alice', code);
      expect(await RecoveryCodeService.hasCode('alice'), isTrue);
      expect(await RecoveryCodeService.verify('alice', code), isTrue);
      // 大小写与空白不敏感
      expect(await RecoveryCodeService.verify('alice', '  ${code.toLowerCase()}  '), isTrue);
      expect(await RecoveryCodeService.verify('alice', 'XXXX-XXXX-XXXX'), isFalse);
      // 按用户名隔离
      expect(await RecoveryCodeService.verify('bob', code), isFalse);
    });

    test('只存哈希，不落明文', () async {
      final code = RecoveryCodeService.generate();
      await RecoveryCodeService.save('alice', code);
      final stored = secureStore.values['recovery_code_hash:alice']!;
      expect(stored.contains(code), isFalse);
      expect(stored, startsWith(r'$2'));
    });
  });
}
