// ignore_for_file: use_string_in_part_of_directives
part of omnipass_session;

/// Password-verified pending account, never an authenticated session.
class RegistrationRecoveryRequired implements Exception {
  final User user;
  RegistrationRecoveryRequired(this.user);
}

enum SessionAuthenticationSource { password, registration, grant, remembered }

class SessionManager {
  // Missing audited non-backup installation proof keeps production disabled.
  // 测试夹具会把 _trust 换成可控内核（part of 本库），因此不能声明为 final。
  // ignore: prefer_final_fields
  late _TrustKernel _trust = _TrustKernel(_db, installationMarker: null);
  Future<bool> revokeTrustApprover({
    required Uint8List deviceId,
    required String password,
  }) async {
    if (deviceId.length != 32) throw StateError('invalid device');
    final generation = SessionNotificationAction.commitEpoch.value;
    final user = await getCurrentUser();
    if (user == null) throw StateError('local authentication required');
    final verified = await authService.login(
      username: user.username,
      password: password,
    );
    if (verified.id != user.id ||
        generation != SessionNotificationAction.commitEpoch.value) {
      throw StateError('authentication changed');
    }
    final owners = await _db
        .customSelect(
          'SELECT owner_id FROM trust_owners WHERE local_user_id=?',
          variables: [Variable.withString(user.id)],
        )
        .get();
    if (owners.length != 1 ||
        generation != SessionNotificationAction.commitEpoch.value) {
      throw StateError('trust unavailable');
    }
    final cap = _LocalTrustReauth(
      user.id,
      verified.passwordHash,
      generation,
      TrustLifecycle.accountGeneration(user.id),
      TrustLifecycle.restoreGeneration,
      _trust._wall() + 30000,
    );
    return _trust._revoke(
      owners.single.data['owner_id'] as Uint8List,
      deviceId,
      cap,
    );
  }

  Future<TrustGrantStatus> acceptTrustLoginGrant({
    required PendingTrustLogin attempt,
    required Uint8List coseSign1,
  }) async {
    final result = await _trust._consume(attempt, coseSign1);
    final proof = result.proof;
    if (proof == null) return result.status;
    return _TrustKernel._admit(() async {
      if (!_grantEligible(proof) || proof.used) {
        return TrustGrantStatus.staleAttempt;
      }
      try {
        await _commitUserSession(
          proof.userId,
          expectedGeneration: proof.attempt._generation,
          source: SessionAuthenticationSource.grant,
          grantProof: proof,
          displayName: (await authService.getUserById(
            proof.userId,
          ))?.accountLabel,
        );
        return TrustGrantStatus.published;
      } catch (_) {
        proof.used = true;
        return TrustGrantStatus.storageFailure;
      }
    });
  }

  static SessionAuthenticationSource? _source;
  static _ConsumedGrant? _activeGrant;
  static bool _trustListenerInstalled = false;
  SessionAuthenticationSource? get authenticationSource {
    _invalidateTrustLease();
    return _authenticatedUserId == null ? null : _source;
  }

  static bool _grantEligible(_ConsumedGrant proof) =>
      (proof.used ||
          (proof.kernel._wall() >= proof.issuedAt &&
              proof.kernel._wall() < proof.expiresAt &&
              proof.kernel._mono() >= proof.attempt._started &&
              proof.kernel._mono() < proof.attempt._deadline)) &&
      proof.kernel._attemptCurrent(proof.attempt) &&
      !_TrustKernel._unsafeOwners.contains(_trustHex(proof.attempt._owner)) &&
      proof.restoreGeneration == TrustLifecycle.restoreGeneration &&
      proof.issuerGeneration ==
          _TrustKernel._issuerGeneration(proof.attempt._owner, proof.issuer) &&
      proof.accountGeneration == TrustLifecycle.accountGeneration(proof.userId);
  static void _invalidateTrustLease() {
    final proof = _activeGrant;
    if (_source == SessionAuthenticationSource.grant &&
        proof != null &&
        !_grantEligible(proof)) {
      _authenticatedUserId = null;
      _authenticatedCredentialFingerprint = null;
      _activeGrant = null;
      _source = null;
      _activeCurrentUserIdKey = null;
      SessionNotificationAction.invalidate();
    }
  }

