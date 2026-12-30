import 'dart:async';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/billing/pro_entitlement.dart';
import '../database/app_database.dart';
import '../features/settings/transfer_file_adapter.dart';
import '../core/security/vault_service.dart';
import '../database/database_verification.dart';
import '../services/asset_credential_service.dart';
import '../services/asset_service.dart';
import '../services/backup_service.dart';
import '../services/database_context.dart';
import '../services/reminder_service.dart';
import '../services/equity_catalog_service.dart';
import '../services/merchant_type_repair.dart';
import '../services/session_manager.dart';
import '../services/session_notification_action.dart';
import '../services/trust_lifecycle.dart';
import 'router.dart';

// Closing via maintenance and disposing the old provider must share one future.
final _databaseClosures = Expando<Future<void>>();
Future<void> _closeDatabase(AppDatabase database) =>
    _databaseClosures[database] ??= database.close();

/// The active database space's context. Defaults to legacy so existing
/// single-space installs keep the bare keys; a non-legacy space supplies its
/// own context. Switch-mode keeps this a single active space at a time.
final activeDatabaseContextProvider = Provider<DatabaseContext>(
  (ref) => DatabaseContext(DatabaseSpaceId.legacy),
);

final Provider<AppDatabase> appDatabaseProvider = Provider<AppDatabase>((ref) {
  // Also supplies the safe lifecycle to default BackupService instances used
  // by automatic backup. The service itself does not watch the database.
  ref.read(backupServiceProvider);
  final database = _CoordinatedDatabase(ref.read(_databaseMaintenanceProvider));
  ref.onDispose(() => _closeDatabase(database));
  // 一次性校正系统预置商户的类型（老库里可能指向出行类），并在桌面留对照表。
  // 只跑一次，失败不影响启动。
  unawaited(
    MerchantTypeRepair.runOnce(database).catchError((
      Object error,
      StackTrace stack,
    ) async {
      await MerchantTypeRepair.logFailure(error, stack);
      return null;
    }),
  );
  return database;
});

final sessionManagerProvider = Provider<SessionManager>((ref) {
  return SessionManager(
    ref.watch(appDatabaseProvider),
    context: ref.watch(activeDatabaseContextProvider),
  );
});

final reminderServiceProvider = Provider<ReminderService>(
  (ref) => ReminderService(context: ref.watch(activeDatabaseContextProvider)),
);

final assetServiceProvider = Provider<AssetService>((ref) {
  final database = ref.watch(appDatabaseProvider);
  final session = ref.watch(sessionManagerProvider);
  return AssetService(
    database,
    currentUserId: session.getCurrentUserId,
    databaseContext: ref.watch(activeDatabaseContextProvider),
  );
});

/// 当前登录用户（用户名 / 邮箱 / 显示名）。
///
/// 必须随登录、登出失效：账户页与个人资料页原先各自持有一个不监听会话的
/// `FutureProvider`，整个进程只算一次。切换账号后这两个页面仍显示上一个账号，
/// 用户会以为「用另一个用户名登录却进了别人的账户」（2026-11 真机反馈）。
final currentUserProvider = FutureProvider.autoDispose<User?>((ref) async {
  ref.watch(authStateProvider);
  final session = ref.watch(sessionManagerProvider);
  return await session.getCurrentUser();
});

// 注意：首页头像不能直接用 getCurrentUser()——它会作废信任租约，
// 让在途业务请求报「会话已失效」。要显示头像需在内核里加一个
// 不作废租约的只读用户缓存，属于会话内核改动，单独切片做。

/// Pro 解锁状态：全应用唯一判定点，开源构建恒为全功能。
final proEntitlementProvider = Provider<ProEntitlement>((ref) {
  final entitlement = ProEntitlement();
  // 启动即读本地已购标记；失败按未购买处理，不阻塞界面。
  ref.onDispose(entitlement.dispose);
  unawaited(entitlement.load());
  return entitlement;
});

final isProProvider = Provider<bool>((ref) {
  final entitlement = ref.watch(proEntitlementProvider);
  final unsubscribe = entitlement.addStatusListener(ref.invalidateSelf);
  ref.onDispose(unsubscribe);
  return entitlement.isPro;
});

/// 凭据主密码（二级锁）：密钥只在内存，锁定/退出即丢弃。
final vaultServiceProvider = Provider<VaultService>((ref) {
  final vault = VaultService();
  final changes = SessionNotificationAction.generationChanges;
  changes.addListener(vault.lock);
  ref.onDispose(() {
    changes.removeListener(vault.lock);
    vault.lock();
  });
  return vault;
});

