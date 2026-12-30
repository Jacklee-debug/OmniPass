import 'dart:async';
import 'package:drift/native.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/session_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final fault in ['marker-write', 'marker-read', 'marker-delete']) {
    test(
      '$fault exception fails closed and password retry remains safe',
      () async {
        SharedPreferences.setMockInitialValues({});
        final backend = MemoryRegistrationStorage();
        SecureStorageService.setBackendForTesting(backend);
        addTearDown(SecureStorageService.resetBackendForTesting);
        final db = AppDatabase.test(NativeDatabase.memory());
        addTearDown(db.close);
        final session = SessionManager(db);
        if (fault == 'marker-write') {
          backend.fault = fault;
          await expectLater(
            session.register(
              username: 'pending',
              email: 'p@example.test',
              password: 'secret123',
            ),
            throwsA(isA<StateError>()),
          );
          expect(
            await session.authService.getUserByUsername('pending'),
            isNull,
          );
        } else {
          await expectLater(
            session.register(
              username: 'pending',
              email: 'p@example.test',
              password: 'secret123',
            ),
            throwsA(isA<RegistrationRecoveryRequired>()),
          );
          backend.fault = fault;
          var shown = false;
          await expectLater(
            session.login(
              'pending',
              'secret123',
              confirmRecovery: (_) async {
                shown = true;
                return true;
              },
            ),
            throwsA(isA<StateError>()),
          );
          expect(shown, fault == 'marker-delete');
          expect(await session.getCurrentUserId(), isNull);
          final user = (await session.authService.getUserByUsername(
            'pending',
          ))!;
          expect(backend.data['registration_pending:${user.id}'], '1');
          backend.fault = null;
          expect(
            (await session.login(
              'pending',
              'secret123',
              confirmRecovery: (_) async => true,
            )).id,
            user.id,
          );
        }
        expect(
          (await SharedPreferences.getInstance()).getString('current_user_id'),
          fault == 'marker-write' ? isNull : isNotNull,
        );
      },
    );
  }

  test(
    'hash persisted but unconfirmed resumes after fresh backend reload',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      String? abandonedCode;
      await expectLater(
        session.register(
          username: 'pending',
          email: 'p@example.test',
          password: 'secret123',
          confirmRecovery: (code) async {
            abandonedCode = code;
            return null;
          },
        ),
        throwsA(isA<StateError>()),
      );
      final user = (await session.authService.getUserByUsername('pending'))!;
      expect(
        await RecoveryCodeService.verify('pending', abandonedCode!),
        isTrue,
      );
      final freshBackend = MemoryRegistrationStorage()
        ..data.addAll(backend.data);
      SecureStorageService.setBackendForTesting(freshBackend);
      final fresh = SessionManager(db);
      String? confirmedCode;
      expect(
        (await fresh.login(
          'pending',
          'secret123',
          confirmRecovery: (code) async {
            confirmedCode = code;
            return true;
          },
        )).id,
        user.id,
      );
      expect(confirmedCode, isNot(abandonedCode));
      expect(
        await RecoveryCodeService.verify('pending', confirmedCode!),
        isTrue,
      );
      expect(freshBackend.data['registration_pending:${user.id}'], isNull);
    },
  );

  test(
    'legacy and already complete recovery accounts never rotate on password login',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      for (final name in ['legacy', 'complete']) {
        await session.authService.register(
          username: name,
          email: '$name@example.test',
          password: 'secret123',
        );
        if (name == 'complete') {
          await RecoveryCodeService.save(name, 'ABCD-EFGH-JKLM');
        }
        final before = Map<String, String>.from(backend.data);
        var shown = false;
        await session.login(
          name,
          'secret123',
          confirmRecovery: (_) async {
            shown = true;
            return true;
          },
        );
        expect(shown, isFalse);
        expect(backend.data, before);
      }
    },
  );

  test(
    'resume admitted before old confirmation clears marker cannot rotate a confirmed code',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage()..blockMarkerDelete = true;
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      String? oldCode;
      final old = session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
        confirmRecovery: (code) async {
          oldCode = code;
          return true;
        },
      );
      final oldFailure = expectLater(old, throwsA(isA<StateError>()));
      await backend.deleteStarted.future;
      final fresh = SessionManager(db);
      final resumed = fresh.login(
        'pending',
        'secret123',
        confirmRecovery: (_) async => false,
      );
      final resumedFailure = expectLater(resumed, throwsA(isA<StateError>()));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      backend.deleteRelease.complete();
      await oldFailure;
      await resumedFailure;
      expect(await RecoveryCodeService.verify('pending', oldCode!), isTrue);
      expect(await fresh.getCurrentUserId(), isNull);
    },
  );

  test(
    'isActive false during final eligibility read prevents session commit',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      var active = true;
      final old = session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
        isActive: () => active,
        confirmRecovery: (_) async {
          backend.blockReadKey = backend.data.keys.singleWhere(
            (k) => k.startsWith('registration_pending:'),
          );
          return true;
        },
      );
      final failure = expectLater(old, throwsA(isA<StateError>()));
      await backend.readStarted.future;
      active = false;
      backend.readRelease.complete();
      await failure;
      expect(await session.getCurrentUserId(), isNull);
    },
  );

  test(
    'session persistence exception reports an explicit retryable error',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = RefusingSessionPreferences()..throwSession = true;
      SharedPreferencesStorePlatform.instance = store;
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      await expectLater(
        session.register(
          username: 'pending',
          email: 'p@example.test',
          password: 'secret123',
          confirmRecovery: (_) async => true,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('会话保存失败'),
          ),
        ),
      );
      final user = (await session.authService.getUserByUsername('pending'))!;
      expect(backend.data['registration_pending:${user.id}'], isNull);
      expect(await session.getCurrentUserId(), isNull);
      store.throwSession = false;
      store.refuse = false;
      expect((await session.login('pending', 'secret123')).id, user.id);
    },
  );

  test(
    'blocked confirmed session write is not authorized from optimistic cache',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = RefusingSessionPreferences()
        ..refuse = false
        ..blockFirstSession = true;
      SharedPreferencesStorePlatform.instance = store;
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      final saving = session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
        confirmRecovery: (_) async => true,
      );
      await store.started.future;
      final observed = await session.getCurrentUserId();
      store.release.complete();
      final user = await saving;
      expect(observed, isNull);
      expect(await session.getCurrentUserId(), user.id);
    },
  );

  test(
    'late confirmed session write cannot replace a newer account session',
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = RefusingSessionPreferences()..refuse = false;
      SharedPreferencesStorePlatform.instance = store;
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      final b = await session.authService.register(
        username: 'accountB',
        email: 'b@example.test',
        password: 'secret123',
      );
      store.blockFirstSession = true;
      final old = session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
        confirmRecovery: (_) async => true,
      );
      final failure = expectLater(old, throwsA(isA<StateError>()));
      await store.started.future;
      final fresh = SessionManager(db);
      final replacement = fresh.saveUserSession(b.id, password: 'secret123');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      store.release.complete();
      await failure;
      await replacement;
      await (await SharedPreferences.getInstance()).reload();
      expect(await fresh.getCurrentUserId(), b.id);
    },
  );

  test(
    'marker deletion that did not persist prevents authentication',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage()..dropMarkerDelete = true;
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      await expectLater(
        session.register(
          username: 'pending',
          email: 'p@example.test',
          password: 'secret123',
          confirmRecovery: (_) async => true,
        ),
        throwsA(isA<StateError>()),
      );
      final user = (await session.authService.getUserByUsername('pending'))!;
      expect(await session.getCurrentUserId(), isNull);
      expect(backend.data['registration_pending:${user.id}'], '1');
    },
  );

  test('marker write that did not persist cannot create an account', () async {
    SharedPreferences.setMockInitialValues({});
    final backend = MemoryRegistrationStorage()..dropMarkerWrite = true;
    SecureStorageService.setBackendForTesting(backend);
    addTearDown(SecureStorageService.resetBackendForTesting);
    final db = AppDatabase.test(NativeDatabase.memory());
    addTearDown(db.close);
    final session = SessionManager(db);
    await expectLater(
      session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
      ),
      throwsA(isA<StateError>()),
    );
    expect(await session.authService.getUserByUsername('pending'), isNull);
    expect(await session.getCurrentUserId(), isNull);
  });

  test(
    'hash write that did not persist cannot expose a recovery code',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage()..dropHashWrite = true;
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      var shown = false;
      await expectLater(
        session.register(
          username: 'pending',
          email: 'p@example.test',
          password: 'secret123',
          confirmRecovery: (_) async {
            shown = true;
            return true;
          },
        ),
        throwsA(isA<StateError>()),
      );
      expect(shown, isFalse);
      expect(await session.getCurrentUserId(), isNull);
    },
  );

  test(
    'replacement during blocked session eligibility read prevents old session commit',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      final a = await session.authService.register(
        username: 'accountA',
        email: 'a@example.test',
        password: 'secret123',
      );
      final b = await session.authService.register(
        username: 'accountB',
        email: 'b@example.test',
        password: 'secret123',
      );
      backend.blockReadKey = 'registration_pending:${a.id}';
      final old = session.saveUserSession(a.id, password: 'secret123');
      final failure = expectLater(old, throwsA(isA<StateError>()));
      await backend.readStarted.future;
      final replacement = session.saveUserSession(b.id, password: 'secret123');
      backend.readRelease.complete();
      await failure;
      await replacement;
      expect(await session.getCurrentUserId(), b.id);
    },
  );

  test(
    'late old hash write cannot replace the resumed confirmed recovery code',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage()..blockFirstHash = true;
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      final old = session.register(
        username: 'pending',
        email: 'p@example.test',
        password: 'secret123',
        confirmRecovery: (_) async => true,
      );
      final oldFailure = expectLater(old, throwsA(isA<StateError>()));
      await backend.hashStarted.future;
      final fresh = SessionManager(db);
      String? confirmedCode;
      final resumed = fresh.login(
        'pending',
        'secret123',
        confirmRecovery: (code) async {
          confirmedCode = code;
          return true;
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      backend.hashRelease.complete();
      await oldFailure;
      final user = await resumed;
      expect(
        await RecoveryCodeService.verify(user.username, confirmedCode!),
        isTrue,
      );
      expect(await fresh.getCurrentUserId(), user.id);
    },
  );

  test(
    'persisted pending account ID cannot restore an authenticated session',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      await expectLater(
        session.register(
          username: 'pending',
          email: 'p@example.test',
          password: 'secret123',
        ),
        throwsA(isA<RegistrationRecoveryRequired>()),
      );
      final user = (await session.authService.getUserByUsername('pending'))!;
      await (await SharedPreferences.getInstance()).setString(
        'current_user_id',
        user.id,
      );
      final fresh = SessionManager(db);
      expect(await fresh.getCurrentUserId(), isNull);
      expect(await fresh.isLoggedIn(), isFalse);
    },
  );

  test(
    'pending account cannot bypass confirmation through saveUserSession',
    () async {
      SharedPreferences.setMockInitialValues({});
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      await expectLater(
        session.register(
          username: 'pending',
          email: 'p@example.test',
          password: 'secret123',
        ),
        throwsA(isA<RegistrationRecoveryRequired>()),
      );
      final user = (await session.authService.getUserByUsername('pending'))!;
      await expectLater(
        session.saveUserSession(user.id, password: 'secret123'),
        throwsA(isA<StateError>()),
      );
      expect(await session.getCurrentUserId(), isNull);
    },
  );

  test(
    'false session persistence cannot authenticate from the preferences cache',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final store = RefusingSessionPreferences();
      SharedPreferencesStorePlatform.instance = store;
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      final user = await session.authService.register(
        username: 'legacy',
        email: 'l@example.test',
        password: 'secret123',
      );
      await expectLater(
        session.saveUserSession(user.id, password: 'secret123'),
        throwsA(isA<StateError>()),
      );
      expect(await session.getCurrentUserId(), isNull);
      expect(
        (await SharedPreferences.getInstance()).getString('current_user_id'),
        isNull,
      );
    },
  );

  test(
    'interrupted registration requires password and resumes after backend reload',
    () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final backend = MemoryRegistrationStorage();
      SecureStorageService.setBackendForTesting(backend);
      addTearDown(SecureStorageService.resetBackendForTesting);
      final first = SessionManager(db);
      await expectLater(
        first.register(
          username: 'pending',
          email: 'p@example.test',
          password: 'secret123',
        ),
        throwsA(isA<Exception>()),
      );
      final user = await first.authService.getUserByUsername('pending');
      expect(user, isNotNull);
      expect(await first.getCurrentUserId(), isNull);
      expect(backend.data['registration_pending:${user!.id}'], '1');
      final fresh = MemoryRegistrationStorage()..data.addAll(backend.data);
      SecureStorageService.setBackendForTesting(fresh);
      final rebuilt = SessionManager(db);
      await expectLater(
        rebuilt.login('pending', 'wrong'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        rebuilt.login('pending', 'secret123'),
        throwsA(
          predicate(
            (e) => e.runtimeType.toString() == 'RegistrationRecoveryRequired',
          ),
        ),
      );
      expect(await rebuilt.getCurrentUserId(), isNull);
      expect(fresh.data['registration_pending:${user.id}'], '1');
    },
  );
}

