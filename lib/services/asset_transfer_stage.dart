part of 'asset_service.dart';

abstract class _TransferGraph {
  Iterable<Map<String, dynamic>> rows(String table);
  Map<String, dynamic>? find(String table, int id);
  void putKey(String table, String key, Map<String, dynamic> row);
  void index(
    String table,
    Map<String, dynamic> row,
    Map<String, dynamic> schema,
  ) {
    if (row.containsKey('id')) {
      putKey(table, 'id:${row['id']}', row);
    } else {
      putKey(
        table,
        'pk:${jsonEncode([for (final c in schema.entries)
          if (c.value['pk'] != 0) row[c.key]])}',
        row,
      );
    }
    if (table == 'points_reconciliation_operations') {
      putKey(table, 'operation:${row['operation_id']}', row);
    }
    if (const {
      'asset_points',
      'asset_stored_value',
      'asset_subscription',
    }.contains(table)) {
      putKey(table, 'extension:${row['asset_id']}', row);
    }
  }
}

final class _MemoryTransferGraph extends _TransferGraph {
  _MemoryTransferGraph(this.tables);
  final Map<String, List<Map<String, dynamic>>> tables;
  final _keys = <String, Map<String, Map<String, dynamic>>>{};
  @override
  Iterable<Map<String, dynamic>> rows(String table) => tables[table]!;
  @override
  Map<String, dynamic>? find(String table, int id) => _keys[table]?['id:$id'];
  @override
  void putKey(String table, String key, Map<String, dynamic> row) {
    final keys = _keys.putIfAbsent(table, () => {});
    if (keys.containsKey(key)) throw FormatException('$table 重复标识或扩展');
    keys[key] = row;
  }
}

/// Ciphertext-only, disposable stage. Source rows and all account-sized indexes
/// stay on disk. JSON decoding is limited to one already bounded row at a time.
final class _DiskTransferGraph extends _TransferGraph {
  _DiskTransferGraph(this.directory, this.db);
  final Directory directory;
  final sqlite.Database db;
  final _cursors = <sqlite.PreparedStatement>{};
  int? _currentSeq;
  void replaceCurrent(Map<String, dynamic> row) {
    db.execute('UPDATE rows SET payload=? WHERE seq=?', [
      jsonEncode(row),
      _currentSeq!,
    ]);
  }

  static Future<_DiskTransferGraph> open(Directory root) async {
    final dir = await root.createTemp('asset-transfer-');
    sqlite.Database? db;
    try {
      if ((await dir.stat()).mode & 0x1ff != 0x1c0) {
        throw StateError('Stage directory is not private');
      }
      final random = Random.secure();
      final key = base64Encode(List.generate(32, (_) => random.nextInt(256)));
      db = sqlite.sqlite3.open('${dir.path}/stage.db');
      DatabaseEncryptionService.applyKey(db, key); // before any schema/payload
      db.execute('PRAGMA cache_size=-256');
      db.execute('PRAGMA temp_store=MEMORY');
      db.execute('PRAGMA journal_mode=MEMORY');
      if (db.select('PRAGMA cache_size').single.values.single != -256 ||
          db.select('PRAGMA temp_store').single.values.single != 2 ||
          db.select('PRAGMA journal_mode').single.values.single != 'memory' ||
          db.select('PRAGMA cipher').single.values.single == 'none') {
        throw StateError('Encrypted stage configuration unavailable');
      }
      db.execute(
        'CREATE TABLE rows(seq INTEGER PRIMARY KEY, t TEXT NOT NULL, source_id INTEGER, parent_id INTEGER, payload TEXT NOT NULL, target_id INTEGER)',
      );
      db.execute('CREATE INDEX rows_table ON rows(t,seq)');
      db.execute('CREATE INDEX rows_parent ON rows(t,parent_id)');
      db.execute('CREATE INDEX rows_source ON rows(t,source_id)');
      db.execute(
        'CREATE TABLE keys(t TEXT NOT NULL,k TEXT NOT NULL,seq INTEGER NOT NULL,PRIMARY KEY(t,k)) WITHOUT ROWID',
      );
      return _DiskTransferGraph(dir, db);
    } catch (_) {
      db?.close();
      await dir.delete(recursive: true);
      rethrow;
    }
  }

  void append(String table, Map<String, dynamic> row) {
    db.execute(
      'INSERT INTO rows(t,source_id,parent_id,payload) VALUES(?,?,?,?)',
      [table, row['id'], row['asset_id'], jsonEncode(row)],
    );
  }

  @override
  Iterable<Map<String, dynamic>> rows(String table) sync* {
    final stmt = db.prepare(
      'SELECT seq,payload FROM rows WHERE t=? ORDER BY seq',
    );
    _cursors.add(stmt);
    try {
      final cursor = stmt.selectCursor([table]);
      while (cursor.moveNext()) {
        _currentSeq = cursor.current['seq'] as int;
        yield jsonDecode(cursor.current['payload'] as String)
            as Map<String, dynamic>;
      }
    } finally {
      if (_cursors.remove(stmt)) stmt.close();
    }
  }

  @override
  void putKey(String table, String key, Map<String, dynamic> row) {
    // The bounded cursor supplies the exact disk row, including id-free joins.
    if (db.select('SELECT 1 FROM keys WHERE t=? AND k=?', [
      table,
      key,
    ]).isNotEmpty) {
      throw FormatException('$table 重复标识或扩展');
    }
    db.execute('INSERT INTO keys VALUES(?,?,?)', [table, key, _currentSeq!]);
  }

  @override
  Map<String, dynamic>? find(String table, int id) {
    final r = db.select(
      'SELECT r.payload FROM rows r JOIN keys k ON r.seq=k.seq WHERE k.t=? AND k.k=?',
      [table, 'id:$id'],
    );
    return r.isEmpty
        ? null
        : jsonDecode(r.single['payload'] as String) as Map<String, dynamic>;
  }

  int count(String table) =>
      db.select('SELECT COUNT(*) n FROM rows WHERE t=?', [table]).single['n']
          as int;
  bool hasItems(int parent) => db.select(
    'SELECT 1 FROM rows WHERE t=? AND parent_id=? LIMIT 1',
    ['asset_items', parent],
  ).isNotEmpty;
  void mapId(String table, int source, int target) {
    db.execute('UPDATE rows SET target_id=? WHERE t=? AND source_id=?', [
      target,
      table,
      source,
    ]);
  }

  int mapped(String table, int source) {
    final r = db.select(
      'SELECT target_id FROM rows WHERE t=? AND source_id=?',
      [table, source],
    );
    if (r.length != 1 || r.single['target_id'] == null) {
      throw FormatException('$table 文件内映射缺失');
    }
    return r.single['target_id'] as int;
  }

  Future<void> close() async {
    // A sync* iterator has no cancellation protocol. If its consumer throws
    // across an await, its finally may never resume; stage owns those native
    // statements and must close them before connection/directory cleanup.
    for (final statement in _cursors.toList()) {
      statement.close();
      _cursors.remove(statement);
    }
    db.close();

    await directory.delete(recursive: true);
  }
}