/// 权益凭据（账号 / 网址 / 密码…），密码写入必须已解锁。
final assetCredentialServiceProvider = Provider<AssetCredentialService>((ref) {
  return AssetCredentialService(
    ref.watch(appDatabaseProvider),
    vault: ref.watch(vaultServiceProvider),
    currentUserId: () async =>
        await ref.watch(sessionManagerProvider).getCurrentUserId() ?? '',
  );
});

/// File-transfer adapter for the Settings entry. Injectable so widget tests
/// can substitute a mock save/open location without touching platform channels.
final settingsTransferAdapterProvider = Provider<SettingsTransferAdapter>((
  ref,
) {
  return SettingsTransferAdapter(assetService: ref.watch(assetServiceProvider));
});

/// Catalog service bound to the active database space. Defaults to legacy so
/// existing single-space installs keep the bare keys. A non-legacy space
/// supplies its own context.
final catalogServiceProvider = Provider<EquityCatalogService>((ref) {
  return EquityCatalogService(
    currentUserId: ref.watch(assetServiceProvider).currentCatalogOwner,
    context: ref.watch(activeDatabaseContextProvider),
  );
});

// Keep this provider alive across database invalidation: callbacks must never
// capture the settings widget's ref or an already disposed database provider.
final backupServiceProvider = Provider<BackupService>((ref) {
  final maintenance = ref.read(_databaseMaintenanceProvider);
  final lifecycle = BackupDatabaseLifecycle(
    checkpointAndClose: () async {
      await maintenance.enter();
      // 排空 owned 层：维护必须等待 owned 顶层事务的 onFailure 补偿 settle，
      // 不能只排空 interceptor 层 _inFlight（补偿在 _inFlight 归零后仍 pending）。
      await ref.read(appDatabaseProvider).drainOwnedPublication();
      await maintenance.privileged(() async {
        final database = ref.read(appDatabaseProvider);
        final checkpoint = await database
            .customSelect('PRAGMA wal_checkpoint(TRUNCATE)')
            .getSingle();
        if (checkpoint.data['busy'] != 0) {
          throw StateError('数据库忙，无法完成备份/恢复前的 WAL checkpoint');
        }
        await _closeDatabase(database);
      });
    },
    reopenAndVerify: () async {
      // Checkpoint/close may have failed halfway through. Provider disposal is
      // asynchronous, so explicitly await the old handle before creating one.
      await _closeDatabase(ref.read(appDatabaseProvider));
      // Rebuild outside the privileged zone: synchronous provider listeners
      // must not inherit the verifier's permission to bypass maintenance.
      ref.invalidate(appDatabaseProvider);
      final database = ref.read(appDatabaseProvider);
      await maintenance.privileged(() => verifyDatabaseReadWrite(database));
    },
    finishMaintenance: () async => maintenance.active = false,
    onRecoveryFailure: () async {
      maintenance.failed = true;
      maintenance.active = true;
      try {
        // logout revokes the process lease synchronously before any storage or
        // close await. Even an indefinitely delayed close cannot retain access.
        await ref.read(sessionManagerProvider).logout();
      } finally {
        try {
          await _closeDatabase(ref.read(appDatabaseProvider));
        } finally {
          ref.invalidate(sessionManagerProvider);
        }
      }
    },
    discardConnection: () async {
      await _closeDatabase(ref.read(appDatabaseProvider));
    },
    afterRestore: () async {
      await maintenance.privileged(
        () => TrustLifecycle.disableRestoredDatabase(
          ref.read(appDatabaseProvider),
        ),
      );
      await ref.read(sessionManagerProvider).logout();
      // Revoke the process lease and clear metadata, then invalidate again
      // to discard any derived data fetched during the reopened verification.
      ref.invalidate(sessionManagerProvider);
    },
  );
  BackupService.defaultLifecycle = lifecycle;
  ref.onDispose(() {
    if (identical(BackupService.defaultLifecycle, lifecycle)) {
      BackupService.defaultLifecycle = null;
    }
  });
  return BackupService(
    lifecycle: lifecycle,
    context: ref.watch(activeDatabaseContextProvider),
  );
});

final _databaseMaintenanceProvider = Provider((ref) => _DatabaseMaintenance());

