// ignore_for_file: unnecessary_library_name, unnecessary_import, library_private_types_in_public_api
library omnipass_session;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/auth_service.dart';
import 'package:omnipass/services/asset_service.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:omnipass/services/reminder_service.dart';
import 'package:omnipass/services/session_notification_action.dart';
import 'package:omnipass/services/trust_lifecycle.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/trust_signature_profile.dart';
import 'package:omnipass/services/database_context.dart';
import 'support/auth_secure_storage_backend.dart';
part '../lib/services/session_manager_impl.dart';
part '../lib/services/trust_kernel.dart';
part 'support/private_session_notifications.dart';

Uint8List b(int n) => Uint8List.fromList(List.filled(32, n));
String hex(List<int> bytes) =>
    bytes.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _ObservedSecrets backend;
  late _ObservedPreferences store;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = _ObservedPreferences();
    SharedPreferencesStorePlatform.instance = store;
    backend = _ObservedSecrets();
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
  for (final mode in [
    'session',
    'restore',
    'account',
    'issuer',
    'wall-max',
    'mono-max',
    'wall-rollback',
    'mono-rollback',
    'valid',
  ]) {
    test(
      'T01 actual native parent lock $mode leaves no consumed DB on veto',
      () async {
        await db.close();
        final hold = _CommitHold();
        db = AppDatabase.test(NativeDatabase.memory().interceptWith(hold));
        final time = CommitAdmissionClock.mutable(
          wallMilliseconds: 1001,
          monotonicMilliseconds: 1001,
        );
        final f = await _Fixture.create(db, backend, clock: time);
        final before = await everything(db);
        final entered = Completer<void>(), release = Completer<void>();
        hold.armed = true;
        holdQueue = (inner) async {
          final child = inner.beginTransaction();
          await child.ensureOpen(db);
          final sent = inner.send().then<Object?>(
            (_) => null,
            onError: (Object e) => e,
          );
          entered.complete();
          await release.future;
          await child.rollback();
          final result = await sent;
          if (result != null) throw result;
        };
        final pending = f.kernel._consume(f.attempt, f.grant);
        await entered.future.timeout(const Duration(seconds: 5));
        switch (mode) {
          case 'session':
            SessionManager(db);
          case 'restore':
            await TrustLifecycle.beginRestore();
          case 'account':
            TrustLifecycle.accountEpoch(f.userId).invalidate();
          case 'issuer':
            _TrustKernel._issuerEpoch(b(1), b(4)).invalidate();
          case 'wall-max':
            time.wallMilliseconds = 61000;
          case 'mono-max':
            time.monotonicMilliseconds = 61000;
          case 'wall-rollback':
            time.wallMilliseconds = 1000;
          case 'mono-rollback':
            time.monotonicMilliseconds = 1000;
          case 'valid':
            time.wallMilliseconds = time.monotonicMilliseconds = 60999;
        }
        release.complete();
        final result = await pending;
        holdQueue = null;
        expect(hold.realSends, 1);
        if (mode == 'valid') {
          expect(result.status, TrustGrantStatus.consumed);
          expect(
            await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
            hasLength(1),
          );
        } else {
          expect(
            result.status,
            mode.contains('wall') || mode.contains('mono')
                ? TrustGrantStatus.expired
                : TrustGrantStatus.staleAttempt,
          );
          expect(await everything(db), before);
          expect(
            backend.values[f.kernel._anchorKey(b(1), b(5))],
            contains('prepared'),
          );
          final fresh = MockSecureStorageBackend()
            ..values.addAll(backend.values);
          SecureStorageService.setBackendForTesting(fresh);
          _TrustKernel._unsafeOwners.clear();
          expect(
            (await f.kernel._consume(f.attempt, f.grant)).status,
            isNot(TrustGrantStatus.consumed),
          );
          expect(await everything(db), before);
        }
      },
    );
  }

  for (final outer in ['veto', 'body-throw', 'commit']) {
    test(
      'T02 nested grant rejects before any cross-store effect outer=$outer',
      () async {
        final manager = SessionManager(db),
            f = await _Fixture.create(db, backend);
        manager._trust = f.kernel;
        final before = await everything(db), secrets = Map.of(backend.values);
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        final metadata = Map.fromEntries(
          prefs.getKeys().map((k) => MapEntry(k, prefs.get(k))),
        );
        final epoch = CommitAdmissionEpoch();
        var reached = false;
        Object? error;
        TrustGrantStatus? observed;
        final secureCalls = backend.calls, prefsWrites = store.writes;
        try {
          await db.transaction(() async {
            await db.requireCommitAdmission(
              CommitAdmissionGuard(
                leases: [epoch.capture(epoch.value)],
                ranges: [],
                invalidLease: StateError('outer-veto'),
                invalidTime: StateError('unused'),
              ),
            );
            final status = await manager.acceptTrustLoginGrant(
              attempt: f.attempt,
              coseSign1: f.grant,
            );
            observed = status;
            reached = true;
            expect(backend.calls, secureCalls);
            expect(store.writes, prefsWrites);
            expect(await everything(db), before);
            expect(backend.values, secrets);
            expect(await manager.getCurrentUserId(), isNull);
            expect(await manager.getCurrentUser(), isNull);
            expect(manager.authenticationSource, isNull);
            await prefs.reload();
            expect(
              Map.fromEntries(
                prefs.getKeys().map((k) => MapEntry(k, prefs.get(k))),
              ),
              metadata,
            );
            if (outer == 'veto') epoch.invalidate();
            if (outer == 'body-throw') {
              throw StateError('explicit-outer-rollback');
            }
          });
        } catch (e) {
          error = e;
        }
        expect(observed?.name, 'unsupportedTransaction');
        expect(reached, isTrue);
        if (outer == 'commit') {
          expect(error, isNull);
        } else {
          expect(error, isStateError);
        }
        expect(await everything(db), before);
        expect(backend.values, secrets);
        expect(await manager.getCurrentUserId(), isNull);
        expect(await manager.getCurrentUser(), isNull);
        await prefs.reload();
        expect(
          Map.fromEntries(
            prefs.getKeys().map((k) => MapEntry(k, prefs.get(k))),
          ),
          metadata,
        );
      },
    );
  }
  for (final order in ['a10-first', 'trust-first']) {
    test(
      'T03 mixed A10 nested grant rejection $order final expiry veto publishes nothing',
      () async {
        final manager = SessionManager(db),
            f = await _Fixture.create(db, backend);
        manager._trust = f.kernel;
        final time = CommitAdmissionClock.mutable(
          wallMilliseconds: DateTime(
            2030,
            1,
            1,
            23,
            59,
            59,
          ).millisecondsSinceEpoch,
        );
        final service = AssetService(
          db,
          currentUserId: () async => f.userId,
          reconciliationClock: time,
        );
        final parent = await service.createPointsAsset(
          platformId: 1,
          name: 'mixed-A10',
          initialPoints: 100,
        );
        final item = await service.addItem(
          assetId: parent,
          itemType: 'points',
          unit: '分',
          name: 'zero',
          current: 0,
          expiresAt: DateTime(2030, 1, 1),
        );
        final plan = PointsReconciliationPlan(
          operationId: 'mixed',
          preview: (await service.previewPointsReconciliation(parent))!,
          changes: [PointsReconciliationChange(itemId: item, current: 70)],
        );
        final before = await everything(db), secrets = Map.of(backend.values);
        var reaches = 0;
        Future<void> a10() async {
          expect(
            await service.applyPointsReconciliation(plan, confirmed: true),
            PointsReconciliationStatus.unsupportedTransaction,
          );
          reaches++;
        }

        Future<void> trust() async {
          expect(
            (await manager.acceptTrustLoginGrant(
              attempt: f.attempt,
              coseSign1: f.grant,
            )).name,
            'unsupportedTransaction',
          );
          reaches++;
          expect(backend.values, secrets);
        }

        // Both A10 and trust reject an outer transaction before any side
        // effect; the outer block itself commits because nothing was fenced.
        await db.transaction(() async {
          if (order == 'a10-first') {
            await a10();
            await trust();
          } else {
            await trust();
            await a10();
          }
          time.wallMilliseconds = DateTime(2030, 1, 2).millisecondsSinceEpoch;
        });
        expect(reaches, 2);
        expect(await everything(db), before);
        expect(backend.values, secrets);
        expect(await manager.getCurrentUserId(), isNull);
        expect(await manager.getCurrentUser(), isNull);
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        expect(prefs.getString('current_user_id'), isNull);
      },
    );
  }
  test(
    'T05 exclusive scope cannot hide an outer grant transaction',
    () async {
      final manager = SessionManager(db),
          f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      final before = await everything(db), secrets = Map.of(backend.values);
      TrustGrantStatus? status;
      await db.transaction(() async {
        await db.exclusively(() async {
          status = await manager.acceptTrustLoginGrant(
            attempt: f.attempt,
            coseSign1: f.grant,
          );
        });
      });
      expect(status?.name, 'unsupportedTransaction');
      expect(await everything(db), before);
      expect(backend.values, secrets);
      expect(await manager.getCurrentUserId(), isNull);
    },
    timeout: const Timeout(Duration(seconds: 5)),
  );
  test(
    'T04 successful top-level grant has durable receipt before public identity',
    () async {
      final manager = SessionManager(db),
          f = await _Fixture.create(db, backend);
      manager._trust = f.kernel;
      expect(
        await manager.acceptTrustLoginGrant(
          attempt: f.attempt,
          coseSign1: f.grant,
        ),
        TrustGrantStatus.published,
      );
      expect(
        await db.customSelect('SELECT * FROM trust_grant_receipts').get(),
        hasLength(1),
      );
      expect(await manager.getCurrentUserId(), f.userId);
      expect((await manager.getCurrentUser())?.id, f.userId);
      expect(
        backend.values[f.kernel._anchorKey(b(1), b(5))],
        contains('committed'),
      );
    },
  );
}

