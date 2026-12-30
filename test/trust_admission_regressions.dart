part of 'trust_kernel_test.dart';

// COMMIT admission regression checks run only in the private test library.
void _trustAdmissionRegressions() {
  late AppDatabase db;
  late MockSecureStorageBackend backend;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = MockSecureStorageBackend();
    SecureStorageService.setBackendForTesting(backend);
    db = AppDatabase.test(NativeDatabase.memory());
    _TrustKernel._unsafeOwners.clear();
    SessionManager._authenticatedUserId = null;
    SessionManager._source = null;
    SessionManager._activeGrant = null;
  });
  tearDown(() async {
    await db.close();
    SecureStorageService.resetBackendForTesting();
  });

  for (final clock in ['wall', 'mono']) {
    for (final boundary in [60999, 61000, 61001, 999]) {
      test(
        '$clock COMMIT admission $boundary full DB rollback and exact status',
        () async {
          await db.close();
          final hold = _CommitHold();
          db = AppDatabase.test(NativeDatabase.memory().interceptWith(hold));
          final time = CommitAdmissionClock.mutable(
            wallMilliseconds: 1001,
            monotonicMilliseconds: 1001,
          );
          final f = await _Fixture.create(db, backend, clock: time);
          final before = await _databaseState(db);
          hold.armed = true;
          final pending = f.kernel._consume(f.attempt, f.grant);
          await hold.entered.future;
          if (clock == 'wall') {
            time.wallMilliseconds = boundary;
          } else {
            time.monotonicMilliseconds = boundary;
          }
          hold.release.complete();
          final result = await pending;
          expect(hold.realSends, 1);
          expect(
            result.status,
            boundary == 60999
                ? TrustGrantStatus.consumed
                : TrustGrantStatus.expired,
          );
          if (boundary != 60999) {
            expect(await _databaseState(db), before);
            expect(
              backend.values[f.kernel._anchorKey(b(1), b(5))],
              contains('prepared'),
            );
            final fresh = MockSecureStorageBackend()
              ..values.addAll(backend.values);
            SecureStorageService.setBackendForTesting(fresh);
            _TrustKernel._unsafeOwners.clear();
            time.wallMilliseconds = time.monotonicMilliseconds = 1001;
            expect(
              (await f.kernel._consume(f.attempt, f.grant)).status,
              TrustGrantStatus.secureStateUnknown,
            );
            expect(await _databaseState(db), before);
          }
        },
      );
    }
  }

  for (final revokeFirst in [false, true]) {
    test(
      'queue revokeFirst=$revokeFirst fences before any consume prepared write',
      () async {
        final manager = SessionManager(db);
        final f = await _Fixture.create(db, backend);
        manager._trust = f.kernel;
        final cap = await _reauth(db, f);
        final entered = Completer<void>(), release = Completer<void>();
        final blocker = _TrustKernel._admit(() async {
          entered.complete();
          await release.future;
        });
        await entered.future;
        Future<bool>? revoke;
        if (revokeFirst) revoke = f.kernel._revoke(b(1), b(4), cap);
        final pending = manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        );
        revoke ??= f.kernel._revoke(b(1), b(4), cap);
        release.complete();
        await blocker;
        expect(await pending, isNot(TrustGrantStatus.published));
        expect(await revoke, isTrue);
        expect(await manager.getCurrentUserId(), isNull);
        expect(
          await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
          isEmpty,
        );
        expect(
          await db
              .customSelect(
                "SELECT * FROM trust_mutations WHERE kind='consume'",
              )
              .get(),
          isEmpty,
        );
      },
    );
  }

  test(
    'revoke while actual consume send held rolls all consume DB state back',
    () async {
      await db.close();
      final hold = _CommitHold();
      db = AppDatabase.test(NativeDatabase.memory().interceptWith(hold));
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      final cap = await _reauth(db, f);
      final before = await _databaseState(db);
      hold.armed = true;
      final pending = manager.acceptTrustLoginGrant(
        attempt: f.attempt,
        coseSign1: f.grant,
      );
      await hold.entered.future;
      final revoke = f.kernel._revoke(b(1), b(4), cap);
      hold.release.complete();
      expect(await pending, TrustGrantStatus.staleAttempt);
      // Prepared anchor deliberately denies revoke too: never auto-heal it.
      expect(await revoke, isFalse);
      expect(await _databaseState(db), before);
      expect(await manager.getCurrentUserId(), isNull);
    },
  );

  for (final phase in ['prepared', 'committed']) {
    for (final failure in ['throw', 'ignore']) {
      test(
        'revoke $phase-$failure ends matching lease without false durable claim',
        () async {
          final controlled = _ControlledSecrets();
          backend = controlled;
          SecureStorageService.setBackendForTesting(backend);
          final manager = SessionManager(db);
          final f = await _Fixture.create(db, backend);
          manager._trust = f.kernel;
          expect(
            await manager.acceptTrustLoginGrant(
              attempt: f.attempt,
              coseSign1: f.grant,
            ),
            TrustGrantStatus.published,
          );
          controlled.mode = '$phase-$failure';
          expect(
            await manager.revokeTrustApprover(
              deviceId: b(4),
              password: 'test-password',
            ),
            isFalse,
          );
          expect(await manager.getCurrentUserId(), isNull);
          expect(
            await db.customSelect('SELECT * FROM trust_tombstones').get(),
            hasLength(phase == 'committed' ? 1 : 0),
          );
        },
      );
    }
  }

  test(
    'other owner revoke failure does not terminate independent grant lease',
    () async {
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        TrustGrantStatus.published,
      );
      expect(
        await f.kernel._revoke(b(80), b(4), await _reauth(db, f)),
        isFalse,
      );
      expect(await manager.getCurrentUserId(), f.userId);
      expect(manager.authenticationSource, SessionAuthenticationSource.grant);
    },
  );

  for (final operation in ['consume', 'revoke']) {
    for (final phase in ['prepared', 'committed']) {
      test(
        '$operation $phase write persisted then threw ACK loss denies lease',
        () async {
          final controlled = _ControlledSecrets();
          backend = controlled;
          SecureStorageService.setBackendForTesting(backend);
          final manager = SessionManager(db);
          final f = await _Fixture.create(db, backend);
          manager._trust = f.kernel;
          if (operation == 'revoke') {
            expect(
              await manager.acceptTrustLoginGrant(
                attempt: f.attempt,
                coseSign1: f.grant,
              ),
              TrustGrantStatus.published,
            );
          }
          controlled.afterWrite = (key, value) async {
            if (key.endsWith('/anchor/1') && value.contains(phase)) {
              throw StateError('synthetic durable write ACK loss');
            }
          };
          if (operation == 'consume') {
            expect(
              await manager.acceptTrustLoginGrant(
                attempt: f.attempt,
                coseSign1: f.grant,
              ),
              TrustGrantStatus.storageFailure,
            );
          } else {
            expect(
              await manager.revokeTrustApprover(
                deviceId: b(4),
                password: 'test-password',
              ),
              isFalse,
            );
          }
          expect(await manager.getCurrentUserId(), isNull);
          final table = operation == 'consume'
              ? 'trust_grant_receipts'
              : 'trust_tombstones';
          expect(
            await db.customSelect('SELECT * FROM $table').get(),
            hasLength(phase == 'committed' ? 1 : 0),
          );
          expect(
            backend.values[f.kernel._anchorKey(b(1), b(5))],
            contains(phase),
          );
        },
      );
    }
  }

  for (final transition in ['revoke', 'rebuild', 'same-account', 'ABA']) {
    test('grant publication prefs await cannot survive $transition', () async {
      final preferences = _HeldPreferences();
      SharedPreferencesStorePlatform.instance = preferences;
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      final cap = await _reauth(db, f);
      preferences.armed = true;
      final pending = manager.acceptTrustLoginGrant(
        attempt: f.attempt,
        coseSign1: f.grant,
      );
      await preferences.entered.future;
      Future<Object?>? replacement;
      if (transition == 'revoke') {
        replacement = f.kernel._revoke(b(1), b(4), cap);
      } else if (transition == 'rebuild') {
        SessionManager(db);
      } else if (transition == 'same-account') {
        replacement = manager.saveUserSession(
          f.userId,
          password: 'test-password',
        );
      } else {
        final other = await manager.authService.register(
          username: 'other-user',
          email: 'other@example.test',
          password: 'test-password',
        );
        replacement = manager.saveUserSession(
          other.id,
          password: 'test-password',
        );
      }
      preferences.release.complete();
      expect(await pending, isNot(TrustGrantStatus.published));
      await replacement;
      if (transition == 'ABA') {
        await manager.login('target-account', 'test-password');
      }
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        hasLength(1),
      );
      if (transition == 'revoke' || transition == 'rebuild') {
        expect(await manager.getCurrentUserId(), isNull);
      } else {
        expect(await manager.getCurrentUserId(), f.userId);
        expect(
          manager.authenticationSource,
          SessionAuthenticationSource.password,
        );
      }
    });
  }

  test(
    'notification retry revoked during collection performs zero later writes',
    () async {
      await db.close();
      final hold = _CollectionHold();
      db = AppDatabase.test(NativeDatabase.memory().interceptWith(hold));
      final preferences = _FaultPreferences('unused');
      SharedPreferencesStorePlatform.instance = preferences;
      final manager = SessionManager(db);
      final f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      MacOSFlutterLocalNotificationsPlugin.registerWith();
      const channel = MethodChannel(
        'dexterous.com/flutter/local_notifications',
      );
      var pluginWrites = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'initialize' ||
                call.method == 'requestPermissions') {
              return true;
            }
            if (call.method == 'pendingNotificationRequests') {
              return <Map<String, Object?>>[];
            }
            if (call.method == 'cancelAll' || call.method == 'zonedSchedule') {
              pluginWrites++;
              return null;
            }
            throw MissingPluginException(call.method);
          });
      try {
        await NotificationService.init();
        expect(
          await manager.acceptTrustLoginGrant(
            attempt: f.attempt,
            coseSign1: f.grant,
          ),
          TrustGrantStatus.published,
        );
        final cap = await _reauth(db, f);
        final action = manager.sessionNotificationAction!;
        final beforePlugin = pluginWrites, beforePrefs = preferences.writes;
        hold.armed = true;
        final retry = action.run().then<Object?>(
          (value) => value,
          onError: (Object error) => error,
        );
        await hold.entered.future;
        expect(await f.kernel._revoke(b(1), b(4), cap), isTrue);
        hold.release.complete();
        expect(await retry, isA<ExpiredNotificationAction>());
        expect(pluginWrites, beforePlugin);
        expect(preferences.writes, beforePrefs);
      } finally {
        if (!hold.release.isCompleted) hold.release.complete();
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      }
    },
  );

  for (final mode in ['false', 'throw']) {
    test(
      'failed publication $mode removal residual prefs never authorizes retry',
      () async {
        final now = CommitAdmissionClock.mutable(
          wallMilliseconds: 1001,
          monotonicMilliseconds: 1001,
        );
        final preferences = _FaultPreferences(mode);
        SharedPreferencesStorePlatform.instance = preferences;
        final manager = SessionManager(db);
        final f = await _Fixture.create(db, backend, clock: now);
        manager._trust = f.kernel;
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        MacOSFlutterLocalNotificationsPlugin.registerWith();
        const channel = MethodChannel(
          'dexterous.com/flutter/local_notifications',
        );
        var pluginWrites = 0;
        var prematureAction = false;
        var firstPluginWrite = true;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              if (call.method == 'initialize' ||
                  call.method == 'requestPermissions') {
                return true;
              }
              if (call.method == 'pendingNotificationRequests') {
                return <Map<String, Object?>>[];
              }
              if (call.method == 'cancelAll' ||
                  call.method == 'zonedSchedule') {
                pluginWrites++;
                if (firstPluginWrite) {
                  firstPluginWrite = false;
                  prematureAction = manager.sessionNotificationAction != null;
                }
                now.wallMilliseconds = 61000;
                return null;
              }
              throw MissingPluginException(call.method);
            });
        try {
          await NotificationService.init();
          expect(
            await manager.acceptTrustLoginGrant(
              attempt: f.attempt,
              coseSign1: f.grant,
            ),
            TrustGrantStatus.storageFailure,
          );
          expect(await manager.getCurrentUserId(), isNull);
          expect(preferences.failedRemoves, 1);
          expect(prematureAction, isFalse);
          final action = manager.sessionNotificationAction!;
          final beforePlugin = pluginWrites, beforePrefs = preferences.writes;
          await expectLater(
            action.run(),
            throwsA(isA<ExpiredNotificationAction>()),
          );
          expect(pluginWrites, beforePlugin);
          expect(preferences.writes, beforePrefs);
          // Clock rollback and same-account independent password auth cannot revive it.
          now.wallMilliseconds = 1001;
          await manager.login('target-account', 'test-password');
          final afterLoginPlugin = pluginWrites,
              afterLoginPrefs = preferences.writes;
          await expectLater(
            action.run(),
            throwsA(isA<ExpiredNotificationAction>()),
          );
          expect(pluginWrites, afterLoginPlugin);
          expect(preferences.writes, afterLoginPrefs);
          expect(await manager.getCurrentUserId(), f.userId);
          expect(
            manager.authenticationSource,
            SessionAuthenticationSource.password,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        }
      },
    );
  }
}

