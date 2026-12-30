// ignore_for_file: avoid_print
// Synthetic native capability preflight only; not product stage/TDD acceptance.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/database_encryption_service.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/temp_workspace.dart';

const _sentinel = 'DATA10_PUBLIC_SYNTHETIC_SENTINEL_';
final _padding = List.filled(64, 'synthetic-only-').join();

void _evidence(String phase, Map<String, Object?> values) {
  // Never include ephemeral keys in evidence.
  print('DATA10_STAGE_PREFLIGHT ${jsonEncode({'phase': phase, ...values})}');
}

String _payload(int id) => jsonEncode({
  'source_id': id,
  'parent_id': id == 0 ? null : id - 1,
  'name': '$_sentinel$id 合成资产',
  'quantity': id % 17 - 8,
  'notes': _padding,
});

Future<String> _digest(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

Future<bool> _containsSentinel(File file) async {
  var tail = '';
  await for (final bytes in file.openRead()) {
    final text = tail + latin1.decode(bytes);
    if (text.contains(_sentinel)) return true;
    tail = text.substring(max(0, text.length - _sentinel.length + 1));
  }
  return false;
}

Future<List<Map<String, Object?>>> _inventory(Directory directory) async {
  final entries = directory.listSync(recursive: true, followLinks: false)
    ..sort((a, b) => a.path.compareTo(b.path));
  final result = <Map<String, Object?>>[];
  for (final entry in entries) {
    final stat = await entry.stat();
    final item = <String, Object?>{
      'relative_path': entry.path.substring(directory.path.length + 1),
      'type': stat.type.toString(),
      'mode_octal': (stat.mode & 0x1ff).toRadixString(8),
      'bytes': stat.size,
    };
    if (entry is File) {
      item['sha256'] = await _digest(entry);
      item['public_sentinel_found'] = await _containsSentinel(entry);
    }
    result.add(item);
  }
  return result;
}

Object? _pragma(sqlite.Database db, String name) =>
    db.select('PRAGMA $name').single.values.single;

void _configure(sqlite.Database db, String key, String caseName) {
  // No schema or payload SQL precedes the real application's key helper.
  DatabaseEncryptionService.applyKey(db, key);
  final cipher = _pragma(db, 'cipher');
  expect(cipher, isA<String>());
  expect((cipher as String).trim(), isNotEmpty);
  expect(cipher.toLowerCase(), isNot('none'));
  db.execute('PRAGMA cache_size = -256');
  db.execute('PRAGMA temp_store = MEMORY');
  db.execute('PRAGMA journal_mode = MEMORY');
  final pragmas = {
    'cipher': cipher,
    'cache_size': _pragma(db, 'cache_size'),
    'temp_store': _pragma(db, 'temp_store'),
    'journal_mode': _pragma(db, 'journal_mode'),
    'page_size': _pragma(db, 'page_size'),
  };
  _evidence('key_and_pragmas', {
    'case': caseName,
    'key_source': 'Random.secure, 32 bytes, base64, process-local only',
    'key_applied_before_schema_or_payload': true,
    'sqlite_version': db.select('SELECT sqlite_version() AS v').single['v'],
    'pragmas': pragmas,
  });
  expect(pragmas['cache_size'], -256);
  expect(pragmas['temp_store'], 2);
  expect(pragmas['journal_mode'], 'memory');
}

Future<void> _rejectReadOnly(
  File file,
  String? key,
  String caseName,
) async {
  final before = await _digest(file);
  sqlite.Database? db;
  sqlite.SqliteException? rejection;
  try {
    db = sqlite.sqlite3.open(file.path, mode: sqlite.OpenMode.readOnly);
    if (key != null) DatabaseEncryptionService.applyKey(db, key);
    // Only an actual file/schema read failure counts, not an open/key error.
    try {
      db.select('SELECT COUNT(*) AS n FROM stage_rows');
    } on sqlite.SqliteException catch (error) {
      rejection = error;
      _evidence('key_rejection_raw', {
        'case': caseName,
        'mode': 'readOnly',
        'stage': 'schema_and_payload_query',
        'result_code': error.resultCode,
        'extended_result_code': error.extendedResultCode,
        'message': error.message,
        'raw_error': error.toString(),
      });
    }
    expect(rejection, isNotNull, reason: '$caseName must reject actual read');
    expect(rejection!.resultCode, isNot(0));
  } finally {
    db?.close();
  }
  final after = await _digest(file);
  _evidence('key_rejection_no_overwrite', {
    'case': caseName,
    'before_sha256': before,
    'after_sha256': after,
    'unchanged': before == after,
  });
  expect(after, before);
}

class _InjectedStageFailure implements Exception {}

Future<void> _exercise({required bool injectFailure}) async {
  final caseName = injectFailure ? 'throw_cleanup' : 'normal';
  final directory = await createTestDirectory('data10-stage-preflight-$caseName-');
  sqlite.Database? db;
  sqlite.PreparedStatement? statement;
  var statementClosed = false;
  var connectionClosed = false;
  try {
    final expectedRoot = '${Directory.current.path}/.dart_tool/test-scratch/';
    expect(directory.path.startsWith(expectedRoot), isTrue,
        reason: 'refuse any workspace outside the owned runtime scratch');
    final mode = (await directory.stat()).mode & 0x1ff;
    _evidence('private_directory', {
      'case': caseName,
      'path': directory.path,
      'mode_octal': mode.toRadixString(8),
    });
    expect(mode, 0x1c0, reason: 'createTemp must create a private 0700 directory');
    final random = Random.secure();
    final key = base64Encode(List<int>.generate(32, (_) => random.nextInt(256)));
    final file = File('${directory.path}/stage.db');
    db = sqlite.sqlite3.open(file.path);
    _configure(db, key, caseName);
    db.execute('CREATE TABLE stage_rows (id INTEGER PRIMARY KEY, payload TEXT NOT NULL)');
    statement = db.prepare('INSERT INTO stage_rows (id, payload) VALUES (?, ?)');
    final rows = injectFailure ? 8 : 3072;
    var payloadBytes = 0;
    db.execute('BEGIN');
    for (var id = 0; id < rows; id++) {
      final value = _payload(id);
      payloadBytes += utf8.encode(value).length;
      statement.execute([id, value]);
    }
    _evidence('open_during_write_transaction', {
      'case': caseName,
      'rows_inserted': rows,
      'encoded_payload_bytes': payloadBytes,
      'files': await _inventory(directory),
    });
    if (injectFailure) {
      _evidence('inject_throw_with_live_resources', {
        'case': caseName,
        'statement_open': true,
        'connection_open': true,
        'transaction_open': true,
      });
      throw _InjectedStageFailure();
    }
    statement.close();
    statement = null;
    statementClosed = true;
    db.execute('COMMIT');
    expect(payloadBytes, greaterThan(2 * 1024 * 1024));
    expect(db.select('SELECT COUNT(*) AS n FROM stage_rows').single['n'], rows);
    expect(db.select('SELECT SUM(length(CAST(payload AS BLOB))) AS n FROM stage_rows').single['n'], payloadBytes);
    // Exercise the configured memory temp database, without persistent spill.
    db.execute('CREATE TEMP TABLE temp_probe AS SELECT id, length(payload) AS n FROM stage_rows');
    expect(db.select('SELECT COUNT(*) AS n FROM temp_probe').single['n'], rows);
    final databases = db.select('PRAGMA database_list').map((row) => {
      'name': row['name'], 'file': row['file'],
    }).toList();
    expect(databases.singleWhere((row) => row['name'] == 'temp')['file'], '');
    final openFiles = await _inventory(directory);
    _evidence('committed_open_inventory', {
      'case': caseName,
      'rows': rows,
      'encoded_payload_bytes': payloadBytes,
      'actual_database_file_bytes': await file.length(),
      'database_list': databases,
      'files': openFiles,
    });
    expect(openFiles.map((item) => item['relative_path']), ['stage.db']);
    expect(openFiles.every((item) => item['public_sentinel_found'] == false), isTrue);
    db.close();
    db = null;
    final closedFiles = await _inventory(directory);
    _evidence('closed_inventory', {'case': caseName, 'files': closedFiles});
    expect(closedFiles.map((item) => item['relative_path']), ['stage.db']);
    expect(await DatabaseEncryptionService.hasPlaintextHeader(file), isFalse);
    final beforeReopen = await _digest(file);
    db = sqlite.sqlite3.open(file.path, mode: sqlite.OpenMode.readOnly);
    DatabaseEncryptionService.applyKey(db, key);
    expect(db.select('PRAGMA quick_check').single.values.single, 'ok');
    statement = db.prepare('SELECT id, payload FROM stage_rows ORDER BY id');
    statementClosed = false;
    final cursor = statement.selectCursor();
    var readRows = 0;
    var readBytes = 0;
    while (cursor.moveNext()) {
      final row = cursor.current;
      expect(row['id'], readRows);
      expect(row['payload'], _payload(readRows));
      readBytes += utf8.encode(row['payload'] as String).length;
      readRows++;
    }
    expect(readRows, rows);
    expect(readBytes, payloadBytes);
    statement.close();
    statement = null;
    statementClosed = true;
    db.close();
    db = null;
    _evidence('correct_key_full_cursor_readback', {
      'case': caseName,
      'rows': readRows,
      'encoded_payload_bytes': readBytes,
      'quick_check': 'ok',
      'all_values_equal': true,
      'mode': 'readOnly',
      'unchanged': await _digest(file) == beforeReopen,
    });
    expect(await _digest(file), beforeReopen);
    await _rejectReadOnly(file, null, 'absent_key');
    final wrongKey = base64Encode(List<int>.generate(32, (_) => random.nextInt(256)));
    expect(wrongKey, isNot(key));
    await _rejectReadOnly(file, wrongKey, 'wrong_key');
    final finalFiles = await _inventory(directory);
    _evidence('after_all_readonly_probes_inventory', {'case': caseName, 'files': finalFiles});
    expect(finalFiles, closedFiles);
  } finally {
    // Independent nested finally scopes: one cleanup failure cannot skip the rest.
    try {
      statement?.close();
      statementClosed = true;
    } finally {
      try {
        db?.close();
        connectionClosed = true;
      } finally {
        try {
          _evidence('cleanup_before_delete', {
            'case': caseName,
            'statement_closed': statementClosed,
            'connection_closed': connectionClosed,
            'files': await _inventory(directory),
          });
        } finally {
          await directory.delete(recursive: true);
          final removed = !await directory.exists();
          _evidence('cleanup_after_delete', {
            'case': caseName,
            'path': directory.path,
            'directory_removed': removed,
            'statement_closed': statementClosed,
            'connection_closed': connectionClosed,
          });
          expect(removed, isTrue);
        }
      }
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native ephemeral encrypted file key and bounded PRAGMA preflight', () async {
    await _exercise(injectFailure: false);
  });
  test('finally removes synthetic stage after an intentional live-resource throw', () async {
    await expectLater(_exercise(injectFailure: true), throwsA(isA<_InjectedStageFailure>()));
  });
}