class _DatabaseMaintenance {
  final _privilege = Object();
  bool active = false;
  bool failed = false;
  int _inFlight = 0;
  Completer<void>? _drained;

  Future<void> enter() async {
    active = true; // Reject new work before waiting for admitted work to drain.
    if (_inFlight != 0) {
      _drained ??= Completer<void>();
      await _drained!.future;
    }
  }

  void Function() reserve() {
    _inFlight++;
    return () {
      _inFlight--;
      if (_inFlight == 0) {
        _drained?.complete();
        _drained = null;
      }
    };
  }

  Future<T> privileged<T>(Future<T> Function() operation) async {
    _checkFailure();
    return await runZoned(operation, zoneValues: {_privilege: true});
  }

  void _checkFailure() {
    if (failed) throw StateError('数据库维护失败，已安全锁定，请重启并修复数据库');
  }

  void check() {
    _checkFailure();
    if (active && Zone.current[_privilege] != true) {
      throw StateError('数据库维护中，暂不可执行业务操作');
    }
  }
}

// Keep the original encrypted open/migration path, guarding the executor rather
// than just provider reads: already-cached services and raw SQL must be covered.
class _CoordinatedDatabase extends AppDatabase {
  _CoordinatedDatabase(_DatabaseMaintenance maintenance)
    : this._(_MaintenanceInterceptor(maintenance));
  _CoordinatedDatabase._(this._interceptor) : super(interceptor: _interceptor);
  final _MaintenanceInterceptor _interceptor;
  @override
  Future<void> close() {
    _interceptor.retired = true;
    return super.close();
  }
}

class _MaintenanceInterceptor extends QueryInterceptor {
  _MaintenanceInterceptor(this.maintenance);
  final _DatabaseMaintenance maintenance;
  bool retired = false;
  final _leases = Expando<void Function()>();

  void _check(QueryExecutor executor) {
    // Transactions/exclusive scopes admitted before maintenance may finish;
    // otherwise closing first would either lose work or deadlock checkpoint.
    if (_leases[executor] == null) maintenance.check();
    if (retired) throw StateError('数据库连接已关闭，请重新获取服务');
  }

  Future<T> _run<T>(
    QueryExecutor executor,
    Future<T> Function() operation,
  ) async {
    _check(executor);
    final release = maintenance.reserve();
    try {
      return await operation();
    } finally {
      release();
    }
  }

  T _lease<T extends QueryExecutor>(QueryExecutor parent, T Function() begin) {
    _check(parent);
    final executor = begin();
    _leases[executor] = maintenance.reserve();
    return executor;
  }

  void _releaseLease(QueryExecutor executor) {
    final release = _leases[executor];
    _leases[executor] = null;
    release?.call();
  }

  Future<void> _finish(
    QueryExecutor executor,
    Future<void> Function() finish,
  ) async {
    try {
      await finish();
    } finally {
      _releaseLease(executor);
    }
  }

  @override
  TransactionExecutor beginTransaction(QueryExecutor parent) =>
      _lease(parent, parent.beginTransaction);
  @override
  QueryExecutor beginExclusive(QueryExecutor parent) =>
      _lease(parent, parent.beginExclusive);
  @override
  Future<void> commitTransaction(TransactionExecutor inner) =>
      _finish(inner, inner.send);
  @override
  Future<void> rollbackTransaction(TransactionExecutor inner) =>
      _finish(inner, inner.rollback);
  @override
  Future<void> close(QueryExecutor inner) => _finish(inner, inner.close);
  @override
  Future<bool> ensureOpen(
    QueryExecutor executor,
    QueryExecutorUser user,
  ) async {
    try {
      final opened = await _run(executor, () => executor.ensureOpen(user));
      if (!opened) _releaseLease(executor);
      return opened;
    } catch (_) {
      // Drift initializes transaction/exclusive executors before installing its
      // rollback/finally handler. Failed BEGIN/open must release admission here.
      // Clearing first makes any later rollback/close release a no-op.
      _releaseLease(executor);
      rethrow;
    }
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _run(executor, () => executor.runSelect(statement, args));
  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _run(executor, () => executor.runInsert(statement, args));
  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _run(executor, () => executor.runUpdate(statement, args));
  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _run(executor, () => executor.runDelete(statement, args));
  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) => _run(executor, () => executor.runCustom(statement, args));
  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) => _run(executor, () => executor.runBatched(statements));
}
