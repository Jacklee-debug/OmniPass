import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 数据库文件位置（plan 二期第一阶段）。
///
/// 目标：库不再直接躺在「文稿」根目录，而是放在系统应用支持目录下的
/// `OmniPass/omnipass.db`；「文稿」里只留用户主动导出的文件。
///
/// 迁移规则（宁可不用新位置，也不能丢数据）：
/// 有 WAL、日志或恢复状态的旧库继续在原位打开，由数据库先恢复。
/// 独立主文件在同目录暂存，完整写入后通过 rename 发布。
Future<File> resolveDatabaseFile({
  required Directory documentsDir,
  required Directory supportDir,
  void Function(String message)? log,
}) async {
  final target = File(p.join(supportDir.path, 'OmniPass', 'omnipass.db'));
  final targetExists = await target.exists();
  if ((targetExists && await target.length() > 0) ||
      await _hasRecoveryMarkers(target)) {
    return target;
  }
  if (await _hasDatabaseSidecars(target, requireContent: true)) {
    throw StateError('新库主文件为空或缺失，但仍有数据库日志。已保留文件供恢复');
  }

  final legacy = File(p.join(documentsDir.path, 'omnipass.db'));
  if (targetExists) {
    if ((await legacy.exists() && await legacy.length() > 0) ||
        await _hasRecoveryFiles(legacy)) {
      // An empty unmarked target has no committed data. Keep both files and
      // let the regular startup verifier open the authoritative legacy set.
      log?.call('发现空迁移目标，继续使用旧库及其恢复文件');
      return legacy;
    }
    return target;
  }
  if (await _hasRecoveryFiles(legacy)) return legacy;
  if (!await legacy.exists()) {
    await target.parent.create(recursive: true);
    return target;
  }

  Directory? staging;
  try {
    await target.parent.create(recursive: true);
    staging = await target.parent.createTemp('.relocate-');
    final candidate = File(p.join(staging.path, 'omnipass.db'));
    final source = await legacy.stat();
    if (source.size == 0) return legacy;
    await legacy.copy(candidate.path);
    final after = await legacy.stat();
    if (source.size != await candidate.length() ||
        after.size != source.size ||
        after.modified != source.modified ||
        await _hasRecoveryFiles(legacy)) {
      log?.call('数据库迁移时源文件发生变化，继续使用旧位置');
      return legacy;
    }
    final handle = await candidate.open(mode: FileMode.append);
    try {
      await handle.flush();
    } finally {
      await handle.close();
    }
    await candidate.rename(target.path);
  } on FileSystemException catch (error) {
    log?.call('数据库迁移失败，继续使用旧位置：$error');
    return legacy;
  } finally {
    try {
      await staging?.delete(recursive: true);
    } on FileSystemException {
      // 暂存路径不参与后续启动选库。
    }
  }
  final stamp = _stamp(DateTime.now());
  final archived = File(
    p.join(documentsDir.path, 'omnipass.db.migrated-$stamp'),
  );
  try {
    if (!await archived.exists()) await legacy.rename(archived.path);
  } on FileSystemException catch (error) {
    log?.call('新库已发布，旧文件留在原位：$error');
  }
  return target;
}

String _stamp(DateTime now) =>
    '${now.year}${now.month.toString().padLeft(2, '0')}'
    '${now.day.toString().padLeft(2, '0')}';

Future<bool> _hasRecoveryFiles(File file) async =>
    await _hasRecoveryMarkers(file) || await _hasDatabaseSidecars(file);

Future<bool> _hasDatabaseSidecars(
  File file, {
  bool requireContent = false,
}) async {
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final sidecar = File('${file.path}$suffix');
    if (await sidecar.exists() &&
        (!requireContent || await sidecar.length() > 0)) {
      return true;
    }
  }
  return false;
}

Future<bool> _hasRecoveryMarkers(File file) async {
  for (final suffix in const [
    '.restore-state',
    '.restore-old',
    '-wal.restore-old',
    '-shm.restore-old',
    '.plaintext-backup',
    '.encrypted.tmp',
  ]) {
    if (await File('${file.path}$suffix').exists()) return true;
  }
  return false;
}

final _processDatabaseFiles = <(String, String), Future<File>>{};

/// Pin the database choice for the lifetime of the application directories.
/// Backups and reopens must not relocate a database already in use.
Future<File> currentDatabaseFile() async {
  final documents = await getApplicationDocumentsDirectory();
  final support = await getApplicationSupportDirectory();
  final key = (documents.absolute.path, support.absolute.path);
  final pending = _processDatabaseFiles.putIfAbsent(
    key,
    () => resolveDatabaseFile(
      documentsDir: documents,
      supportDir: support,
      log: debugPrint,
    ),
  );
  try {
    return await pending;
  } catch (_) {
    if (identical(_processDatabaseFiles[key], pending)) {
      _processDatabaseFiles.remove(key);
    }
    rethrow;
  }
}