  // Serialize recovery mutations across manager/provider rebuilds. A native
  // write already admitted cannot be cancelled; drain it before a resumed flow
  // saves its replacement hash. This queue is not an authorization gate.
  static final _recoveryWrites = <String, Future<void>>{};
  static Future<void> _recoveryWrite(
    String userId,
    Future<void> Function() work,
  ) async {
    final prior = _recoveryWrites[userId] ?? Future<void>.value();
    final next = prior.then((_) => work());
    final drained = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    _recoveryWrites[userId] = drained;
    try {
      await next;
    } finally {
      if (identical(_recoveryWrites[userId], drained)) {
        _recoveryWrites.remove(userId);
      }
    }
  }

  static Future<void> _sessionWrites = Future<void>.value();
  static Future<T> _sessionWrite<T>(Future<T> Function() work) {
    final next = _sessionWrites.then((_) => work());
    _sessionWrites = next.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return next;
  }

  final AppDatabase _db;
  late final AuthService authService;

  /// The database space this manager's session is namespaced under. Defaults to
  /// the legacy space so existing installs keep one stable space.
  final DatabaseContext _context;

  static const _currentUserIdBase = 'current_user_id';

  /// Namespaced key for this space's current-user session.
  String get _currentUserIdKey => _context.prefsKey(_currentUserIdBase);

  /// Notification cleanup is independent of successful authentication.
  bool _sessionNotificationsCleared = true;
  bool get sessionNotificationsCleared => _sessionNotificationsCleared;
  SessionNotificationAction? sessionNotificationAction;

  SessionManager(this._db, {DatabaseContext? context})
    : _context = context ?? DatabaseContext(DatabaseSpaceId.legacy) {
    if (!_trustListenerInstalled) {
      TrustLifecycle.denialChanges.addListener(_invalidateTrustLease);
      _trustListenerInstalled = true;
    }
    // Grant leases never survive reconstruction. Password leases retain the
    // existing same-process policy; preferences still never create a lease.
    if (_source == SessionAuthenticationSource.grant) {
      _authenticatedUserId = null;
      _authenticatedCredentialFingerprint = null;
      _activeGrant = null;
      _source = null;
      _activeCurrentUserIdKey = null;
    }
    // A rebuilt manager/provider must not inherit callbacks from the old lease.
    // Invalidate synchronously without touching preferences or the plugin.
    SessionNotificationAction.invalidate();
    authService = AuthService(
      _db,
      syncAfterClear: (owner) {
        final fence = captureNotificationFence();
        if (!fence(owner)) return Future.value(false);
        return NotificationService.syncFor(
          AssetService(
            _db,
            currentUserId: getCurrentUserId,
            databaseContext: _context,
          ),
          requireCurrent: () => fence(owner),
        );
      },
    );
  }

  /// Read-only snapshot of the credential-published process lease. Capturing
  /// this fence cannot create, replace or revive authorization.
  static bool Function(String? userId) captureNotificationFence() {
    _invalidateTrustLease();
    final lease = _authenticatedLease;
    final userId = _authenticatedUserId;
    final generation = SessionNotificationAction.commitEpoch.value;
    final restoreGeneration = TrustLifecycle.restoreGeneration;
    final accountGeneration = userId == null
        ? null
        : TrustLifecycle.accountGeneration(userId);
    return (String? expectedUserId) {
      _invalidateTrustLease();
      return lease != null &&
          userId != null &&
          expectedUserId == userId &&
          identical(lease, _authenticatedLease) &&
          userId == _authenticatedUserId &&
          generation == SessionNotificationAction.commitEpoch.value &&
          restoreGeneration == TrustLifecycle.restoreGeneration &&
          accountGeneration == TrustLifecycle.accountGeneration(userId) &&
          !_sessionDenied(userId);
    };
  }

