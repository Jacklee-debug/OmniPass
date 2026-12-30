import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:omnipass/core/security/database_restore_files.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/database/database_verification.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

const _key = 'synthetic-restore-file-set-key';

/// 造一个「真实应用 schema + fixture 表」的加密库。
///
/// 恢复校验要求候选库具备完整应用表结构（2026-10-28 验收 F2），
/// 所以这里不能再用只有一张表的简化 fixture。
///
/// `wal: true` 时返回**仍然打开**的连接，让调用方在 `-wal` 存在时复制文件集，
/// 复制完再 close。
Future<sqlite.Database?> _seedAppDb(
  File file, {
  required String marker,
  bool wal = false,
}) async {
  final db = AppDatabase.test(
    NativeDatabase(
      file,
      setup: (raw) => DatabaseEncryptionService.applyKey(raw, _key),
    ),
  );
  try {
    await db.select(db.users).get(); // 触发 migrate 建齐所有表
    await db.customStatement('CREATE TABLE fixture(value TEXT)');
  } finally {
    await db.close();
  }
  final raw = sqlite.sqlite3.open(file.path);
  DatabaseEncryptionService.applyKey(raw, _key);
  if (wal) {
    raw.execute('PRAGMA journal_mode=WAL');
    raw.execute('PRAGMA wal_autocheckpoint=0');
  }
  raw.execute('INSERT INTO fixture VALUES(?)', [marker]);
  if (wal) return raw;
  raw.close();
  return null;
}

void main() {
  late Directory root;
  late File main;
  late File candidate;

  setUp(() async {
    root = await createTestDirectory('restore-file-set-');
    main = File('${root.path}/main.db');
    candidate = File('${root.path}/candidate.db');
    // 用真实 schema 造库，再复制 WAL 文件集模拟进程终止（未 checkpoint）。
    final live = File('${root.path}/writer.db');
    final writer = await _seedAppDb(
      live,
      marker: 'original-in-wal',
      wal: true,
    );
    try {
      for (final suffix in DatabaseRestoreFiles.suffixes) {
        final source = File('${live.path}$suffix');
        if (await source.exists()) {
          await source.copy('${main.path}$suffix');
        }
      }
    } finally {
      writer?.close();
    }
    await _seedAppDb(candidate, marker: 'candidate');
  });

  tearDown(() async => root.delete(recursive: true));

  String readValue() {
    final reader = sqlite.sqlite3.open(main.path);
    try {
      DatabaseEncryptionService.applyKey(reader, _key);
      return reader.select('SELECT value FROM fixture').single['value']
          as String;
    } finally {
      reader.close();
    }
  }

  for (var moved = 0; moved <= 4; moved++) {
    test(
      'startup rolls pending restore back after $moved install steps',
      () async {
        final intent = await DatabaseRestoreFiles.begin(main);
        try {
          for (final suffix in DatabaseRestoreFiles.suffixes.take(moved)) {
            await File(
              '${main.path}$suffix',
            ).rename('${main.path}$suffix.restore-old');
          }
          if (moved == 4) await candidate.rename(main.path);
        } finally {
          // Emulate a new process, which has no in-memory live coordinator.
          intent.release();
        }
        await DatabaseEncryptionService.ensureEncryptedDatabase(main, _key);
        expect(readValue(), 'original-in-wal');
        expect(await File('${main.path}.restore-state').exists(), isFalse);
        await DatabaseEncryptionService.ensureEncryptedDatabase(main, _key);
        expect(readValue(), 'original-in-wal');
      },
    );
  }

  test('startup resumes an interrupted rollback without mixing WAL', () async {
    final intent = await DatabaseRestoreFiles.begin(main);
    try {
      await intent.install(candidate);
      // Rollback restored only main before interruption; WAL remains saved.
      await main.delete();
      await File('${main.path}.restore-old').rename(main.path);
    } finally {
      intent.release();
    }
    await DatabaseEncryptionService.ensureEncryptedDatabase(main, _key);
    expect(readValue(), 'original-in-wal');
  });

  for (final partialCleanup in [false, true]) {
    test(
      'committed restore keeps candidate, partial cleanup=$partialCleanup',
      () async {
        final intent = await DatabaseRestoreFiles.begin(main);
        try {
          await intent.install(candidate);
          await intent.commit();
          if (partialCleanup) await File('${main.path}.restore-old').delete();
        } finally {
          intent.release();
        }
        await DatabaseEncryptionService.ensureEncryptedDatabase(main, _key);
        expect(readValue(), 'candidate');
        for (final suffix in DatabaseRestoreFiles.suffixes) {
          expect(
            await File('${main.path}$suffix.restore-old').exists(),
            isFalse,
          );
        }
        expect(await File('${main.path}.restore-state').exists(), isFalse);
      },
    );
  }

  test('damaged restore intent fails closed and preserves files', () async {
    final before = await main.readAsBytes();
    await File(
      '${main.path}.restore-state',
    ).writeAsString('{"version":1,"committed":false,"originals":["../other"]}');
    await expectLater(
      DatabaseRestoreFiles.recover(main),
      throwsFormatException,
    );
    expect(await main.readAsBytes(), before);
    expect(await File('${main.path}-wal').exists(), isTrue);
  });

  test(
    'application preflight rejects quick-check-valid incompatible copy',
    () async {
      // 用「只有一张表但 userVersion 相同」的库模拟不兼容副本：
      // quick_check 通过，但缺应用表结构。
      await candidate.delete();
      final db = sqlite.sqlite3.open(candidate.path);
      try {
        DatabaseEncryptionService.applyKey(db, _key);
        db.execute('CREATE TABLE fixture(value TEXT)');
        db.execute("INSERT INTO fixture VALUES('candidate')");
        db.userVersion = AppDatabase.schemaVersionValue;
      } finally {
        db.close();
      }
      DatabaseEncryptionService.verifyEncryptedDatabase(candidate, _key);
      await expectLater(
        verifyDatabaseCandidate(candidate, _key),
        throwsA(anything),
      );
      expect(readValue(), 'original-in-wal');
      expect(await File('${main.path}.restore-state').exists(), isFalse);
    },
  );
}