Future<void> Function(TransactionExecutor)? holdQueue;
Future<String> everything(AppDatabase db) async {
  final rows = <String, Object?>{};
  for (final t in db.allTables) {
    rows[t.actualTableName] =
        (await db
                .customSelect(
                  'SELECT * FROM "${t.actualTableName}" ORDER BY rowid',
                )
                .get())
            .map((r) => r.data)
            .toList();
  }
  rows['sqlite_sequence'] =
      (await db
              .customSelect('SELECT * FROM sqlite_sequence ORDER BY name')
              .get())
          .map((r) => r.data)
          .toList();
  return jsonEncode(
    rows,
    toEncodable: (o) => o is Uint8List ? o.toList() : o.toString(),
  );
}

Future<void> reseal(
  _Fixture f,
  AppDatabase db,
  MockSecureStorageBackend backend,
) async {
  final digest = await (await f.kernel._snapshot(b(1))).digest();
  await db.customStatement('UPDATE trust_owners SET state_digest=?', [digest]);
  backend.values[f.kernel._anchorKey(b(1), b(5))] = f.kernel._anchor(
    b(1),
    b(5),
    1,
    digest,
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
      realSends++;
      if (holdQueue != null) {
        await holdQueue!(inner);
        return;
      }
      entered.complete();
      await release.future;
    }
    await inner.send();
  }
}

