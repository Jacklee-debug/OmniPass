// ignore_for_file: use_string_in_part_of_directives
part of omnipass_session;

// Exact column/row order frozen in STATE-DIGEST-PROFILE.md before coding.
const _trustColumns = <String, List<String>>{
  'trust_account_fences': [
    'local_user_id',
    'auth_generation',
    'status',
    'mutation_id',
  ],
  'trust_owners': [
    'owner_id',
    'local_user_id',
    'authority_id',
    'root_public_key',
    'target_device_id',
    'authority_epoch',
    'revocation_epoch',
    'commit_seq',
    'status',
    'install_id',
    'root_key_ref',
    'target_key_ref',
  ],
  'trust_devices': [
    'owner_id',
    'device_id',
    'role',
    'device_generation',
    'key_generation',
    'signing_public_key',
    'certificate_bytes',
    'certificate_digest',
    'state',
  ],
  'trust_login_challenges': [
    'owner_id',
    'challenge_id',
    'approver_device_id',
    'nonce',
    'request_bytes',
    'request_digest',
    'authority_epoch',
    'revocation_epoch',
    'auth_generation',
    'boot_id',
    'attempt_fence',
    'channel_binding',
    'issued_at',
    'expires_at',
    'state',
  ],
  'trust_grant_receipts': [
    'owner_id',
    'grant_id',
    'challenge_id',
    'issuer_device_id',
    'issuer_device_generation',
    'issuer_key_generation',
    'grant_digest',
    'scope_digest',
    'authority_epoch',
    'revocation_epoch',
    'auth_generation',
    'consumed_at',
  ],
  'trust_tombstones': [
    'namespace_kind',
    'owner_id',
    'object_id',
    'retired_generation',
    'authority_epoch',
    'revocation_epoch',
    'reason',
  ],
};
const _trustOrders = [
  'local_user_id',
  'owner_id',
  'owner_id,device_id',
  'owner_id,challenge_id',
  'owner_id,grant_id',
  'namespace_kind,owner_id,object_id,retired_generation',
];

enum TrustGrantStatus {
  consumed,
  published,
  alreadyConsumed,
  conflict,
  expired,
  staleAttempt,
  revoked,
  wrongScope,
  invalidSignature,
  secureStateUnknown,
  storageFailure,
  unsupportedTransaction,
}

/// Opaque boot-local attempt. No production constructor or channel producer is
/// available until first-contact authentication and install markers are audited.
class PendingTrustLogin {
  PendingTrustLogin._(
    this._kernel,
    this._owner,
    this._challenge,
    this._boot,
    this._fence,
    this._binding,
    this._generation,
    this._deadline,
    this._started,
  );
  final _TrustKernel _kernel;
  final Uint8List _owner, _challenge, _boot, _fence, _binding;
  final int _generation, _deadline, _started;
}

class _TrustConsumption {
  _TrustConsumption(this.status, [this.proof]);
  final TrustGrantStatus status;
  final _ConsumedGrant? proof;
}

class _ConsumedGrant {
  _ConsumedGrant(
    this.kernel,
    this.attempt,
    this.userId,
    this.issuer,
    this.grantId,
    this.digest,
    this.restoreGeneration,
    this.accountGeneration,
    this.issuerGeneration,
    this.issuedAt,
    this.expiresAt,
  );
  final _TrustKernel kernel;
  final PendingTrustLogin attempt;
  final String userId;
  final Uint8List issuer, grantId, digest;
  final int restoreGeneration, accountGeneration, issuerGeneration;
  final int issuedAt, expiresAt;
  bool used = false;
}

class _LocalTrustReauth {
  _LocalTrustReauth(
    this.userId,
    this.passwordHash,
    this.generation,
    this.accountGeneration,
    this.restoreGeneration,
    this.expires,
  );
  final String userId, passwordHash;
  final int generation, accountGeneration, restoreGeneration, expires;
  bool used = false;
}