  // Process-only denial for an in-flight or unsuccessfully revoked write.
  // Bound to the exact account; a replacement account remains usable. The
  // record is released only by that same account's successful final session
  // commit — never by revocation, by another account, or by process progress.
  // Starts empty in every OS process. Durable IDs are metadata, never proof
  // of authentication. Manager reconstruction preserves this one active lease.
  static String? _authenticatedUserId;

  /// 展示名快照在会话提交或当前账户资料保存成功时更新，仅供界面展示。
  /// 只随 [_authenticatedUserId] 一起生效，登出后 getter 立即返回 null；
  /// 不读库、不碰租约，也不会让在途请求失效。
  static String? _authenticatedDisplayName;
  static final _profileChanges = ValueNotifier<int>(0);
  static ValueListenable<int> get profileChanges => _profileChanges;

  static Object? _authenticatedLease;
  static String? _writingSessionUserId;
  static final _unsafeSessionUserIds = <String>{};

  /// 当前会话的展示名；无会话时为 null。**只读**，不改变任何授权状态。
  String? get cachedDisplayName =>
      _authenticatedUserId == null ? null : _authenticatedDisplayName;

  /// 当前会话的用户 id（只读，不校验、不续租）。仅供头像取色等展示用途。
  String? get cachedUserId => _authenticatedUserId;

  static bool _sessionDenied(String? id) =>
      id != null &&
      (id == _writingSessionUserId || _unsafeSessionUserIds.contains(id));

  /// Namespaced durable owner key of the active session. Set together with
  /// [_authenticatedUserId] on commit, cleared on logout/revocation. Static
  /// notification helpers (which hold no SessionManager instance) read the
  /// durable owner through this key instead of the bare legacy key.
  static String? _activeCurrentUserIdKey;

  /// Namespaced key of the active session's durable owner, falling back to the
  /// bare legacy key when no active session exists (cold start / logged out),
  /// preserving fail-closed semantics for notification captures.
  static String get activeCurrentUserIdKey =>
      _activeCurrentUserIdKey ?? 'current_user_id';

  /// Called only inside _sessionWrite, after the uncancellable set has returned.
  Future<void> _revokeWrittenSession(
    SharedPreferences prefs,
    String userId,
  ) async {
    _unsafeSessionUserIds.add(userId);
    try {
      await prefs.reload();
      if (prefs.getString(_currentUserIdKey) != userId) return;
      final removed = await prefs.remove(_currentUserIdKey);
      await prefs.reload();
      if (!removed || prefs.getString(_currentUserIdKey) == userId) {
        throw StateError('session revocation not persisted');
      }
      // Revocation success is not a session commit: the record stays until
      // this account's own credentials re-establish a valid final session.
    } catch (_) {
      throw StateError('认证流程已失效，旧会话元数据清理失败；本进程已拒绝授权，冷启动仍须重新登录');
    }
  }

  // ===== 记住本设备（免密冷启动）=====
  //
  // 令牌只存在系统钥匙串（macOS Keychain / Android Keystore），与 userId 绑定。
  // 它等价于「这台设备已经用密码验证过」，不等于主密码：
  // 查看凭据密码、改密码、删除账户仍然要求主密码。
  //
  // 设计约束：令牌的写入/删除都放在会话提交之外（由 UI 在登录成功、退出成功后
  // 调用），绝不插进 _commitUserSession / logout 的内核路径，避免破坏租约与
  // 「撤销后零写入」的不变量。

  static const String _rememberedUserKey = 'remembered_user_id';
  static const String _requirePasswordKey = 'require_password_on_launch';
  static String _rememberedTokenKey(String userId) =>
      'remembered_session:$userId';

  /// 冷启动是否必须输密码（设置项，默认否）。
  Future<bool> requirePasswordOnLaunch() => readPasswordOnLaunch();