class RefusingSessionPreferences extends InMemorySharedPreferencesStore {
  RefusingSessionPreferences() : super.withData({});
  bool refuse = true;
  bool throwSession = false;
  bool blockFirstSession = false;
  final started = Completer<void>();
  final release = Completer<void>();
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key == 'flutter.current_user_id') {
      if (throwSession) throw Exception('platform storage failure');
      if (refuse) return false;
      if (blockFirstSession) {
        blockFirstSession = false;
        started.complete();
        await release.future;
      }
    }
    return super.setValue(type, key, value);
  }
}

class MemoryRegistrationStorage implements SecureStorageBackend {
  final data = <String, String>{};
  bool blockFirstHash = false;
  String? fault;
  bool dropHashWrite = false;
  bool dropMarkerWrite = false;
  bool dropMarkerDelete = false;
  bool blockMarkerDelete = false;
  final deleteStarted = Completer<void>();
  final deleteRelease = Completer<void>();
  String? blockReadKey;
  final readStarted = Completer<void>();
  final readRelease = Completer<void>();
  final hashStarted = Completer<void>();
  final hashRelease = Completer<void>();
  @override
  Future<String?> read(String key) async {
    if (fault == 'marker-read' && key.startsWith('registration_pending:')) {
      throw StateError('marker read failed');
    }
    if (key == blockReadKey) {
      blockReadKey = null;
      readStarted.complete();
      await readRelease.future;
    }
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (fault == 'marker-write' && key.startsWith('registration_pending:')) {
      throw StateError('marker write failed');
    }
    if (dropHashWrite && key.startsWith('recovery_code_hash:')) return;
    if (dropMarkerWrite && key.startsWith('registration_pending:')) return;
    if (blockFirstHash && key.startsWith('recovery_code_hash:')) {
      blockFirstHash = false;
      hashStarted.complete();
      await hashRelease.future;
    }
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (fault == 'marker-delete' && key.startsWith('registration_pending:')) {
      throw StateError('marker delete failed');
    }
    if (key.startsWith('registration_pending:')) {
      if (dropMarkerDelete) return;
      if (blockMarkerDelete) {
        blockMarkerDelete = false;
        deleteStarted.complete();
        await deleteRelease.future;
      }
    }
    data.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    data.clear();
  }
}