class _TrustRejected implements Exception {
  _TrustRejected(this.status);
  final TrustGrantStatus status;
}

bool _trustEqual(Object? a, Object? b) {
  if (a is List<int> && b is List<int>) {
    if (a.length != b.length) return false;
    var d = 0;
    for (var i = 0; i < a.length; i++) {
      d |= a[i] ^ b[i];
    }
    return d == 0;
  }
  return a == b;
}

Uint8List _trustRandom() =>
    Uint8List.fromList(List.generate(32, (_) => Random.secure().nextInt(256)));
Future<Uint8List> _trustHash(List<int> value) async =>
    Uint8List.fromList((await Sha256().hash(value)).bytes);
String _trustHex(List<int> bytes) =>
    bytes.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

class _TrustKernel {
  _TrustKernel(
    this.db, {
    this.installationMarker,
    CommitAdmissionClock? clock,
    Uint8List? bootId,
  }) : _clock = clock ?? CommitAdmissionClock.system,
       _boot = bootId ?? _trustRandom();
  final AppDatabase db;
  final Uint8List? installationMarker;
  final CommitAdmissionClock _clock;
  final Uint8List _boot;
  int _wall() => _clock.wallMilliseconds;
  int _mono() => _clock.monotonicMilliseconds;
  static Future<void> _admission = Future<void>.value();
  static final _unsafeOwners = <String>{};
  static final _issuerEpochs = <String, CommitAdmissionEpoch>{};
  static String _issuerKey(Uint8List owner, Uint8List device) =>
      '${_trustHex(owner)}/${_trustHex(device)}';
  static CommitAdmissionEpoch _issuerEpoch(Uint8List owner, Uint8List device) =>
      _issuerEpochs.putIfAbsent(
        _issuerKey(owner, device),
        CommitAdmissionEpoch.new,
      );
  static int _issuerGeneration(Uint8List owner, Uint8List device) =>
      _issuerEpoch(owner, device).value;
  static Future<T> _admit<T>(Future<T> Function() action) {
    final next = _admission.then((_) => action());
    _admission = next.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return next;
  }

  String _anchorKey(Uint8List owner, Uint8List install) =>
      'trust:v2/${_trustHex(install)}/owner/${_trustHex(owner)}/anchor/1';
  String _anchor(
    Uint8List owner,
    Uint8List install,
    int seq,
    Uint8List digest,
  ) => jsonEncode([
    2,
    _trustHex(install),
    _trustHex(owner),
    seq,
    _trustHex(digest),
    'committed',
  ]);
  void _require(bool condition, TrustGrantStatus status) {
    if (!condition) throw _TrustRejected(status);
  }

  bool _attemptCurrent(PendingTrustLogin a) =>
      identical(a._kernel, this) &&
      _trustEqual(a._boot, _boot) &&
      a._generation == SessionNotificationAction.generationChanges.value;
  Future<void> _keyMatches(
    String ref,
    String purpose,
    Map<String, Object?> owner,
    Uint8List expected,
  ) async {
    final prefix =
        'trust:v2/${_trustHex(owner['install_id'] as Uint8List)}/owner/${_trustHex(owner['owner_id'] as Uint8List)}/$purpose/';
    _require(
      ref.startsWith(prefix) &&
          RegExp(r'^[1-9][0-9]{0,15}$').hasMatch(ref.substring(prefix.length)),
      TrustGrantStatus.secureStateUnknown,
    );
    final encoded = await SecureStorageService.readStrict(ref);
    _require(encoded != null, TrustGrantStatus.secureStateUnknown);
    final seed = base64Url.decode(encoded!);
    _require(seed.length == 32, TrustGrantStatus.secureStateUnknown);
    final key = await Ed25519().newKeyPairFromSeed(seed);
    _require(
      _trustEqual((await key.extractPublicKey()).bytes, expected),
      TrustGrantStatus.secureStateUnknown,
    );
  }

