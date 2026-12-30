import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../database/app_database.dart';
import '../database/database_verification.dart';
import '../core/security/database_restore_files.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/storage/app_paths.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/qa_data_dir.dart';
import 'package:intl/intl.dart';
import '../core/security/database_encryption_service.dart';
import '../core/security/secure_storage_service.dart';
import 'auth_service.dart';
import 'database_context.dart';
import 'equity_catalog_service.dart';
import 'preferences_writer.dart';
import 'session_notification_action.dart';
import 'trust_lifecycle.dart';

/// Both callbacks are mandatory: a file replacement is not a completed restore
/// until the new connection graph has reopened and passed read/write checks.
class BackupDatabaseLifecycle {
  const BackupDatabaseLifecycle({
    required this.checkpointAndClose,
    required this.reopenAndVerify,
    this.discardConnection,
    this.finishMaintenance,
    this.onRecoveryFailure,
    this.afterRestore,
  });

  final Future<void> Function() checkpointAndClose;
  final Future<void> Function() reopenAndVerify;
  // Must close even a connection whose application/schema verification failed.
  final Future<void> Function()? discardConnection;
  // Release only after verified recovery, or verified restore + session cleanup.
  final Future<void> Function()? finishMaintenance;
  // Keep ordinary work blocked and revoke sessions when rollback cannot verify.
  final Future<void> Function()? onRecoveryFailure;
  final Future<void> Function()? afterRestore;
}

class BackupRecoveryException implements Exception {
  const BackupRecoveryException(this.operationError, this.reopenError);
  final Object operationError;
  final Object reopenError;

  @override
  String toString() => '数据库操作失败: $operationError；数据库重开失败: $reopenError';
}

/// The candidate was verified and session cleanup completed: do not roll back
/// after this commit point, since old file cleanup may already be partial.
class BackupRestoreFinalizationException implements Exception {
  const BackupRestoreFinalizationException(this.cause);
  final Object cause;

  @override
  String toString() =>
      '恢复数据库已验证，但恢复收尾失败，已安全锁定；请重启并检查保留的 .restore-old 文件: $cause';
}

typedef BackupRestoreCandidate = ({String path, bool isPreRestore});
typedef BackupRestoreLogin = ({String username, String password});
typedef BackupManagementEntry = ({File file, bool restorable});

final class BackupRestoreLoginUnavailable implements Exception {
  const BackupRestoreLoginUnavailable();

  @override
  String toString() => '备份中的账号或密码无法验证。现用数据库尚未替换。';
}

class BackupService {
  BackupService({BackupDatabaseLifecycle? lifecycle, DatabaseContext? context})
    : _lifecycle = lifecycle,
      _context = context ?? DatabaseContext(DatabaseSpaceId.legacy);

  final BackupDatabaseLifecycle? _lifecycle;
  final DatabaseContext _context;
  // Installed by the app's provider scope; default instances used by automatic
  // backup must follow the same close/reopen path as the settings UI.
  static BackupDatabaseLifecycle? defaultLifecycle;
  BackupDatabaseLifecycle? get lifecycle => _lifecycle ?? defaultLifecycle;

  static bool _operationInProgress = false;

  Future<T> _exclusive<T>(Future<T> Function() operation) async {
    if (_operationInProgress) {
      throw StateError('数据库备份或恢复正在进行，请稍后重试');
    }
    _operationInProgress = true;
    try {
      return await operation();
    } finally {
      _operationInProgress = false;
    }
  }

  static const String _backupFolder = 'omnipass_backups';
  static final _backupName = RegExp(
    r'^omnipass_(?:v\d+_)?(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})(?:_\d{3})?\.db$',
  );

  static final _preRestoreName = RegExp(
    r'^omnipass_before_restore_(\d{8}_\d{6}_\d{3}\.db)$',
  );

  /// 获取备份目录
  String get _dirOverrideKey => _context.prefsKey('backup_dir_override');