class _ObservedPreferences extends InMemorySharedPreferencesStore {
  _ObservedPreferences() : super.withData({});
  int writes = 0;
  @override
  Future<bool> remove(String key) {
    writes++;
    return super.remove(key);
  }

  @override
  Future<bool> setValue(String type, String key, Object value) {
    writes++;
    return super.setValue(type, key, value);
  }
}

class _ObservedSecrets extends MockSecureStorageBackend {
  int calls = 0;
  @override
  Future<String?> read(String key) {
    calls++;
    return super.read(key);
  }

  @override
  Future<void> write(String key, String value) {
    calls++;
    return super.write(key, value);
  }

  @override
  Future<void> delete(String key) {
    calls++;
    return super.delete(key);
  }
}

class _Fixture {
  _Fixture(
    this.kernel,
    this.attempt,
    this.grant,
    this.approver,
    this.challenge,
    this.userId,
  );
  final _TrustKernel kernel;
  final PendingTrustLogin attempt;
  Uint8List grant;
  final SimpleKeyPair approver;
  final List<Object> challenge;
  final String userId;
  static Future<_Fixture> create(
    AppDatabase db,
    MockSecureStorageBackend backend, {
    int? wall,
    int? mono,
    CommitAdmissionClock? clock,
  }) async {
    final ed = Ed25519();
    final root = await ed.newKeyPairFromSeed(b(101));
    final target = await ed.newKeyPairFromSeed(b(102));
    final approver = await ed.newKeyPairFromSeed(b(103));
    final rootPub = Uint8List.fromList((await root.extractPublicKey()).bytes),
        targetPub = Uint8List.fromList((await target.extractPublicKey()).bytes),
        approverPub = Uint8List.fromList(
          (await approver.extractPublicKey()).bytes,
        );
    final user = await AuthService(db).register(
      username: 'target-account',
      email: 'target@example.test',
      password: 'test-password',
    );
    final rootRef = 'trust:v2/${hex(b(5))}/owner/${hex(b(1))}/root/1';
    final targetRef = 'trust:v2/${hex(b(5))}/owner/${hex(b(1))}/target/1';
    backend.values[rootRef] = base64Url.encode(b(101));
    backend.values[targetRef] = base64Url.encode(b(102));
    final targetCert = await signed([
      2,
      1,
      b(1),
      b(2),
      1,
      b(3),
      b(3),
      b(3),
      1,
      1,
      1,
      targetPub,
      1,
      b(41),
      [1],
      Uint8List(0),
      b(42),
    ], root);
    final approverCert = await signed([
      2,
      1,
      b(1),
      b(2),
      1,
      b(3),
      b(3),
      b(4),
      2,
      1,
      1,
      approverPub,
      1,
      b(43),
      [2],
      b(44),
      b(42),
    ], root);
    final challenge = <Object>[
      2,
      2,
      b(1),
      b(2),
      1,
      1,
      b(3),
      1,
      b(4),
      1,
      b(9),
      b(10),
      1000,
      61000,
      b(11),
      b(12),
      b(13),
      2,
    ];
    final request = await signed(challenge, target);
    final requestDigest = Uint8List.fromList(
      (await Sha256().hash(request)).bytes,
    );
    await db.customStatement(
      "INSERT INTO trust_account_fences VALUES (?,1,'active',NULL)",
      [user.id],
    );
    await db.customStatement(
      "INSERT INTO trust_owners VALUES (?,?,?,?,?,1,1,1,?,'active',?,?,?)",
      [b(1), user.id, b(2), rootPub, b(3), b(0), b(5), rootRef, targetRef],
    );
    for (final d in [
      [b(3), 1, targetPub, targetCert],
      [b(4), 2, approverPub, approverCert],
    ]) {
      await db.customStatement(
        "INSERT INTO trust_devices VALUES (?,?,?,1,1,?,?,?,'active')",
        [
          b(1),
          d[0],
          d[1],
          d[2],
          d[3],
          Uint8List.fromList((await Sha256().hash(d[3] as Uint8List)).bytes),
        ],
      );
    }
    await db.customStatement(
      "INSERT INTO trust_login_challenges VALUES (?,?,?,?,?,?,1,1,1,?,?,?,?,?,'pending')",
      [
        b(1),
        b(9),
        b(4),
        b(10),
        request,
        requestDigest,
        b(11),
        b(12),
        b(13),
        1000,
        61000,
      ],
    );
    final kernel = _TrustKernel(
      db,
      installationMarker: b(5),
      clock:
          clock ??
          CommitAdmissionClock.mutable(
            wallMilliseconds: wall ?? 1001,
            monotonicMilliseconds: mono ?? 1001,
          ),
      bootId: b(11),
    );
    final snapshot = await kernel._snapshot(b(1));
    final digest = await snapshot.digest();
    await db.customStatement('UPDATE trust_owners SET state_digest=?', [
      digest,
    ]);
    backend.values[kernel._anchorKey(b(1), b(5))] = kernel._anchor(
      b(1),
      b(5),
      1,
      digest,
    );
    final attempt = PendingTrustLogin._(
      kernel,
      b(1),
      b(9),
      b(11),
      b(12),
      b(13),
      SessionNotificationAction.generationChanges.value,
      61000,
      1000,
    );
    final grant = await signed([
      2,
      3,
      b(1),
      b(2),
      1,
      1,
      b(3),
      b(4),
      1,
      1,
      1,
      b(9),
      b(10),
      requestDigest,
      b(15),
      1000,
      61000,
      b(11),
      b(12),
      b(13),
      2,
    ], approver);
    return _Fixture(kernel, attempt, grant, approver, challenge, user.id);
  }
}

Future<Uint8List> signed(List<Object> fields, SimpleKeyPair key) async {
  final payload = TrustSignatureProfile.encode(fields),
      protected = Uint8List.fromList([0xa1, 1, 0x32]);
  final signature = await Ed25519().sign(
    TrustSignatureProfile.encode([
      'Signature1',
      protected,
      Uint8List.fromList(utf8.encode('OmniPass.Trust.v2')),
      payload,
    ]),
    keyPair: key,
  );
  return TrustSignatureProfile.encode([
    protected,
    <Object, Object>{},
    payload,
    Uint8List.fromList(signature.bytes),
  ]);
}