  static Future<bool> readPasswordOnLaunch() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_requirePasswordKey) ?? false;
  }

  static String? _authenticatedCredentialFingerprint;

  static String _rememberedTokenPrefix(String fingerprint) =>
      'v2:$fingerprint:';

  static int _rememberedGeneration = 0;

  /// 开启后清除免密凭据，撤销已有的恢复尝试。
  Future<void> setRequirePasswordOnLaunch(bool value) {
    _rememberedGeneration++;
    return _sessionWrite(() async {
      final prefs = await SharedPreferences.getInstance();
      try {
        if (!await prefs.setBool(_requirePasswordKey, value)) {
          throw StateError('无法保存启动密码设置');
        }
      } catch (_) {
        await prefs.reload();
        rethrow;
      }
      if (!value) return;
      final userId = prefs.getString(_rememberedUserKey);
      if (userId != null) await _removeRememberedUser(userId);
    });
  }

  /// 登录/注册成功后调用：把本设备记成可信，下次冷启动免密。
  Future<void> rememberThisDevice(String userId) {
    final generation = SessionNotificationAction.commitEpoch.value;
    final remembered = _rememberedGeneration;
    final fingerprint = _authenticatedCredentialFingerprint;
    if (fingerprint == null) return Future<void>.value();
    bool current() =>
        generation == SessionNotificationAction.commitEpoch.value &&
        remembered == _rememberedGeneration &&
        _authenticatedUserId == userId &&
        !AuthService.passwordUpdateInProgress(userId);
    return _sessionWrite(() async {
      try {
        if (!current()) return;
        final prefs = await SharedPreferences.getInstance();
        if (!current() || (prefs.getBool(_requirePasswordKey) ?? false)) return;
        final random = Random.secure();
        final token = base64Encode(
          List<int>.generate(32, (_) => random.nextInt(256)),
        );
        await SecureStorageService.write(
          _rememberedTokenKey(userId),
          '${_rememberedTokenPrefix(fingerprint)}$token',
        );
        if (current()) await prefs.setString(_rememberedUserKey, userId);
      } catch (_) {
        // 记不住只影响下次启动。
      }
    });
  }

  Future<void> forgetThisDevice(String userId) {
    _rememberedGeneration++;
    return _sessionWrite(() => _removeRememberedUser(userId));
  }

  // Removing either half revokes cold-start access. Attempt both even when
  // one storage backend fails.
  Future<void> _removeRememberedUser(String userId) async {
    var removedPointer = false;
    var removedToken = false;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (prefs.getString(_rememberedUserKey) == userId) {
        await prefs.remove(_rememberedUserKey);
        await prefs.reload();
      }
      removedPointer = prefs.getString(_rememberedUserKey) != userId;
    } catch (_) {
      // Try the secure backend independently.
    }
    try {
      await SecureStorageService.delete(_rememberedTokenKey(userId));
      removedToken = true;
    } catch (_) {
      // The pointer might already be durably revoked.
    }
    if (!removedPointer && !removedToken) {
      throw StateError('无法撤销设备免密登录');
    }
  }

  /// 冷启动尝试免密恢复。任何新认证、退出或撤销都会使旧尝试失效。
  Future<bool> tryRememberedSession() async {
    final generation = SessionNotificationAction.commitEpoch.value;
    final remembered = _rememberedGeneration;
    bool current() =>
        generation == SessionNotificationAction.commitEpoch.value &&
        remembered == _rememberedGeneration;
    bool canRestore() => current() && _authenticatedUserId == null;

    try {
      if (!canRestore() || await requirePasswordOnLaunch()) return false;
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final userId = prefs.getString(_rememberedUserKey);
      if (!canRestore() || userId == null || userId.isEmpty) return false;
      final accountGeneration = TrustLifecycle.accountGeneration(userId);
      bool accountCurrent() =>
          current() &&
          accountGeneration == TrustLifecycle.accountGeneration(userId) &&
          !AuthService.passwordUpdateInProgress(userId);
      bool canRestoreAccount() =>
          accountCurrent() && _authenticatedUserId == null;
      if (!canRestoreAccount()) return false;
      final token = await SecureStorageService.read(
        _rememberedTokenKey(userId),
      );
      if (!canRestoreAccount() || token == null) return false;
      final user = await (_db.select(
        _db.users,
      )..where((row) => row.id.equals(userId))).getSingleOrNull();
      if (!canRestoreAccount() || user == null || _sessionDenied(userId)) {
        return false;
      }
      final fingerprint = AuthService.rememberedCredentialFingerprint(
        user.passwordHash,
      );
      final prefix = _rememberedTokenPrefix(fingerprint);
      // Unbound pre-upgrade tokens require one password login.
      if (!token.startsWith(prefix) || token.length <= prefix.length) {
        return false;
      }
      await _commitUserSession(
        userId,
        expectedGeneration: generation,
        isActive: canRestoreAccount,
        source: SessionAuthenticationSource.remembered,
        credentialFingerprint: fingerprint,
        displayName: user.accountLabel,
      );
      return accountCurrent() && _authenticatedUserId == userId;
    } catch (_) {
      return false;
    }
  }

  /// 测试用：清空进程内会话状态，模拟冷启动（生产代码不调用）。
  @visibleForTesting
  static void resetProcessStateForTesting() {
    _authenticatedUserId = null;
    _authenticatedCredentialFingerprint = null;
    _source = null;
    _activeGrant = null;
    _activeCurrentUserIdKey = null;
    SessionNotificationAction.invalidate();
  }

  /// Credential-checked compatibility entry point; an account ID alone cannot
  /// publish authorization. Pending accounts must use login's recovery flow.
  Future<bool> saveUserSession(
    String userId, {
    String? password,
    bool Function()? isActive,
  }) async {
    if (password == null) throw StateError('保存会话需要重新验证密码');
    _authenticatedUserId = null;
    _authenticatedCredentialFingerprint = null;
    _source = null;
    _activeGrant = null;
    _activeCurrentUserIdKey = null;
    final generation = SessionNotificationAction.invalidate();
    final user = await (_db.select(
      _db.users,
    )..where((row) => row.id.equals(userId))).getSingleOrNull();
    if (user == null) throw StateError('用户名或密码错误');
    final verified = await authService.login(
      username: user.username,
      password: password,
    );
    if (verified.id != userId) throw StateError('账户已变更，请重新登录');
    return _commitUserSession(
      userId,
      expectedGeneration: generation,
      isActive: isActive,
      displayName: verified.accountLabel,
      credentialFingerprint: AuthService.rememberedCredentialFingerprint(
        verified.passwordHash,
      ),
    );
  }

  /// Only password-verified login or acknowledged registration may call this.
  Future<bool> _commitUserSession(
    String userId, {
    required int expectedGeneration,
    bool Function()? isActive,
    SessionAuthenticationSource source = SessionAuthenticationSource.password,
    _ConsumedGrant? grantProof,
    String? displayName,
    String? credentialFingerprint,
  }) async {
    final generation = expectedGeneration;
    bool authoritativeValid() =>
        generation == SessionNotificationAction.commitEpoch.value &&
        (grantProof == null ||
            (!grantProof.used && _grantEligible(grantProof)));
    bool valid() {
      if (!authoritativeValid()) return false;
      if (isActive?.call() == false) return false;
      // Never let extension code's true authorize an epoch it just invalidated.
      return authoritativeValid();
    }

    return _sessionWrite(() async {
      if (!valid()) throw StateError('认证流程已失效');
      if (await SecureStorageService.read('registration_pending:$userId') !=
          null) {
        throw StateError('恢复码尚未确认，请登录继续设置');
      }
      if (!valid()) throw StateError('认证流程已失效');
      final prefs = await SharedPreferences.getInstance();
      if (!valid()) throw StateError('认证流程已失效');
      _writingSessionUserId = userId;
      SessionNotificationAction? action;
      final notificationLease = Object();
      // A retry is authorized by the committed process lease, never by residual
      // preferences. Also recheck on completion so a revoked operation cannot
      // report success or borrow a same-account replacement lease.
      bool notificationLeaseCurrent() {
        _invalidateTrustLease();
        return identical(_authenticatedLease, notificationLease) &&
            generation == SessionNotificationAction.commitEpoch.value &&
            _authenticatedUserId == userId &&
            !_sessionDenied(userId);
      }

      try {
        try {
          if (!await prefs.setString(_currentUserIdKey, userId)) {
            throw StateError('session write refused');
          }
          await prefs.reload();
          if (prefs.getString(_currentUserIdKey) != userId) {
            throw StateError('session readback mismatch');
          }
        } catch (_) {
          await _revokeWrittenSession(prefs, userId);
          throw StateError('会话保存失败，请重新登录');
        }
        if (!valid()) {
          await _revokeWrittenSession(prefs, userId);
          throw StateError('认证流程已失效');
        }
        action = SessionNotificationAction(
          userId: userId,
          operation: () {
            if (!notificationLeaseCurrent()) throw ExpiredNotificationAction();
            return NotificationService.syncFor(
              AssetService(
                _db,
                currentUserId: getCurrentUserId,
                databaseContext: _context,
              ),
              requireCurrent: notificationLeaseCurrent,
            ).then((succeeded) {
              if (!notificationLeaseCurrent()) {
                throw ExpiredNotificationAction();
              }
              return succeeded;
            });
          },
        );
        final cleared = await NotificationService.clearSession(
          context: _context,
        );
        if (!valid()) {
          await _revokeWrittenSession(prefs, userId);
          throw StateError('认证流程已失效');
        }
        // Release only after every validity check of the final commit passed,
        // synchronously with no further await. Notification cleanup status is
        // independent of authentication: clearSession false still commits the
        // session, and any failure above has already revoked or latched it.
        _unsafeSessionUserIds.remove(userId);
        if (grantProof != null) grantProof.used = true;
        _source = source;
        _activeGrant = grantProof;
        _authenticatedUserId = userId;
        _authenticatedCredentialFingerprint = credentialFingerprint;
        _authenticatedDisplayName = displayName;
        _authenticatedLease = notificationLease;
        _activeCurrentUserIdKey = _currentUserIdKey;
        _sessionNotificationsCleared = cleared;
        return cleared;
      } finally {
        _writingSessionUserId = null;
        // Publish only after finalization. A failed commit may expose diagnostic
        // retry feedback, but its closure is permanently inert without this lease.
        if (action != null) sessionNotificationAction = action;
      }
    });
  }

  Future<String?> getCurrentUserId() async {
    _invalidateTrustLease();
    final authenticatedUserId = _authenticatedUserId;
    if (authenticatedUserId == null) return null;
    final generation = SessionNotificationAction.commitEpoch.value;
    bool current() =>
        _authenticatedUserId == authenticatedUserId &&
        generation == SessionNotificationAction.commitEpoch.value;
    final prefs = await SharedPreferences.getInstance();
    // Read durable backend values, not an in-flight setString optimistic cache.
    await prefs.reload();
    final userId = prefs.getString(_currentUserIdKey);
    if (!current() || userId != authenticatedUserId || _sessionDenied(userId)) {
      return null;
    }
    if (userId != null &&
        await SecureStorageService.read('registration_pending:$userId') !=
            null) {
      return null;
    }
    if (!current() ||
        _sessionDenied(userId) ||
        prefs.getString(_currentUserIdKey) != userId) {
      return null;
    }
    return userId;
  }

  Future<User?> getCurrentUser() async {
    final generation = SessionNotificationAction.commitEpoch.value;
    bool current(String? id) =>
        generation == SessionNotificationAction.commitEpoch.value &&
        !_sessionDenied(id);
    final userId = await getCurrentUserId();
    if (userId == null || !current(userId)) return null;
    final user = await authService.getUserById(userId);
    if (!current(userId)) return null;
    final currentUserId = await getCurrentUserId();
    if (!current(userId) || currentUserId != userId) return null;
    if (user == null) {
      // A missing row only authorizes cleanup of this exact session lease.
      // Queue behind admitted writes, then recheck without calling logout()
      // (which would invalidate a newer lease before acquiring the queue).
      await _sessionWrite(() async {
        final prefs = await SharedPreferences.getInstance();
        if (!current(userId)) return;
        final cleanupUserId = await getCurrentUserId();
        if (!current(userId) || cleanupUserId != userId) return;
        _authenticatedUserId = null;
        _authenticatedCredentialFingerprint = null;
        _source = null;
        _activeGrant = null;
        _activeCurrentUserIdKey = null;
        SessionNotificationAction.invalidate();
        final notificationsCleared = NotificationService.clearSession(
          context: _context,
        );
        await prefs.remove(_currentUserIdKey);
        await notificationsCleared;
      });
    }
    return user;
  }

  Future<bool> isLoggedIn() async => await getCurrentUser() != null;

  Future<User> login(
    String username,
    String password, {
    Future<bool?> Function(String code)? confirmRecovery,
    bool Function()? isActive,
  }) async {
    _authenticatedUserId = null;
    _authenticatedCredentialFingerprint = null;
    _source = null;
    _activeGrant = null;
    _activeCurrentUserIdKey = null;
    final generation = SessionNotificationAction.invalidate();
    final lease = await SessionNotificationAction.capture(
      operation: (_) async => true,
    );
    final user = await authService.login(
      username: username,
      password: password,
    );
    if (await SecureStorageService.read('registration_pending:${user.id}') !=
        null) {
      return _finishRegistration(
        user,
        lease,
        confirmRecovery,
        isActive,
        generation,
      );
    }
    if (!await lease.isCurrent() || isActive?.call() == false) {
      throw StateError('认证流程已失效');
    }
    await _commitUserSession(
      user.id,
      expectedGeneration: generation,
      isActive: isActive,
      displayName: user.accountLabel,
      credentialFingerprint: AuthService.rememberedCredentialFingerprint(
        user.passwordHash,
      ),
    );
    return user;
  }

  Future<User> register({
    required String username,
    required String email,
    required String password,
    String? displayName,
    Future<bool?> Function(String code)? confirmRecovery,
    bool Function()? isActive,
  }) async {
    _authenticatedUserId = null;
    _authenticatedCredentialFingerprint = null;
    _source = null;
    _activeGrant = null;
    _activeCurrentUserIdKey = null;
    final generation = SessionNotificationAction.invalidate();
    final lease = await SessionNotificationAction.capture(
      operation: (_) async => true,
    );
    final user = await authService.registerPending(
      username: username,
      email: email,
      password: password,
      displayName: displayName,
    );
    return _finishRegistration(
      user,
      lease,
      confirmRecovery,
      isActive,
      generation,
    );
  }

  Future<User> _finishRegistration(
    User user,
    SessionNotificationAction lease,
    Future<bool?> Function(String code)? confirmRecovery,
    bool Function()? isActive,
    int generation,
  ) async {
    if (confirmRecovery == null) throw RegistrationRecoveryRequired(user);
    Future<bool> valid() async {
      if (generation != SessionNotificationAction.commitEpoch.value ||
          !await lease.isCurrent()) {
        return false;
      }
      if (isActive?.call() == false) return false;
      return generation == SessionNotificationAction.commitEpoch.value;
    }

    if (!await valid()) throw StateError('认证流程已失效');
    final code = RecoveryCodeService.generate();
    await _recoveryWrite(user.id, () async {
      if (!await valid()) throw StateError('认证流程已失效');
      if (await SecureStorageService.read('registration_pending:${user.id}') ==
          null) {
        throw StateError('恢复码已经确认，请重新登录');
      }
      if (!await valid()) throw StateError('认证流程已失效');
      await RecoveryCodeService.save(user.username, code);
      if (!await RecoveryCodeService.verify(user.username, code)) {
        throw StateError('恢复码保存失败，请登录重试');
      }
    });
    if (!await valid()) throw StateError('认证流程已失效');
    final confirmed = await confirmRecovery(code);
    if (confirmed != true || !await valid()) {
      throw StateError('恢复码尚未确认，请登录继续设置');
    }
    // Hash persistence alone is not acknowledgement. Clear the durable pending
    // marker only after explicit confirmation, and before committing session.
    await _recoveryWrite(user.id, () async {
      if (!await valid()) throw StateError('认证流程已失效');
      await SecureStorageService.delete('registration_pending:${user.id}');
    });
    if (!await valid()) throw StateError('认证流程已失效');
    await _commitUserSession(
      user.id,
      expectedGeneration: generation,
      isActive: isActive,
      source: SessionAuthenticationSource.registration,
      displayName: user.accountLabel,
      credentialFingerprint: AuthService.rememberedCredentialFingerprint(
        user.passwordHash,
      ),
    );
    return user;
  }

  /// 即使通知清理失败也移除会话；返回值反映通知是否已确认清空。
  Future<bool> logout() => _logout();

  Future<bool> _logout({String? revokedUserId}) async {
    final rememberedUserId = revokedUserId ?? _authenticatedUserId;
    _rememberedGeneration++;
    _authenticatedUserId = null;
    _authenticatedCredentialFingerprint = null;
    _source = null;
    _activeGrant = null;
    _activeCurrentUserIdKey = null;
    SessionNotificationAction.invalidate();
    return _sessionWrite(() async {
      final notificationsCleared = NotificationService.clearSession(
        context: _context,
      );
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_currentUserIdKey);
      } finally {
        if (rememberedUserId != null) {
          await _removeRememberedUser(rememberedUserId);
        }
      }
      return await notificationsCleared;
    });
  }

  Future<User> updateProfile({String? displayName, String? email}) async {
    final epoch = SessionNotificationAction.commitEpoch.value;
    final userId = await getCurrentUserId();
    if (epoch != SessionNotificationAction.commitEpoch.value) {
      throw const ExpiredBusinessIntent();
    }
    if (userId == null) throw Exception('User not logged in');

    final updated = await authService.updateProfile(
      userId: userId,
      displayName: displayName,
      email: email,
    );
    if (epoch != SessionNotificationAction.commitEpoch.value ||
        _authenticatedUserId != userId) {
      throw const ExpiredBusinessIntent();
    }
    _authenticatedDisplayName = updated.accountLabel;
    _profileChanges.value++;
    return updated;
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final epoch = SessionNotificationAction.commitEpoch.value;
    final userId = await getCurrentUserId();
    if (epoch != SessionNotificationAction.commitEpoch.value) {
      throw const ExpiredBusinessIntent();
    }
    if (userId == null) throw Exception('User not logged in');

    await authService.changePassword(
      userId: userId,
      currentPassword: currentPassword,
      newPassword: newPassword,
    );
  }

  Future<void> deleteAccount(String password) async {
    final generation = SessionNotificationAction.commitEpoch.value;
    final userId = await getCurrentUserId();
    if (userId == null ||
        generation != SessionNotificationAction.commitEpoch.value) {
      throw Exception('User not logged in');
    }
    int? deletionGeneration;
    try {
      await authService.deleteAccount(
        userId: userId,
        password: password,
        admitDeletion: () {
          if (generation != SessionNotificationAction.commitEpoch.value ||
              _authenticatedUserId != userId) {
            throw const ExpiredBusinessIntent();
          }
          _rememberedGeneration++;
          _authenticatedUserId = null;
          _authenticatedCredentialFingerprint = null;
          _source = null;
          _activeGrant = null;
          _activeCurrentUserIdKey = null;
          deletionGeneration = SessionNotificationAction.invalidate();
        },
      );
    } finally {
      if (deletionGeneration == SessionNotificationAction.commitEpoch.value) {
        await _logout(revokedUserId: userId);
      }
    }
  }
}