  /// 设置自定义备份目录（null = 恢复默认文档目录）。
  Future<void> setBackupDirOverride(String? path) async {
    final prefs = await SharedPreferences.getInstance();
    if (path == null) {
      await persistPreference(prefs, () => prefs.remove(_dirOverrideKey));
    } else {
      final candidate = Directory(path);
      if (!p.isAbsolute(path)) throw ArgumentError('请选择绝对路径');
      await candidate.create(recursive: true);
      final probe = File(
        p.join(
          path,
          '.omnipass-write-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      try {
        await probe.writeAsString('write check', flush: true);
      } finally {
        if (await probe.exists()) await probe.delete();
      }
      await persistPreference(
        prefs,
        () => prefs.setString(_dirOverrideKey, path),
      );
    }
  }

  /// 当前备份目录路径（展示用）。
  Future<String> getBackupDirPath() async {
    final prefs = await SharedPreferences.getInstance();
    final override = prefs.getString(_dirOverrideKey);
    if (override != null && override.isNotEmpty) return override;
    final base =
        qaDataDirOverride() ?? (await getApplicationDocumentsDirectory()).path;
    return '$base/$_backupFolder';
  }

  Future<bool> hasAutoBackupFailure() async =>
      (await SharedPreferences.getInstance()).getBool(
        _context.prefsKey('auto_backup_failed'),
      ) ??
      false;

  Future<Directory> _getBackupDir() async {
    final prefs = await SharedPreferences.getInstance();
    final override = prefs.getString(_dirOverrideKey);
    final qaDir = qaDataDirOverride();
    final base = qaDir ?? (await getApplicationDocumentsDirectory()).path;
    final custom = override != null && override.isNotEmpty;
    final backupDir = Directory(custom ? override : '$base/$_backupFolder');
    if (!await backupDir.exists()) {
      await backupDir.create(recursive: true);
      if (!custom &&
          (Platform.isMacOS || Platform.isLinux || Platform.isAndroid)) {
        try {
          await Process.run('chmod', ['700', backupDir.path]);
        } on ProcessException {
          // The app sandbox can disallow launching chmod.
        }
      }
    }
    return backupDir;
  }

  /// 创建数据库备份。
  Future<String> createBackup({CommitAdmissionLease? sessionLease}) {
    final guard = _sessionGuard(sessionLease);
    return _exclusive(() async {
      guard.check();
      final coordinator = lifecycle;
      if (coordinator == null) {
        throw StateError('备份必须配置数据库关闭、重开及读写验证协调器');
      }
      return _whileClosed(coordinator, () => _copyBackup(guard));
    });
  }

  Future<T> _whileClosed<T>(
    BackupDatabaseLifecycle coordinator,
    Future<T> Function() operation,
  ) async {
    Object? operationError;
    StackTrace? operationStack;
    T? result;
    try {
      await coordinator.checkpointAndClose();
      result = await operation();
    } catch (error, stack) {
      operationError = error;
      operationStack = stack;
    }
    // Always attempt recovery, including a close that failed halfway through.
    try {
      await coordinator.reopenAndVerify();
    } catch (reopenError) {
      final failure = operationError == null
          ? reopenError
          : BackupRecoveryException(operationError, reopenError);
      await _failClosed(coordinator, failure);
      if (operationError != null) throw failure;
      rethrow;
    }
    await coordinator.finishMaintenance?.call();
    if (operationError != null) {
      Error.throwWithStackTrace(operationError, operationStack!);
    }
    return result as T;
  }

  Future<void> _failClosed(
    BackupDatabaseLifecycle coordinator,
    Object failure,
  ) async {
    Object? cleanupError;
    try {
      await (coordinator.discardConnection ?? coordinator.checkpointAndClose)();
    } catch (error) {
      cleanupError = error;
    }
    try {
      await coordinator.onRecoveryFailure?.call();
    } catch (error) {
      cleanupError = cleanupError == null
          ? error
          : BackupRecoveryException(cleanupError, error);
    }
    if (cleanupError != null) {
      throw BackupRecoveryException(failure, cleanupError);
    }
  }

  Future<String> _copyBackup(CommitAdmissionGuard guard) async {
    guard.check();
    final qaDir = qaDataDirOverride();
    final dbFile = qaDir == null
        ? await currentDatabaseFile()
        : File('${Directory(qaDir).path}/omnipass.db');

    if (!await dbFile.exists()) {
      throw Exception('数据库文件不存在');
    }

    final key = await DatabaseEncryptionService.getOrCreateKey();
    DatabaseEncryptionService.verifyEncryptedDatabase(dbFile, key);

    final backupDir = await _getBackupDir();
    final timestamp = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
    final backupPath =
        '${backupDir.path}/omnipass_v${AppDatabase.schemaVersionValue}_$timestamp.db';
    final stage = await backupDir.createTemp('.omnipass-backup-');
    final stagingFile = File(p.join(stage.path, 'candidate.db'));

    try {
      await dbFile.copy(stagingFile.path);
      await _verifyEncryptedCandidate(stagingFile, key);
      guard.check();
      await stagingFile.rename(backupPath);
      return backupPath;
    } finally {
      try {
        await stage.delete(recursive: true);
      } on FileSystemException {
        // A staging directory is never discovered as a managed backup.
      }
    }
  }

  Future<List<FileSystemEntity>> getBackups() =>
      _managedBackups().map((entry) => entry.file).toList();

  /// Includes old copies that failed restore validation so they can be deleted.
  Future<List<BackupManagementEntry>> getBackupManagementEntries() =>
      _managedBackups().toList();

  /// Recovery copies are selectable for restore, but are not ordinary backups
  /// for deletion, retention or automatic backup scheduling.
  Future<List<BackupRestoreCandidate>> getRestoreCandidates() async {
    final copies = await _preRestoreCopies();
    List<File> backups;
    try {
      backups = await _managedBackups()
          .where((entry) => entry.restorable)
          .map((entry) => entry.file)
          .toList();
    } on FileSystemException {
      // An unavailable custom backup volume must not hide local rollback copies.
      if (copies.isEmpty) rethrow;
      backups = const [];
    }
    return [
      for (final file in copies) (path: file.path, isPreRestore: true),
      for (final file in backups) (path: file.path, isPreRestore: false),
    ];
  }

  Future<List<File>> _preRestoreCopies() async {
    final key = await SecureStorageService.readStrict(
      DatabaseEncryptionService.databaseKeyName,
    );
    if (key == null) return [];
    final live = await _liveDatabasePaths();
    final candidates = <(File, DateTime)>[];
    for (final parent in live.map(p.dirname).toSet()) {
      final directory = Directory(parent);
      try {
        if (!await directory.exists()) continue;
        await for (final entry in directory.list(followLinks: false)) {
          if (entry is! File) continue;
          final time = _preRestoreTimestamp(entry.path);
          if (time != null &&
              await _isEncryptedBackupFile(entry, key, live) &&
              await _isRestorableBackup(entry, key)) {
            candidates.add((entry, time));
          }
        }
      } on FileSystemException {
        // Continue checking other known database locations.
      }
    }
    candidates.sort((a, b) {
      final time = b.$2.compareTo(a.$2);
      return time != 0 ? time : b.$1.path.compareTo(a.$1.path);
    });
    return candidates.map((entry) => entry.$1).toList();
  }

  Stream<BackupManagementEntry> _managedBackups() async* {
    final backupDir = await _getBackupDir();
    final candidates = <(File, DateTime)>[];
    await for (final entity in backupDir.list(followLinks: false)) {
      if (entity is! File) continue;
      final time = parseBackupTimestamp(entity.path);
      if (time != null) candidates.add((entity, time));
    }
    if (candidates.isEmpty) return;
    candidates.sort((a, b) {
      final time = b.$2.compareTo(a.$2);
      return time != 0 ? time : b.$1.path.compareTo(a.$1.path);
    });
    final key = await SecureStorageService.readStrict(
      DatabaseEncryptionService.databaseKeyName,
    );
    if (key == null) return;
    final live = await _liveDatabasePaths();
    for (final (file, _) in candidates) {
      if (await _isManagedBackup(file, key, live)) {
        yield (file: file, restorable: await _isRestorableBackup(file, key));
      }
    }
  }

  Future<List<String>> _liveDatabasePaths() async {
    final qaDir = qaDataDirOverride();
    if (qaDir != null) return [p.join(qaDir, 'omnipass.db')];
    return [
      p.join((await getApplicationDocumentsDirectory()).path, 'omnipass.db'),
      p.join(
        (await getApplicationSupportDirectory()).path,
        'OmniPass',
        'omnipass.db',
      ),
    ];
  }

  Future<bool> _isManagedBackup(
    File file,
    String key,
    List<String> live,
  ) async =>
      parseBackupTimestamp(file.path) != null &&
      await _isEncryptedBackupFile(file, key, live);

  Future<bool> _isEncryptedBackupFile(
    File file,
    String key,
    List<String> protectedPaths,
  ) async {
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await DatabaseEncryptionService.hasPlaintextHeader(file)) {
        return false;
      }
      for (final path in protectedPaths) {
        if (await File(path).exists() &&
            await FileSystemEntity.identical(path, file.path)) {
          return false;
        }
      }
      await requireSupportedBackupCandidate(file, key);
      return true;
    } catch (_) {
      // Invalid, unreadable or foreign files are outside backup management.
      return false;
    }
  }

  Future<bool> _isRestorableBackup(File backup, String key) async {
    Directory? check;
    try {
      check = await Directory.systemTemp.createTemp('omnipass-backup-check-');
      final candidate = File(p.join(check.path, 'candidate.db'));
      // Old versions need migration, and a backup may have a committed WAL.
      // Neither validation nor migration should modify the selected backup.
      await _checkBackupSnapshot(backup.path, candidate.path, key);
      return true;
    } catch (_) {
      return false;
    } finally {
      try {
        await check?.delete(recursive: true);
      } on FileSystemException {
        // A failed cleanup leaves only an isolated encrypted candidate.
      }
    }
  }

  static Future<void> _checkBackupSnapshot(
    String backupPath,
    String candidatePath,
    String key,
  ) => Isolate.run(() async {
    final candidate = File(candidatePath);
    snapshotEncryptedBackup(File(backupPath), candidate, key);
    await _verifyEncryptedCandidate(candidate, key);
  });

  static Future<void> _verifyEncryptedCandidate(
    File candidate,
    String key, {
    Future<void> Function(AppDatabase)? verifyAccount,
  }) async {
    if (await DatabaseEncryptionService.hasPlaintextHeader(candidate)) {
      throw StateError('备份暂存未加密，拒绝使用');
    }
    DatabaseEncryptionService.verifyEncryptedDatabase(candidate, key);
    await verifyDatabaseCandidate(candidate, key, verifyAccount: verifyAccount);
  }

  Future<File> _savePreRestoreCopy(File database, String key) async {
    final format = DateFormat('yyyyMMdd_HHmmss_SSS');
    var now = DateTime.now();
    while (true) {
      final stamp = format.format(now);
      final copy = File(
        p.join(database.parent.path, 'omnipass_before_restore_$stamp.db'),
      );
      try {
        await copy.create(exclusive: true);
      } on PathExistsException {
        now = now.add(const Duration(milliseconds: 1));
        continue;
      }
      try {
        await database.copy(copy.path);
        DatabaseEncryptionService.verifyEncryptedDatabase(copy, key);
        return copy;
      } catch (_) {
        try {
          await copy.delete();
        } on FileSystemException {
          // Keep the original copy failure as the restore error.
        }
        rethrow;
      }
    }
  }

  Future<void> _prunePreRestoreCopies(
    File saved,
    File selected,
    File database,
    String key,
  ) async {
    try {
      final protectedPaths = [
        ...await _liveDatabasePaths(),
        saved.path,
        selected.path,
        database.path,
      ];
      await for (final entry in saved.parent.list(followLinks: false)) {
        if (entry is! File ||
            _preRestoreTimestamp(entry.path) == null ||
            !await _isEncryptedBackupFile(entry, key, protectedPaths)) {
          continue;
        }
        try {
          await entry.delete();
        } on FileSystemException {
          // A failed retention cleanup cannot undo a successful restore.
        }
      }
    } catch (_) {
      // The pre-restore copy remains available if path resolution or listing fails.
    }
  }

  static CommitAdmissionGuard _sessionGuard(CommitAdmissionLease? lease) =>
      CommitAdmissionGuard(
        leases: [lease ?? SessionNotificationAction.captureBusinessLease()],
        ranges: const [],
        invalidLease: const ExpiredBusinessIntent(),
        invalidTime: const ExpiredBusinessIntent(),
      );

  /// 恢复备份
  Future<void> restoreBackup(
    String backupPath, {
    CommitAdmissionLease? sessionLease,
    BackupRestoreLogin? accountLogin,
    Future<void> Function()? beforeReplace,
  }) => _exclusive(() async {
    final guard = _sessionGuard(sessionLease);
    guard.check();
    // Capture the scope's coordinator for the entire operation.
    final coordinator = lifecycle;
    if (coordinator == null) {
      throw StateError('恢复必须配置数据库关闭、重开及读写验证协调器');
    }
    final backupFile = File(backupPath);
    if (!await backupFile.exists()) {
      throw const FileSystemException('备份文件不存在');
    }
    if (p.basename(backupFile.path) == 'omnipass.db.restore.tmp') {
      throw const FormatException('不能使用恢复暂存文件作为备份');
    }
    final key = await DatabaseEncryptionService.getOrCreateKey();
    await requireSupportedBackupCandidate(backupFile, key);

    final qaDir = qaDataDirOverride();
    final support = qaDir == null
        ? await getApplicationSupportDirectory()
        : Directory(qaDir);
    await support.create(recursive: true);
    final preflight = await support.createTemp('.omnipass-restore-');
    try {
      final candidate = File(p.join(preflight.path, 'candidate.db'));
      snapshotEncryptedBackup(backupFile, candidate, key);
      await _verifyEncryptedCandidate(
        candidate,
        key,
        verifyAccount: accountLogin == null
            ? null
            : (database) async {
                guard.check();
                final user = await database.getUserByUsername(
                  accountLogin.username,
                );
                if (user == null ||
                    !AuthService(database).verifyPassword(
                      accountLogin.password,
                      user.passwordHash,
                    ) ||
                    await SecureStorageService.read(
                          'registration_pending:${user.id}',
                        ) !=
                        null) {
                  throw const BackupRestoreLoginUnavailable();
                }
              },
      );

      // Only a verified candidate may fence trust. The durable fence must
      // still precede resolving a path that could relocate the legacy live DB.
      guard.check();
      await TrustLifecycle.beginRestore();
      guard.check();
      final dbFile = qaDir == null
          ? await currentDatabaseFile()
          : File(p.join(qaDir, 'omnipass.db'));
      await _restoreBackup(
        coordinator,
        dbFile,
        backupFile,
        candidate,
        key,
        checkAdmission: guard.check,
        beforeReplace: beforeReplace,
      );
    } finally {
      try {
        await preflight.delete(recursive: true);
      } on FileSystemException {
        // This isolated, encrypted directory is never opened by startup.
      }
    }
  });

  Future<void> _restoreBackup(
    BackupDatabaseLifecycle coordinator,
    File dbFile,
    File backupFile,
    File candidate,
    String key, {
    required void Function() checkAdmission,
    Future<void> Function()? beforeReplace,
  }) async {
    final stagingFile = File('${dbFile.path}.restore.tmp');
    if (await stagingFile.exists() &&
        await FileSystemEntity.identical(backupFile.path, stagingFile.path)) {
      throw const FormatException('不能使用恢复暂存文件作为备份');
    }
    // A killed preflight can leave a sidecar from the previous candidate.
    const stagingSuffixes = ['', '-wal', '-shm', '-journal'];
    for (final suffix in stagingSuffixes) {
      final stale = File('${stagingFile.path}$suffix');
      if (await stale.exists()) await stale.delete();
    }

    DatabaseRestoreFiles? restoreFiles;
    File? preRestoreCopy;
    try {
      try {
        await candidate.rename(stagingFile.path);
      } on FileSystemException {
        // A legacy live DB can be on a different volume than app support.
        // Finish staging next to the live DB before checkpoint or replacement.
        await candidate.copy(stagingFile.path);
        DatabaseEncryptionService.verifyEncryptedDatabase(stagingFile, key);
      }
      final handle = await stagingFile.open(mode: FileMode.append);
      try {
        await handle.flush();
      } finally {
        await handle.close();
      }
      checkAdmission();
      try {
        await coordinator.checkpointAndClose();
        checkAdmission();
        await beforeReplace?.call();
        checkAdmission();

        if (await dbFile.exists()) {
          preRestoreCopy = await _savePreRestoreCopy(dbFile, key);
        }

        checkAdmission();
        restoreFiles = await DatabaseRestoreFiles.begin(dbFile);
        await restoreFiles.install(stagingFile, checkAdmission: checkAdmission);
        checkAdmission();
        // The file swap is the admission boundary. Rebuilding the app graph
        // and logging out intentionally invalidate the initiating session.
        await coordinator.reopenAndVerify();
        await coordinator.afterRestore?.call();
        await TrustLifecycle.completeRestore();
        await EquityCatalogService.separateRestoredCatalog(_context);
      } catch (operationError, stack) {
        try {
          if (restoreFiles != null) {
            await (coordinator.discardConnection ??
                coordinator.checkpointAndClose)();
            await restoreFiles.rollback();
          }
          await coordinator.reopenAndVerify();
          await coordinator.finishMaintenance?.call();
        } catch (recoveryError) {
          final failure = BackupRecoveryException(
            operationError,
            recoveryError,
          );
          await _failClosed(coordinator, failure);
          throw failure;
        }
        Error.throwWithStackTrace(operationError, stack);
      }
      // Commit point: verified candidate + cleared session. From here cleanup
      // may partially delete the saved set, so rollback is no longer safe.
      // A finalization error must latch failure, not strand active maintenance
      // or report success. Preserve any remaining originals for manual repair.
      try {
        await restoreFiles.commit();
        await restoreFiles.finish();
        await coordinator.finishMaintenance?.call();
      } catch (error) {
        final failure = BackupRestoreFinalizationException(error);
        await _failClosed(coordinator, failure);
        throw failure;
      }
      // Keep retention serialized with restore so a later restore cannot
      // publish a new rollback copy while this one is pruning.
      if (preRestoreCopy != null) {
        await _prunePreRestoreCopies(preRestoreCopy, backupFile, dbFile, key);
      }
    } finally {
      restoreFiles?.release();
      for (final suffix in stagingSuffixes) {
        final file = File('${stagingFile.path}$suffix');
        if (await file.exists()) await file.delete();
      }
    }
  }

  /// 删除备份
  Future<void> deleteBackup(
    String backupPath, {
    CommitAdmissionLease? sessionLease,
  }) => _exclusive(() async {
    final guard = _sessionGuard(sessionLease);
    guard.check();
    final file = File(backupPath);
    final backupDir = await _getBackupDir();
    final key = await SecureStorageService.readStrict(
      DatabaseEncryptionService.databaseKeyName,
    );
    if (key == null ||
        !await file.parent.exists() ||
        !await FileSystemEntity.identical(file.parent.path, backupDir.path) ||
        !await _isManagedBackup(file, key, await _liveDatabasePaths())) {
      throw StateError('只能删除当前备份目录中已识别的 OmniPass 备份');
    }
    guard.check();
    await file.delete();
  });

  /// 获取备份文件大小
  Future<int> getBackupSize(String backupPath) async {
    final file = File(backupPath);
    if (await file.exists()) {
      return await file.length();
    }
    return 0;
  }

  // ===== 自动备份 =====

  String get _autoBackupEnabledKey => _context.prefsKey('auto_backup_enabled');
  static const Duration autoBackupInterval = Duration(days: 7);

  Future<bool> isAutoBackupEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_autoBackupEnabledKey) ?? true;
  }

  Future<void> setAutoBackupEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await persistPreference(
      prefs,
      () => prefs.setBool(_autoBackupEnabledKey, value),
    );
  }

  /// 最近一次通过恢复验证的备份时间。
  Future<DateTime?> lastBackupTime() async {
    await for (final backup in _managedBackups()) {
      if (backup.restorable) return parseBackupTimestamp(backup.file.path);
    }
    return null;
  }

  static DateTime? _preRestoreTimestamp(String path) {
    final match = _preRestoreName.firstMatch(p.basename(path));
    return match == null ? null : parseBackupTimestamp('omnipass_${match[1]}');
  }

  /// 从备份文件名解析时间（纯函数）。
  static DateTime? parseBackupTimestamp(String path) {
    final match = _backupName.firstMatch(p.basename(path));
    if (match == null) return null;
    final stamp = List.generate(6, (i) => int.parse(match.group(i + 1)!));
    final date = DateTime(
      stamp[0],
      stamp[1],
      stamp[2],
      stamp[3],
      stamp[4],
      stamp[5],
    );
    return [
          date.year,
          date.month,
          date.day,
          date.hour,
          date.minute,
          date.second,
        ].asMap().entries.every((entry) => entry.value == stamp[entry.key])
        ? date
        : null;
  }

  /// 是否需要自动备份（纯函数）。
  static bool shouldAutoBackup({
    required DateTime? lastBackupAt,
    required DateTime now,
    Duration interval = autoBackupInterval,
  }) => lastBackupAt == null || now.difference(lastBackupAt) >= interval;

  /// 启动时调用：到期自动备份；失败静默（不打扰用户）。
  Future<String?> maybeAutoBackup() async {
    final lease = SessionNotificationAction.captureBusinessLease();
    try {
      if (!await isAutoBackupEnabled()) return null;
      final last = await lastBackupTime();
      if (!shouldAutoBackup(lastBackupAt: last, now: DateTime.now())) {
        return null;
      }
      final result = await createBackup(
        sessionLease: lease,
      ).timeout(const Duration(seconds: 10));
      _sessionGuard(lease).check();
      await (await SharedPreferences.getInstance()).remove(
        _context.prefsKey('auto_backup_failed'),
      );
      return result;
    } catch (_) {
      try {
        _sessionGuard(lease).check();
        await (await SharedPreferences.getInstance()).setBool(
          _context.prefsKey('auto_backup_failed'),
          true,
        );
      } catch (_) {
        /* Settings will still show the last verified backup time. */
      }
      return null;
    }
  }

  /// 格式化文件大小
  String formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