  Future<_TrustConsumption> _consume(
    PendingTrustLogin attempt,
    Uint8List bytes,
  ) {
    // A nested completion is only RELEASE, not a durable COMMIT. Reject all
    // scoped engines, including exclusively() which can hide an outer
    // transaction, before queueing or touching secure anchors, SQL or identity.
    // ignore: invalid_use_of_internal_member
    if (!identical(db.resolvedEngine, db)) {
      return Future.value(
        _TrustConsumption(TrustGrantStatus.unsupportedTransaction),
      );
    }
    // Bounded defensive copy before queueing, not after caller-controlled awaits.
    if (bytes.length > TrustSignatureProfile.maxEnvelope) {
      return Future.value(_TrustConsumption(TrustGrantStatus.invalidSignature));
    }
    final envelope = Uint8List.fromList(bytes);
    // Bind the issuer fence at operation admission, not when queued work starts.
    // Otherwise a revoke queued behind this consume can rebaseline its proof.
    late List<Object> g;
    late int issuerGeneration;
    try {
      g = TrustSignatureProfile.payload(envelope, kind: 3);
      issuerGeneration = _issuerGeneration(attempt._owner, g[7] as Uint8List);
    } on FormatException {
      return Future.value(_TrustConsumption(TrustGrantStatus.invalidSignature));
    }
    return _admit(() async {
      var prepared = false;
      try {
        _require(
          _attemptCurrent(attempt) &&
              issuerGeneration ==
                  _issuerGeneration(attempt._owner, g[7] as Uint8List),
          TrustGrantStatus.staleAttempt,
        );
        _require(
          installationMarker != null &&
              !_unsafeOwners.contains(_trustHex(attempt._owner)),
          TrustGrantStatus.secureStateUnknown,
        );
        final grantDigest = await _trustHash(envelope);
        _require(
          _trustEqual(g[2], attempt._owner) &&
              _trustEqual(g[11], attempt._challenge),
          TrustGrantStatus.wrongScope,
        );
        late _ConsumedGrant proof;
        late String anchorKey, committed;
        await db.transaction(() async {
          final snapshot = await _snapshot(attempt._owner);
          final o = snapshot.rows[1].single;
          final fence = snapshot.rows[0].single;
          final user = o['local_user_id'] as String;
          final restoreGen = TrustLifecycle.restoreGeneration,
              accountGen = TrustLifecycle.accountGeneration(user);
          bool current() =>
              _attemptCurrent(attempt) &&
              restoreGen == TrustLifecycle.restoreGeneration &&
              accountGen == TrustLifecycle.accountGeneration(user) &&
              issuerGeneration ==
                  _issuerGeneration(attempt._owner, g[7] as Uint8List);
          _require(
            o['status'] == 'active' && fence['status'] == 'active',
            TrustGrantStatus.revoked,
          );
          _require(
            _trustEqual(o['install_id'], installationMarker),
            TrustGrantStatus.secureStateUnknown,
          );
          _require(
            await SecureStorageService.readStrict(
                      TrustLifecycle.restoreDenyKey,
                    ) ==
                    null &&
                await SecureStorageService.readStrict(
                      TrustLifecycle.accountDenyKey(user),
                    ) ==
                    null,
            TrustGrantStatus.secureStateUnknown,
          );
          _require(
            await db.getUserById(user) != null &&
                await SecureStorageService.read('registration_pending:$user') ==
                    null,
            TrustGrantStatus.revoked,
          );
          final oldDigest = await snapshot.digest(),
              seq = o['commit_seq'] as int;
          final stored =
              (await db
                      .customSelect(
                        'SELECT state_digest FROM trust_owners WHERE owner_id=?',
                        variables: [Variable.withBlob(attempt._owner)],
                      )
                      .getSingle())
                  .data['state_digest'];
          anchorKey = _anchorKey(attempt._owner, installationMarker!);
          _require(
            _trustEqual(stored, oldDigest) &&
                await SecureStorageService.readStrict(anchorKey) ==
                    _anchor(
                      attempt._owner,
                      installationMarker!,
                      seq,
                      oldDigest,
                    ),
            TrustGrantStatus.secureStateUnknown,
          );
          final existing = snapshot.rows[4].where(
            (r) =>
                _trustEqual(r['grant_id'], g[14]) ||
                _trustEqual(r['challenge_id'], g[11]),
          );
          if (existing.isNotEmpty) {
            throw _TrustRejected(
              _trustEqual(existing.first['grant_digest'], grantDigest)
                  ? TrustGrantStatus.alreadyConsumed
                  : TrustGrantStatus.conflict,
            );
          }
          final challenges = snapshot.rows[3].where(
            (r) => _trustEqual(r['challenge_id'], g[11]),
          );
          _require(challenges.length == 1, TrustGrantStatus.wrongScope);
          final c = challenges.single;
          _require(c['state'] == 'pending', TrustGrantStatus.alreadyConsumed);
          final now = _wall(), mono = _mono();
          _require(
            now >= (c['issued_at'] as int) &&
                now < (c['expires_at'] as int) &&
                mono >= attempt._started &&
                mono < attempt._deadline,
            TrustGrantStatus.expired,
          );
          final devices = snapshot.rows[2];
          final approvers = devices.where(
            (d) =>
                _trustEqual(d['device_id'], g[7]) &&
                d['role'] == 2 &&
                d['state'] == 'active',
          );
          final targets = devices.where(
            (d) =>
                _trustEqual(d['device_id'], o['target_device_id']) &&
                d['role'] == 1 &&
                d['state'] == 'active',
          );
          _require(
            approvers.length == 1 && targets.length == 1,
            TrustGrantStatus.revoked,
          );
          final issuer = approvers.single, target = targets.single;
          for (final d in [issuer, target]) {
            final cert = d['certificate_bytes'] as Uint8List;
            _require(
              _trustEqual(await _trustHash(cert), d['certificate_digest']) &&
                  await TrustSignatureProfile.verify(
                    cert,
                    kind: 1,
                    publicKey: o['root_public_key'] as Uint8List,
                  ),
              TrustGrantStatus.invalidSignature,
            );
            final p = TrustSignatureProfile.payload(cert, kind: 1);
            for (final pair in <List<Object?>>[
              [p[2], o['owner_id']],
              [p[3], o['authority_id']],
              [p[4], o['authority_epoch']],
              [p[5], o['target_device_id']],
              [p[6], o['target_device_id']],
              [p[7], d['device_id']],
              [p[8], d['role']],
              [p[9], d['device_generation']],
              [p[10], d['key_generation']],
              [p[11], d['signing_public_key']],
            ]) {
              _require(
                _trustEqual(pair[0], pair[1]),
                TrustGrantStatus.wrongScope,
              );
            }
          }
          _require(
            !_trustEqual(
                  issuer['signing_public_key'],
                  target['signing_public_key'],
                ) &&
                !_trustEqual(
                  issuer['signing_public_key'],
                  o['root_public_key'],
                ) &&
                !_trustEqual(
                  target['signing_public_key'],
                  o['root_public_key'],
                ),
            TrustGrantStatus.wrongScope,
          );
          final request = c['request_bytes'] as Uint8List;
          _require(
            _trustEqual(await _trustHash(request), c['request_digest']) &&
                await TrustSignatureProfile.verify(
                  request,
                  kind: 2,
                  publicKey: target['signing_public_key'] as Uint8List,
                ),
            TrustGrantStatus.invalidSignature,
          );
          final q = TrustSignatureProfile.payload(request, kind: 2);
          final scope = <List<Object?>>[
            [g[2], o['owner_id']],
            [g[3], o['authority_id']],
            [g[4], o['authority_epoch']],
            [g[5], o['revocation_epoch']],
            [g[6], o['target_device_id']],
            [g[7], c['approver_device_id']],
            [g[8], issuer['device_generation']],
            [g[9], issuer['key_generation']],
            [g[10], fence['auth_generation']],
            [g[11], c['challenge_id']],
            [g[12], c['nonce']],
            [g[13], c['request_digest']],
            [g[15], c['issued_at']],
            [g[16], c['expires_at']],
            [g[17], c['boot_id']],
            [g[18], c['attempt_fence']],
            [g[19], c['channel_binding']],
            [q[2], g[2]],
            [q[3], g[3]],
            [q[4], g[4]],
            [q[5], g[5]],
            [q[6], g[6]],
            [q[7], target['key_generation']],
            [q[8], g[7]],
            [q[9], g[10]],
            [q[10], g[11]],
            [q[11], g[12]],
            [q[12], g[15]],
            [q[13], g[16]],
            [q[14], g[17]],
            [q[15], g[18]],
            [q[16], g[19]],
            [c['authority_epoch'], g[4]],
            [c['revocation_epoch'], g[5]],
            [c['auth_generation'], g[10]],
            [g[17], attempt._boot],
            [g[18], attempt._fence],
            [g[19], attempt._binding],
          ];
          for (final pair in scope) {
            _require(
              _trustEqual(pair[0], pair[1]),
              TrustGrantStatus.wrongScope,
            );
          }
          _require(
            await TrustSignatureProfile.verify(
              envelope,
              kind: 3,
              publicKey: issuer['signing_public_key'] as Uint8List,
            ),
            TrustGrantStatus.invalidSignature,
          );
          await _keyMatches(
            o['root_key_ref'] as String,
            'root',
            o,
            o['root_public_key'] as Uint8List,
          );
          await _keyMatches(
            o['target_key_ref'] as String,
            'target',
            o,
            target['signing_public_key'] as Uint8List,
          );
          _require(current(), TrustGrantStatus.staleAttempt);
          _require(seq < 9007199254740991, TrustGrantStatus.secureStateUnknown);
          // Closed scalar guards only: clocks and epochs cannot invoke callbacks
          // which revoke an earlier predicate during native COMMIT admission.
          await db.requireCommitAdmission(
            CommitAdmissionGuard(
              leases: [
                SessionNotificationAction.commitEpoch.capture(
                  attempt._generation,
                ),
                TrustLifecycle.restoreEpoch.capture(restoreGen),
                TrustLifecycle.accountEpoch(user).capture(accountGen),
                _issuerEpoch(
                  attempt._owner,
                  g[7] as Uint8List,
                ).capture(issuerGeneration),
              ],
              ranges: [
                CommitAdmissionRange.wall(
                  _clock,
                  minimum: now,
                  maximum: c['expires_at'] as int,
                ),
                CommitAdmissionRange.monotonic(
                  _clock,
                  minimum: mono,
                  maximum: attempt._deadline,
                ),
              ],
              invalidLease: _TrustRejected(TrustGrantStatus.staleAttempt),
              invalidTime: _TrustRejected(TrustGrantStatus.expired),
            ),
          );
          final receipt = <String, Object?>{
            'owner_id': o['owner_id'],
            'grant_id': g[14],
            'challenge_id': g[11],
            'issuer_device_id': g[7],
            'issuer_device_generation': g[8],
            'issuer_key_generation': g[9],
            'grant_digest': grantDigest,
            'scope_digest': await _trustHash(TrustSignatureProfile.encode(g)),
            'authority_epoch': g[4],
            'revocation_epoch': g[5],
            'auth_generation': g[10],
            'consumed_at': now,
          };
          c['state'] = 'consumed';
          snapshot.rows[4].add(receipt);
          snapshot.rows[4].sort(
            (a, b) => _trustHex(
              a['grant_id'] as Uint8List,
            ).compareTo(_trustHex(b['grant_id'] as Uint8List)),
          );
          o['commit_seq'] = seq + 1;
          final nextDigest = await snapshot.digest(), mutation = _trustRandom();
          committed = _anchor(
            attempt._owner,
            installationMarker!,
            seq + 1,
            nextDigest,
          );
          final pending = jsonEncode([
            2,
            _trustHex(installationMarker!),
            _trustHex(attempt._owner),
            seq,
            _trustHex(oldDigest),
            'prepared',
            _trustHex(mutation),
            seq + 1,
            _trustHex(nextDigest),
          ]);
          prepared = true;
          await SecureStorageService.writeStrict(anchorKey, pending);
          _require(current(), TrustGrantStatus.staleAttempt);
          _require(
            _wall() >= now &&
                _wall() < (c['expires_at'] as int) &&
                _mono() >= mono &&
                _mono() < attempt._deadline,
            TrustGrantStatus.expired,
          );
          final affected = await db.customUpdate(
            "UPDATE trust_login_challenges SET state='consumed' WHERE owner_id=? AND challenge_id=? AND state='pending'",
            variables: [
              Variable.withBlob(attempt._owner),
              Variable.withBlob(attempt._challenge),
            ],
          );
          _require(affected == 1, TrustGrantStatus.alreadyConsumed);
          final columns = receipt.keys.toList();
          await db.customStatement(
            'INSERT INTO trust_grant_receipts (${columns.join(',')}) VALUES (${List.filled(columns.length, '?').join(',')})',
            [for (final col in columns) receipt[col]],
          );
          await db.customStatement(
            'UPDATE trust_owners SET commit_seq=?,state_digest=? WHERE owner_id=?',
            [seq + 1, nextDigest, attempt._owner],
          );
          await db.customStatement(
            "INSERT INTO trust_mutations VALUES (?,?,?,?,?,?,'consume',?)",
            [
              attempt._owner,
              mutation,
              seq,
              seq + 1,
              oldDigest,
              nextDigest,
              grantDigest,
            ],
          );
          _require(current(), TrustGrantStatus.staleAttempt);
          _require(
            _wall() >= now &&
                _wall() < (c['expires_at'] as int) &&
                _mono() >= mono &&
                _mono() < attempt._deadline,
            TrustGrantStatus.expired,
          );
          proof = _ConsumedGrant(
            this,
            attempt,
            user,
            g[7] as Uint8List,
            g[14] as Uint8List,
            grantDigest,
            restoreGen,
            accountGen,
            issuerGeneration,
            g[15] as int,
            g[16] as int,
          );
        });
        // COMMIT is already complete. Any later failure spends the grant and
        // returns no proof; never restore pending or compensate away a receipt.
        await SecureStorageService.writeStrict(anchorKey, committed);
        prepared = false;
        _require(
          _attemptCurrent(attempt) &&
              proof.restoreGeneration == TrustLifecycle.restoreGeneration &&
              proof.accountGeneration ==
                  TrustLifecycle.accountGeneration(proof.userId) &&
              proof.issuerGeneration ==
                  _issuerGeneration(attempt._owner, proof.issuer),
          TrustGrantStatus.staleAttempt,
        );
        return _TrustConsumption(TrustGrantStatus.consumed, proof);
      } on _TrustRejected catch (e) {
        if (prepared) _unsafeOwners.add(_trustHex(attempt._owner));
        return _TrustConsumption(e.status);
      } on FormatException {
        return _TrustConsumption(TrustGrantStatus.invalidSignature);
      } catch (_) {
        _unsafeOwners.add(_trustHex(attempt._owner));
        return _TrustConsumption(TrustGrantStatus.storageFailure);
      }
    });
  }

