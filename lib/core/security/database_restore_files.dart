import 'dart:convert';
import 'dart:io';

/// Durable file-set intent. Until commit, startup restores the original set;
/// after commit, startup only finishes deletion of saved originals. A live
/// restore bypasses startup recovery while its coordinator verifies the file.
/// File.flush + same-directory rename is used; hardware power-loss durability
/// still depends on the platform filesystem.
final class DatabaseRestoreFiles {
  DatabaseRestoreFiles._(this.database, this.originals, this.committed);

  final File database;
  final List<String> originals;
  bool committed;
  static const suffixes = ['', '-wal', '-shm'];
  static final _live = <String>{};
  File get _intent => File('${database.path}.restore-state');

  static Future<DatabaseRestoreFiles> begin(File database) async {
    if (_live.contains(database.absolute.path) ||
        await File('${database.path}.restore-state').exists()) {
      throw StateError('存在未完成的数据库恢复，拒绝覆盖');
    }
    final originals = <String>[];
    for (final suffix in suffixes) {
      if (await File('${database.path}$suffix.restore-old').exists()) {
        throw StateError('存在未完成恢复的原数据库文件，拒绝覆盖');
      }
      if (await File('${database.path}$suffix').exists()) originals.add(suffix);
    }
    final state = DatabaseRestoreFiles._(database, originals, false);
    _live.add(database.absolute.path);
    try {
      await state._write();
      return state;
    } catch (_) {
      state.release();
      rethrow;
    }
  }

  Future<void> _write() async {
    final temp = File('${_intent.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'version': 1,
        'committed': committed,
        'originals': originals,
      }),
      flush: true,
    );
    await temp.rename(_intent.path);
  }

  Future<void> install(File candidate, {void Function()? checkAdmission}) async {
    for (final suffix in originals) {
      final original = File('${database.path}$suffix');
      checkAdmission?.call();
      await original.rename('${original.path}.restore-old');
    }
    checkAdmission?.call();
    await candidate.rename(database.path);
  }

  Future<void> commit() async {
    committed = true;
    try {
      await _write();
    } catch (_) {
      committed = false;
      rethrow;
    }
  }

  /// Idempotent after interruption at any file rename. Missing saved files in
  /// the original set mean either not moved yet or already restored.
  Future<void> rollback() async {
    if (committed) throw StateError('恢复已提交，不能回滚');
    for (final suffix in suffixes) {
      final target = File('${database.path}$suffix');
      final saved = File('${target.path}.restore-old');
      if (await saved.exists()) {
        if (await target.exists()) await target.delete();
        await saved.rename(target.path);
      } else if (!originals.contains(suffix) && await target.exists()) {
        await target.delete();
      }
    }
    await _clearIntent();
  }

  Future<void> finish() async {
    if (!committed) throw StateError('恢复尚未提交');
    for (final suffix in suffixes) {
      final saved = File('${database.path}$suffix.restore-old');
      if (await saved.exists()) await saved.delete();
    }
    await _clearIntent();
  }

  Future<void> _clearIntent() async {
    final temp = File('${_intent.path}.tmp');
    if (await temp.exists()) await temp.delete();
    if (await _intent.exists()) await _intent.delete();
  }

  void release() => _live.remove(database.absolute.path);

  static Future<void> recover(
    File database, {
    Future<void> Function(File candidate)? verifyInstalled,
  }) async {
    if (_live.contains(database.absolute.path)) return;
    final intent = File('${database.path}.restore-state');
    DatabaseRestoreFiles? state;
    if (await intent.exists()) {
      final dynamic data = jsonDecode(await intent.readAsString());
      if (data is! Map ||
          data['version'] != 1 ||
          data['committed'] is! bool ||
          data['originals'] is! List ||
          (data['originals'] as List).any((s) => !suffixes.contains(s)) ||
          (data['originals'] as List).toSet().length !=
              (data['originals'] as List).length) {
        throw const FormatException('恢复状态损坏，保留文件并拒绝自动打开');
      }
      state = DatabaseRestoreFiles._(
        database,
        List<String>.from(data['originals'] as List),
        data['committed'] as bool,
      );
    } else if (await File('${database.path}.restore-old').exists()) {
      // Legacy restores had no commit marker. Conservatively return to the
      // original; never attach its saved WAL to an installed candidate.
      final hasCandidate = await database.exists();
      final originals = <String>[''];
      for (final suffix in suffixes.skip(1)) {
        if (await File('${database.path}$suffix.restore-old').exists() ||
            (!hasCandidate && await File('${database.path}$suffix').exists())) {
          originals.add(suffix);
        }
      }
      state = DatabaseRestoreFiles._(database, originals, false);
      await state._write();
    } else {
      // A sidecar without its main file/intent cannot safely be assigned to a
      // generation. Preserve it for recovery instead of silently mixing sets.
      for (final suffix in suffixes.skip(1)) {
        if (await File('${database.path}$suffix.restore-old').exists()) {
          throw StateError('发现归属不明的恢复 sidecar，拒绝自动打开');
        }
      }
    }
    if (state == null) return;
    if (state.committed) {
      if (!await database.exists()) throw StateError('已提交恢复缺少数据库');
      // 审计 P1（2026-10-27）：必须在删除保留原库之前验证候选库。
      // 原实现只检查主文件存在就 finish()，候选损坏时会先丢掉 .restore-old，
      // 之后 ensureEncryptedDatabase 才发现打不开，原库已无法回滚。
      if (verifyInstalled != null) {
        try {
          await verifyInstalled(database);
        } catch (e) {
          // 保留 .restore-old 与状态文件供人工恢复。不自动 rollback：
          // 回滚要求旧文件集完整，此路径可能已部分清理。
          throw StateError('已提交的恢复候选库验证失败，已保留原库备份: $e');
        }
      }
      await state.finish();
    } else {
      await state.rollback();
    }
  }
}
