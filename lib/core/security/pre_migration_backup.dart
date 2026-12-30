import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:shared_preferences/shared_preferences.dart';

import '../qa_data_dir.dart';

/// 升级前自动留档。
///
/// 库的结构版本比程序旧时，drift 会在打开后执行 `onUpgrade`。迁移本身有测试，
/// 但一旦某次迁移在真实数据上出错，用户最多只能回到 7 天前的那份自动备份。
/// 这里在迁移**之前**把加密库按字节复制一份，代价是几百 KB 到几 MB。
///
/// 只做复制，不改任何东西：复制失败、目录不可写都只记一条日志，绝不阻断启动——
/// 备份是保险，不是前置条件。
class PreMigrationBackup {
  PreMigrationBackup._();

  /// 最多保留几份升级前留档（每份通常 < 5 MB）。
  static const int maxCopies = 5;

  /// 与备份服务同一个目录：用户在设置里改过备份位置就跟着改，否则用「文稿/omnipass_backups」。
  /// 这里不依赖 BackupService，避免 database ↔ backup 互相 import。
  static const String _legacyDirOverrideKey = 'flutter.backup_dir_override';

  static Future<Directory> resolveBackupDirectory() async {
    final prefs = await SharedPreferences.getInstance();
    final override = prefs.getString(_legacyDirOverrideKey);
    final qa = qaDataDirOverride();
    final base = qa ?? (await getApplicationDocumentsDirectory()).path;
    final dir = Directory(
      (override != null && override.isNotEmpty)
          ? override
          : p.join(base, 'omnipass_backups'),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static final RegExp _namePattern = RegExp(
    r'^omnipass_premigration_v(\d+)_to_v(\d+)_(\d{8}_\d{6}_\d{3})\.db$',
  );

  static String nameFor(int from, int to, DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${at.year}${two(at.month)}${two(at.day)}_'
        '${two(at.hour)}${two(at.minute)}${two(at.second)}_'
        '${at.millisecond.toString().padLeft(3, '0')}';
    return 'omnipass_premigration_v${from}_to_v${to}_$stamp.db';
  }

  /// 打开前入口：读出库里的结构版本，落后于 [targetVersion] 就先留档。
  ///
  /// 只读打开、读完即关；任何异常都向上抛给调用方吞掉（留档失败不该拦住启动）。
  /// 明文老库（还没加密的历史版本）直接跳过——它会被加密流程整体处理。
  static Future<File?> beforeUpgrade({
    required File database,
    required String encryptionKey,
    required int targetVersion,
    Directory? backupDir,
  }) async {
    if (!await database.exists() || await database.length() == 0) return null;
    final head = await database.openRead(0, 16).first;
    if (String.fromCharCodes(head) == 'SQLite format 3\u0000') return null;

    final probe = sqlite.sqlite3.open(database.path, mode: sqlite.OpenMode.readOnly);
    final int stored;
    try {
      probe.execute(
        "PRAGMA key = '${encryptionKey.replaceAll("'", "''")}';",
      );
      final rows = probe.select('PRAGMA user_version;');
      stored = rows.isEmpty ? 0 : rows.first.values.first as int;
    } finally {
      probe.close();
    }
    return runIfNeeded(
      database: database,
      storedVersion: stored,
      targetVersion: targetVersion,
      backupDir: backupDir ?? await resolveBackupDirectory(),
    );
  }

  /// 需要留档时复制并返回副本；不需要（版本已是最新、库不存在或为空）返回 null。
  static Future<File?> runIfNeeded({
    required File database,
    required int storedVersion,
    required int targetVersion,
    required Directory backupDir,
    DateTime Function()? clock,
  }) async {
    if (storedVersion <= 0 || storedVersion >= targetVersion) return null;
    if (!await database.exists()) return null;
    final length = await database.length();
    if (length == 0) return null;

    if (!await backupDir.exists()) {
      await backupDir.create(recursive: true);
    }

    final copy = File(
      p.join(
        backupDir.path,
        nameFor(storedVersion, targetVersion, (clock ?? DateTime.now)()),
      ),
    );
    await database.copy(copy.path);

    // WAL 模式下只拷主文件会丢掉最近提交的事务；边车文件存在就一并带上。
    for (final suffix in const ['-wal', '-shm']) {
      final sidecar = File('${database.path}$suffix');
      if (await sidecar.exists()) {
        await sidecar.copy('${copy.path}$suffix');
      }
    }

    await prune(backupDir);
    return copy;
  }

  /// 只删本类生成的留档，按时间戳保留最新的 [maxCopies] 份。
  static Future<void> prune(Directory backupDir) async {
    if (!await backupDir.exists()) return;
    final copies = <(DateTime, File)>[];
    await for (final entity in backupDir.list()) {
      if (entity is! File) continue;
      final match = _namePattern.firstMatch(p.basename(entity.path));
      if (match == null) continue;
      final stamp =
          '${match.group(3)!.substring(0, 4)}-'
          '${match.group(3)!.substring(4, 6)}-'
          '${match.group(3)!.substring(6, 8)}T'
          '${match.group(3)!.substring(9, 11)}:'
          '${match.group(3)!.substring(11, 13)}:'
          '${match.group(3)!.substring(13, 15)}.'
          '${match.group(3)!.substring(16)}';
      final at = DateTime.tryParse(stamp);
      if (at == null) continue;
      copies.add((at, entity));
    }
    copies.sort((a, b) => b.$1.compareTo(a.$1));
    for (final (_, file) in copies.skip(maxCopies)) {
      try {
        await file.delete();
      } on FileSystemException {
        // 删不掉就留着，不影响启动。
      }
    }
  }
}