  Future<bool> _revoke(
    Uint8List ownerId,
    Uint8List deviceId,
    _LocalTrustReauth reauth,
  ) {
    // Consume reauth and fence issuer synchronously before the admission queue.
    if (reauth.used ||
        reauth.generation !=
            SessionNotificationAction.generationChanges.value ||
        _wall() >= reauth.expires) {
      return Future.value(false);
    }
    reauth.used = true;
    final device = Uint8List.fromList(deviceId),
        owner = Uint8List.fromList(ownerId);
    _issuerEpoch(owner, device).invalidate();
    SessionManager._invalidateTrustLease();
    final admittedGeneration =
        SessionNotificationAction.generationChanges.value;
    bool current() =>
        admittedGeneration ==
            SessionNotificationAction.generationChanges.value &&
        reauth.accountGeneration ==
            TrustLifecycle.accountGeneration(reauth.userId) &&
        reauth.restoreGeneration == TrustLifecycle.restoreGeneration &&
        _wall() < reauth.expires;
    return _admit(() async {
      try {
        _require(
          installationMarker != null &&
              !_unsafeOwners.contains(_trustHex(owner)) &&
              current(),
          TrustGrantStatus.secureStateUnknown,
        );
        late String anchorKey, committed;
        await db.transaction(() async {
          final snapshot = await _snapshot(owner);
          final o = snapshot.rows[1].single;
          _require(
            o['local_user_id'] == reauth.userId &&
                o['status'] == 'active' &&
                _trustEqual(o['install_id'], installationMarker),
            TrustGrantStatus.revoked,
          );
          final user = await db.getUserById(reauth.userId);
          _require(
            user != null &&
                user.passwordHash == reauth.passwordHash &&
                snapshot.rows[0].single['status'] == 'active',
            TrustGrantStatus.revoked,
          );
          _require(
            await SecureStorageService.readStrict(
                      TrustLifecycle.restoreDenyKey,
                    ) ==
                    null &&
                await SecureStorageService.readStrict(
                      TrustLifecycle.accountDenyKey(reauth.userId),
                    ) ==
                    null &&
                await SecureStorageService.read(
                      'registration_pending:${reauth.userId}',
                    ) ==
                    null,
            TrustGrantStatus.secureStateUnknown,
          );
          final oldDigest = await snapshot.digest(),
              seq = o['commit_seq'] as int,
              epoch = o['revocation_epoch'] as int;
          _require(
            seq < 9007199254740991 && epoch < 9007199254740991,
            TrustGrantStatus.secureStateUnknown,
          );
          anchorKey = _anchorKey(owner, installationMarker!);
          final stored =
              (await db
                      .customSelect(
                        'SELECT state_digest FROM trust_owners WHERE owner_id=?',
                        variables: [Variable.withBlob(owner)],
                      )
                      .getSingle())
                  .data['state_digest'];
          _require(
            _trustEqual(stored, oldDigest) &&
                await SecureStorageService.readStrict(anchorKey) ==
                    _anchor(owner, installationMarker!, seq, oldDigest),
            TrustGrantStatus.secureStateUnknown,
          );
          final devices = snapshot.rows[2].where(
            (r) =>
                _trustEqual(r['device_id'], device) &&
                r['role'] == 2 &&
                r['state'] == 'active',
          );
          _require(devices.length == 1, TrustGrantStatus.revoked);
          final d = devices.single;
          snapshot.rows[1].single['commit_seq'] = seq + 1;
          snapshot.rows[1].single['revocation_epoch'] = epoch + 1;
          d['state'] = 'revoked';
          for (final c in snapshot.rows[3]) {
            if (c['state'] == 'pending') c['state'] = 'cancelled';
          }
          final tomb = <String, Object?>{
            'namespace_kind': 1,
            'owner_id': owner,
            'object_id': device,
            'retired_generation': d['device_generation'],
            'authority_epoch': o['authority_epoch'],
            'revocation_epoch': epoch + 1,
            'reason': 'revoked',
          };
          snapshot.rows[5].add(tomb);
          snapshot.rows[5].sort(
            (a, b) => _trustHex(
              a['object_id'] as Uint8List,
            ).compareTo(_trustHex(b['object_id'] as Uint8List)),
          );
          final nextDigest = await snapshot.digest(),
              mutation = _trustRandom(),
              payload = await _trustHash(device);
          committed = _anchor(owner, installationMarker!, seq + 1, nextDigest);
          await SecureStorageService.writeStrict(
            anchorKey,
            jsonEncode([
              2,
              _trustHex(installationMarker!),
              _trustHex(owner),
              seq,
              _trustHex(oldDigest),
              'prepared',
              _trustHex(mutation),
              seq + 1,
              _trustHex(nextDigest),
            ]),
          );
          _require(current(), TrustGrantStatus.staleAttempt);
          await db.customStatement(
            "UPDATE trust_devices SET state='revoked' WHERE owner_id=? AND device_id=?",
            [owner, device],
          );
          await db.customStatement(
            "UPDATE trust_login_challenges SET state='cancelled' WHERE owner_id=? AND state='pending'",
            [owner],
          );
          await db.customStatement(
            "INSERT INTO trust_tombstones VALUES (1,?,?,?,?,?,?,'')",
            [
              owner,
              device,
              d['device_generation'],
              o['authority_epoch'],
              epoch + 1,
              'revoked',
            ],
          );
          await db.customStatement(
            'UPDATE trust_owners SET revocation_epoch=?,commit_seq=?,state_digest=? WHERE owner_id=?',
            [epoch + 1, seq + 1, nextDigest, owner],
          );
          await db.customStatement(
            "INSERT INTO trust_mutations VALUES (?,?,?,?,?,?,'revoke',?)",
            [owner, mutation, seq, seq + 1, oldDigest, nextDigest, payload],
          );
        });
        await SecureStorageService.writeStrict(anchorKey, committed);
        _require(current(), TrustGrantStatus.staleAttempt);
        // Recheck after durable completion too. This only invalidates ineligible
        // grant proofs; it cannot revoke a replacement password/other-owner lease.
        SessionManager._invalidateTrustLease();
        return true;
      } catch (_) {
        _unsafeOwners.add(_trustHex(owner));
        SessionManager._invalidateTrustLease();
        return false;
      }
    });
  }

