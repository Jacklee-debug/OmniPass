import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'support/auth_secure_storage_backend.dart';

class _Backing extends InMemorySharedPreferencesStore {
  _Backing() : super.withData({});
  String? removeFault;
  void Function()? onRead;
  @override
  Future<Map<String, Object>> getAll() async {
    final hook = onRead;
    onRead = null;
    hook?.call();
    return super.getAll();
  }
  @override
  Future<bool> remove(String key) async {
    if (key == 'flutter.current_user_id') {
      if (removeFault == 'false') return false;
      if (removeFault == 'throw') throw StateError('synthetic removal fault');
    }
    return super.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Backing store;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = _Backing();
    SharedPreferencesStorePlatform.instance = store;
    SecureStorageService.setBackendForTesting(MockSecureStorageBackend());
    SessionNotificationAction.invalidate();
  });
  tearDown(SecureStorageService.resetBackendForTesting);

  test('capture uses backing owner after external cold metadata seed', () async {
    final prefs = await SharedPreferences.getInstance();
    await store.setValue('String', 'flutter.current_user_id', 'account-A');
    expect(prefs.getString('current_user_id'), isNull);
    final epoch = SessionNotificationAction.commitEpoch.value;
    final lease = await SessionNotificationAction.capture(operation: (_) async => true);
    // Existing secure read must keep its persisted plaintext-cleanup guarantee.
    expect(await SecureStorageService.read('missing-synthetic-secret'), isNull);
    expect(SessionNotificationAction.commitEpoch.value, epoch,
        reason: 'cache refresh is not session revocation');
    expect(lease.userId, 'account-A');
    expect(await lease.isCurrent(), isTrue);
  });

  for (final fault in ['false', 'throw']) {
    test('capture reloads residual backing after $fault optimistic removal', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('current_user_id', 'account-A');
      store.removeFault = fault;
      if (fault == 'throw') {
        await expectLater(prefs.remove('current_user_id'), throwsStateError);
      } else {
        expect(await prefs.remove('current_user_id'), isFalse);
      }
      expect(prefs.getString('current_user_id'), isNull);
      expect((await store.getAll())['flutter.current_user_id'], 'account-A');
      final lease = await SessionNotificationAction.capture(operation: (_) async => true);
      await SecureStorageService.read('missing-synthetic-secret');
      expect(lease.userId, 'account-A');
      expect(await lease.isCurrent(), isTrue);
    });
  }

  test('revocation during capture reload never rebaselines epoch', () async {
    await SharedPreferences.getInstance();
    var calls = 0;
    store.onRead = SessionNotificationAction.invalidate;
    final lease = await SessionNotificationAction.capture(operation: (_) async {
      calls++;
      return true;
    });
    // RED also detects a capture which never reads the durable snapshot.
    expect(store.onRead, isNull);
    expect(await lease.isCurrent(), isFalse);
    await expectLater(lease.run(), throwsA(isA<ExpiredNotificationAction>()));
    expect(calls, 0);
  });

  test('unchanged backing capture permits the operation once', () async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('current_user_id', 'account-A');
    var calls = 0;
    final lease = await SessionNotificationAction.capture(operation: (id) async {
      expect(id, 'account-A');
      calls++;
      return true;
    });
    expect(await lease.run(), isTrue);
    expect(calls, 1);
  });
}