Future<_LocalTrustReauth> _reauth(AppDatabase db, _Fixture f) async {
  final u = (await db.getUserById(f.userId))!;
  return _LocalTrustReauth(
    u.id,
    u.passwordHash,
    SessionNotificationAction.generationChanges.value,
    TrustLifecycle.accountGeneration(u.id),
    TrustLifecycle.restoreGeneration,
    31000,
  );
}

Future<String> _databaseState(AppDatabase db) async {
  final tables = await db
      .customSelect(
        "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name",
      )
      .get();
  final state = <String, Object?>{};
  for (final row in tables) {
    final name = row.read<String>('name');
    state[name] = [
      for (final r in await db.customSelect('SELECT * FROM "$name"').get())
        r.data,
    ];
  }
  return jsonEncode(
    state,
    toEncodable: (v) => v is Uint8List
        ? base64Url.encode(v)
        : throw StateError('unsupported $v'),
  );
}

class _CommitHold extends QueryInterceptor {
  bool armed = false;
  final entered = Completer<void>(), release = Completer<void>();
  int realSends = 0;
  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    if (armed) {
      armed = false;
      entered.complete();
      await release.future;
      realSends++;
    }
    await inner.send();
  }
}

class _CollectionHold extends QueryInterceptor {
  bool armed = false;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (armed && statement.contains('asset_base')) {
      armed = false;
      entered.complete();
      await release.future;
    }
    return rows;
  }
}

class _HeldPreferences extends InMemorySharedPreferencesStore {
  _HeldPreferences() : super.withData({});
  bool armed = false;
  final entered = Completer<void>(), release = Completer<void>();
  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final result = await super.setValue(valueType, key, value);
    if (armed && key == 'flutter.current_user_id') {
      armed = false;
      entered.complete();
      await release.future;
    }
    return result;
  }
}

class _FaultPreferences extends InMemorySharedPreferencesStore {
  _FaultPreferences(this.mode) : super.withData({});
  final String mode;
  int failedRemoves = 0, writes = 0;
  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    writes++;
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) async {
    writes++;
    if (key == 'flutter.current_user_id') {
      failedRemoves++;
      if (mode == 'throw') throw StateError('synthetic removal error');
      return false;
    }
    return super.remove(key);
  }
}