  Future<_TrustSnapshot> _snapshot(Uint8List owner) async {
    final ownerRows = await db
        .customSelect(
          'SELECT * FROM trust_owners WHERE owner_id=?',
          variables: [Variable.withBlob(owner)],
        )
        .get();
    if (ownerRows.length != 1) throw StateError('unknown trust owner');
    final user = ownerRows.single.data['local_user_id'] as String;
    final rows = <List<Map<String, Object?>>>[];
    var i = 0;
    for (final entry in _trustColumns.entries) {
      final filter = i == 0
          ? 'local_user_id=?'
          : i == 5
          ? 'namespace_kind=1 AND owner_id=?'
          : 'owner_id=?';
      rows.add([
        for (final r
            in await db
                .customSelect(
                  'SELECT ${entry.value.join(',')} FROM ${entry.key} WHERE $filter ORDER BY ${_trustOrders[i]}',
                  variables: [
                    i == 0
                        ? Variable.withString(user)
                        : Variable.withBlob(owner),
                  ],
                )
                .get())
          Map<String, Object?>.from(r.data),
      ]);
      i++;
    }
    return _TrustSnapshot(Uint8List.fromList(owner), rows);
  }
}

class _TrustSnapshot {
  _TrustSnapshot(this.owner, this.rows);
  final Uint8List owner;
  final List<List<Map<String, Object?>>> rows;
  Future<Uint8List> digest() async {
    final cols = _trustColumns.values.toList();
    final tables = <Object>[];
    for (var i = 0; i < cols.length; i++) {
      final values = <Object>[];
      for (final row in rows[i]) {
        values.add([for (final column in cols[i]) row[column]]);
      }
      tables.add([i + 1, values]);
    }
    final projection = [2, 1, owner, tables];
    return Uint8List.fromList(
      (await Sha256().hash(TrustSignatureProfile.encode(projection))).bytes,
    );
  }
}
