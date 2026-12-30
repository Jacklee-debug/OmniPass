import 'dart:io';

import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'secure_storage_service.dart';
import 'database_restore_files.dart';
import '../../database/database_verification.dart';

class DatabaseEncryptionService {
  DatabaseEncryptionService._();

  static const databaseKeyName = 'database_encryption_key';
  static const _sqliteFileHeader = 'SQLite format 3\u0000';

  static Future<String> getOrCreateKey() =>
      SecureStorageService.getOrCreateKey(databaseKeyName);

  static void applyKey(sqlite.Database database, String key) {
    if (database.select('PRAGMA cipher;').isEmpty) {
      throw StateError(
        'SQLite encryption support is unavailable; refusing to open an unencrypted database',
      );
    }
    database.execute("PRAGMA key = '${escapeSqlLiteral(key)}';");
    // 与加密 stage 对齐：临时对象走内存，避免明文临时页落盘（真机实测容量）。
    // 容错：空/未初始化文件上这些 PRAGMA 报 NOTADB，不影响后续建库。
    try {
      database.execute('PRAGMA temp_store=MEMORY');
      database.execute('PRAGMA cache_size=-256');
    } catch (_) {
      // best-effort 加固，失败不阻断连接建立。
    }
  }

  static String escapeSqlLiteral(String value) => value.replaceAll("'", "''");

  static Future<bool> hasPlaintextHeader(File file) async {
    final bytes = <int>[];
    await for (final chunk in file.openRead(0, 16)) {
      bytes.addAll(chunk);
    }
    return String.fromCharCodes(bytes) == _sqliteFileHeader;
  }

  static Future<void> ensureEncryptedDatabase(File file, String key) async {
    final cipherProbe = sqlite.sqlite3.openInMemory();
    try {
      if (cipherProbe.select('PRAGMA cipher;').isEmpty) {
        throw StateError(
          'SQLite encryption support is unavailable; refusing to open an unencrypted database',
        );
      }
    } finally {
      cipherProbe.close();
    }

    final plaintextBackup = File('${file.path}.plaintext-backup');

    // 启动时恢复「中断的恢复流程」：原库已改名、候选尚未安装。
    // 若不处理，重启会打开一个新空库，用户看到账号和资产消失。
    // 审计 P1（2026-10-27）：committed 分支必须先验证候选库，
    // 通过后才删除 .restore-old；否则损坏候选会让原库先被销毁。
    await DatabaseRestoreFiles.recover(
      file,
      verifyInstalled: (candidate) async {
        // P1（2026-10-28 验收 F2）：0 字节不能按「首次启动新库」放行。
        // SQLite 会把空文件当新库打开，quick_check 也会返回 ok。
        if (await candidate.length() == 0) {
          throw StateError('已提交的恢复候选为 0 字节，拒绝清理原库');
        }
        if (await hasPlaintextHeader(candidate)) {
          // 明文候选（旧版本升级场景）：普通打开 + 结构检查。
          final db = sqlite.sqlite3.open(candidate.path);
          try {
            final check = db.select('PRAGMA quick_check;');
            if (check.isEmpty || check.first.values.first != 'ok') {
              throw StateError('候选库 quick_check 失败');
            }
          } finally {
            db.close();
          }
          // 应用表结构 + 读写验证（缺表的库 SQLite 内部仍完整）。
          await verifyDatabaseCandidateStructure(candidate, key: null);
        } else {
          verifyEncryptedDatabase(candidate, key);
          await verifyDatabaseCandidateStructure(candidate, key: key);
        }
      },
    );

    // 关键：绝不能无条件删除 -wal/-shm。
    // WAL 模式下已提交但尚未 checkpoint 的记录就在 -wal 中，
    // 删除会让已提交数据消失，而 quick_check 仍可能通过。
    // 加密库正常启动时交给 SQLite 自己 recover/checkpoint；
    // 只有下面的明文迁移路径才清理明文 sidecar。

    if (!await file.exists() && await plaintextBackup.exists()) {
      await plaintextBackup.rename(file.path);
    }

    if (!await file.exists() || await file.length() == 0) return;

    if (!await hasPlaintextHeader(file)) {
      verifyEncryptedDatabase(file, key);
      if (await plaintextBackup.exists()) await plaintextBackup.delete();
      final staleSnapshot = File('${file.path}.encrypted.tmp');
      if (await staleSnapshot.exists()) await staleSnapshot.delete();
      return;
    }

    final snapshot = File('${file.path}.encrypted.tmp');
    if (await snapshot.exists()) await snapshot.delete();

    try {
      final source = sqlite.sqlite3.open(file.path);
      try {
        source.execute("VACUUM INTO '${escapeSqlLiteral(snapshot.path)}';");
      } finally {
        source.close();
      }

      final encryptedSnapshot = sqlite.sqlite3.open(snapshot.path);
      try {
        encryptedSnapshot.execute("PRAGMA rekey = '${escapeSqlLiteral(key)}';");
      } finally {
        encryptedSnapshot.close();
      }

      verifyEncryptedDatabase(snapshot, key);
      if (await plaintextBackup.exists()) {
        throw StateError(
          'A previous plaintext database backup exists; refusing to overwrite it',
        );
      }

      final originalPath = file.path;
      await file.rename(plaintextBackup.path);
      _chmod0600(plaintextBackup.path); // 明文副本 0600（防其他进程/备份读取）
      _chmod0600(snapshot.path); // 加密快照 0600
      try {
        await snapshot.rename(file.path);
        await plaintextBackup.delete();
        // VACUUM INTO 已经包含 WAL 内容；此时明文 sidecar 是明文数据，必须清掉。
        for (final suffix in const ['-wal', '-shm']) {
          final sidecar = File('$originalPath$suffix');
          if (await sidecar.exists()) await sidecar.delete();
        }
      } catch (_) {
        if (!await file.exists() && await plaintextBackup.exists()) {
          await plaintextBackup.rename(file.path);
        }
        rethrow;
      }
    } catch (_) {
      if (await snapshot.exists()) await snapshot.delete();
      rethrow;
    }
  }

  static void _chmod0600(String path) {
    try {
      Process.runSync('chmod', ['600', path]);
    } catch (_) {
      // chmod 失败不阻断迁移（沙箱测试环境限制；生产环境正常）。
    }
  }

  static void verifyEncryptedDatabase(File file, String key) {
    final database = sqlite.sqlite3.open(file.path);
    try {
      applyKey(database, key);
      final check = database.select('PRAGMA quick_check;');
      if (check.isEmpty || check.first.values.first != 'ok') {
        throw StateError('Encrypted database verification failed');
      }
    } finally {
      database.close();
    }
  }
}
