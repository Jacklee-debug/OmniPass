import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'app_database.dart';
import '../core/constants/currency.dart';
import '../core/lifecycle/reconciliation_archive.dart';
import '../core/money/fx_amount.dart';
import '../core/security/database_encryption_service.dart';

class _VerificationRollback implements Exception {
  const _VerificationRollback();
}

// Generated and migrated index DDL can differ in quoting, whitespace, or
// IF NOT EXISTS. Keep literal values in partial predicates case-sensitive.
String _normalizeIndexSql(String sql) {
  final parts = sql.split("'");
  for (var i = 0; i < parts.length; i += 2) {
    parts[i] = parts[i]
        .toLowerCase()
        .replaceAll(RegExp(r'\bif\s+not\s+exists\b'), '')
        .replaceAll(RegExp(r'[\s"`\[\];]+'), '');
  }
  return parts.join("'");
}

String _quotedIdentifier(String name) => '"${name.replaceAll('"', '""')}"';

Future<void> _verifyStoredColumnTypes(AppDatabase database) async {
  final datesAsText = database.typeMapping.storeDateTimesAsText;
  for (final table in database.allTables) {
    final checks = <String>[];
    for (final column in table.$columns) {
      final name = _quotedIdentifier(column.$name);
      final storage = 'typeof($name)';
      final invalid = switch (column.type) {
        DriftSqlType.bool => "$storage <> 'integer' OR $name NOT IN (0, 1)",
        DriftSqlType.int || DriftSqlType.bigInt => "$storage <> 'integer'",
        DriftSqlType.double =>
          "$storage NOT IN ('integer', 'real') OR "
              "$name NOT BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308",
        DriftSqlType.string => "$storage <> 'text'",
        DriftSqlType.blob => "$storage <> 'blob'",
        DriftSqlType.dateTime =>
          datesAsText
              ? "$storage <> 'text'"
              : "$storage <> 'integer' OR "
                    "$name NOT BETWEEN -8640000000000 AND 8640000000000",
        _ => null,
      };
      if (invalid != null) {
        checks.add(
          "WHEN $name IS NOT NULL AND ($invalid) THEN '${column.$name}'",
        );
      }
    }
    if (checks.isEmpty) continue;
    final invalidColumn = 'CASE ${checks.join(' ')} END';
    final invalid = await database
        .customSelect(
          'SELECT $invalidColumn AS invalid_column '
          'FROM ${_quotedIdentifier(table.actualTableName)} '
          'WHERE $invalidColumn IS NOT NULL LIMIT 1',
        )
        .getSingleOrNull();
    if (invalid != null) {
      final column = invalid.read<String>('invalid_column');
      throw FormatException('备份字段数据类型无效 ${table.actualTableName}.$column');
    }
  }
}

Future<void> verifyDatabaseReadWrite(AppDatabase database) async {
  // Use generated metadata so every required business table/column is checked
  // after opening/keying/migration, including empty tables in current-version
  // candidates. Qualify columns: SQLite treats unknown bare quoted identifiers
  // as string literals, which would otherwise hide missing columns.
  for (final table in database.allTables) {
    final columns = table.$columns
        .map((column) => 'required.${_quotedIdentifier(column.$name)}')
        .join(', ');
    await database
        .customSelect(
          'SELECT $columns FROM ${_quotedIdentifier(table.actualTableName)} AS required LIMIT 0',
        )
        .get();
    final tableInfo = await database
        .customSelect(
          'PRAGMA table_info(${_quotedIdentifier(table.actualTableName)})',
        )
        .get();
    final primaryColumns =
        tableInfo.where((column) => column.read<int>('pk') > 0).toList()
          ..sort((a, b) => a.read<int>('pk').compareTo(b.read<int>('pk')));
    final expectedPrimary = table.$primaryKey
        .map((column) => column.$name)
        .toList();
    if (primaryColumns.length != expectedPrimary.length ||
        primaryColumns.asMap().entries.any(
          (entry) =>
              entry.value.read<String>('name') != expectedPrimary[entry.key],
        )) {
      throw FormatException('备份缺少正确的主键 ${table.actualTableName}');
    }
    final infoByName = {
      for (final row in tableInfo) row.read<String>('name'): row,
    };
    final missingNotNull = table.$columns.where(
      (column) =>
          !column.$nullable &&
          infoByName[column.$name]!.read<int>('notnull') == 0,
    );
    final implicitRowId =
        missingNotNull.length == 1 &&
        primaryColumns.length == 1 &&
        primaryColumns.single.read<String>('name') ==
            missingNotNull.single.$name &&
        primaryColumns.single.read<String>('type').toUpperCase() == 'INTEGER';
    if (missingNotNull.isNotEmpty && !implicitRowId) {
      throw FormatException(
        '备份缺少必填约束 ${table.actualTableName}.${missingNotNull.first.$name}',
      );
    }
    if (table.uniqueKeys.isEmpty && !implicitRowId) continue;
    final indexList = await database
        .customSelect(
          'PRAGMA index_list(${_quotedIdentifier(table.actualTableName)})',
        )
        .get();
    // A rowid alias is intrinsically non-null even without explicit NOT NULL.
    // An indexed INTEGER primary key (for example PRIMARY KEY DESC) is not.
    if (implicitRowId &&
        indexList.any((row) => row.read<String>('origin') == 'pk')) {
      throw FormatException(
        '备份缺少必填约束 ${table.actualTableName}.${missingNotNull.first.$name}',
      );
    }
    final keys = <Set<String>>[];
    for (final index in indexList) {
      if (index.read<int>('unique') != 1 || index.read<int>('partial') != 0) {
        continue;
      }
      final columns = await database
          .customSelect(
            'PRAGMA index_info(${_quotedIdentifier(index.read<String>('name'))})',
          )
          .get();
      final names = columns
          .map((col) => col.readNullable<String>('name'))
          .toList();
      if (names.every((name) => name != null)) {
        keys.add(names.cast<String>().toSet());
      }
    }
    for (final key in table.uniqueKeys) {
      if (!keys.any(
        (columns) =>
            columns.length == key.length &&
            key.every((col) => columns.contains(col.$name)),
      )) {
        throw FormatException('备份缺少 ${table.actualTableName} 的唯一约束');
      }
    }
  }
  for (final index in database.allSchemaEntities.whereType<Index>()) {
    final row = await database
        .customSelect(
          "SELECT sql FROM sqlite_schema WHERE type='index' AND name=?",
          variables: [Variable.withString(index.entityName)],
        )
        .getSingleOrNull();
    final actual = row?.readNullable<String>('sql');
    final expected = index.createStatementsByDialect[SqlDialect.sqlite]!;
    if (actual == null ||
        _normalizeIndexSql(actual) != _normalizeIndexSql(expected)) {
      throw FormatException('备份缺少正确的数据库索引 ${index.entityName}');
    }
  }
  try {
    await database.transaction(() async {
      // Use the main encrypted database, not a TEMP table or SELECT-only
      // probe. Roll back even on success, leaving no user rows/schema changes.
      await database.customStatement(
        'CREATE TABLE __omnipass_restore_probe (value INTEGER NOT NULL)',
      );
      await database.customStatement(
        'INSERT INTO __omnipass_restore_probe (value) VALUES (1)',
      );
      final row = await database
          .customSelect('SELECT value FROM __omnipass_restore_probe')
          .getSingle();
      if (row.data['value'] != 1) {
        throw StateError('数据库重开后读写验证失败');
      }
      throw const _VerificationRollback();
    });
  } on _VerificationRollback {
    // Expected: the read/write probe succeeded and its transaction rolled back.
  }
}

void _requireOmniPassSchema(sqlite.Database probe) {
  final version = probe.userVersion;
  if (version <= 0 || version > AppDatabase.schemaVersionValue) {
    throw FormatException('不支持的备份数据库版本 $version');
  }
  final core = probe.select(
    "SELECT name FROM sqlite_schema WHERE type='table' "
    "AND name IN ('users', 'asset_base')",
  );
  if (core.length != 2) {
    throw const FormatException('缺少 OmniPass 核心表，无法恢复备份');
  }
}

/// Read the candidate identity before allowing Drift to migrate it.
Future<void> requireSupportedBackupCandidate(File file, String key) async {
  if (await file.length() == 0) {
    throw const FormatException('备份文件为空，无法恢复');
  }
  final probe = sqlite.sqlite3.open(file.path, mode: sqlite.OpenMode.readOnly);
  try {
    DatabaseEncryptionService.applyKey(probe, key);
    _requireOmniPassSchema(probe);
  } finally {
    probe.close();
  }
}

/// SQLite snapshots the committed database, including its WAL, while leaving
/// the source untouched. sqlite3mc inherits the source encryption key.
void snapshotEncryptedBackup(File source, File destination, String key) {
  final db = sqlite.sqlite3.open(source.path, mode: sqlite.OpenMode.readOnly);
  try {
    DatabaseEncryptionService.applyKey(db, key);
    _requireOmniPassSchema(db);
    final path = DatabaseEncryptionService.escapeSqlLiteral(destination.path);
    db.execute("VACUUM INTO '$path'");
  } finally {
    db.close();
  }
}

/// Run actual migrations and full application verification only on the isolated
/// copy. The selected backup and the live connection graph remain untouched.
Future<void> verifyDatabaseCandidate(
  File file,
  String key, {
  Future<void> Function(AppDatabase)? verifyAccount,
}) async {
  await requireSupportedBackupCandidate(file, key);
  final database = AppDatabase.test(
    NativeDatabase(
      file,
      setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
    ),
  );
  try {
    await verifyDatabaseReadWrite(database);
    await _verifyStoredColumnTypes(database);
    await _verifyStoredCashEvents(database);
    await _verifyRestoredBusinessLinks(database);
    await _verifyStoredReconciliationArchives(database);
    await verifyAccount?.call(database);
    await database.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  } finally {
    await database.close();
  }
}

/// P1（2026-10-28 验收 F2）：在清理恢复保留集合之前，校验候选库确实具备
/// 当前版本的应用表结构且可读写。
///
/// 只看 `quick_check` 不够：0 字节文件会被 SQLite 当作新库打开并通过，
/// 同密钥但缺表的库 SQLite 内部也完整。`key` 为 null 表示明文候选。
Future<void> verifyDatabaseCandidateStructure(
  File file, {
  required String? key,
}) async {
  // 版本必须先匹配，避免验证本身触发迁移改写候选文件。
  final probe = sqlite.sqlite3.open(file.path);
  try {
    if (key != null) DatabaseEncryptionService.applyKey(probe, key);
    final rows = probe.select('PRAGMA user_version;');
    final version = rows.first.values.first as int;
    if (version != AppDatabase.schemaVersionValue) {
      throw StateError(
        '候选库版本 $version 与当前 ${AppDatabase.schemaVersionValue} 不一致',
      );
    }
  } finally {
    probe.close();
  }

  final database = AppDatabase.test(
    key == null
        ? NativeDatabase(file)
        : NativeDatabase(
            file,
            setup: (raw) => DatabaseEncryptionService.applyKey(raw, key),
          ),
  );
  try {
    await verifyDatabaseReadWrite(database);
    await _verifyStoredColumnTypes(database);
    await _verifyStoredCashEvents(database);
    await _verifyRestoredBusinessLinks(database);
    await _verifyStoredReconciliationArchives(database);
  } finally {
    await database.close();
  }
}

Future<void> _verifyStoredReconciliationArchives(AppDatabase database) async {
  // Evidence can be large. Read a single immutable snapshot at a time.
  int? afterId;
  while (true) {
    final row = await database.customSelect(
      'SELECT id, user_id, operation_id, evidence_json, plan_json, result_json '
      'FROM points_reconciliation_operations '
      '${afterId == null ? '' : 'WHERE id > ? '}ORDER BY id LIMIT 1',
      variables: [if (afterId != null) Variable<int>(afterId)],
    ).getSingleOrNull();
    if (row == null) return;
    final id = row.read<int>('id');
    try {
      verifyReconciliationArchive(
        operationId: row.read<String>('operation_id'),
        evidenceJson: row.read<String>('evidence_json'),
        planJson: row.read<String>('plan_json'),
        resultJson: row.read<String>('result_json'),
        expectedOwner: row.read<String>('user_id'),
      );
    } on FormatException catch (error) {
      throw FormatException('备份中的对账档案 #$id ${error.message}，无法恢复');
    }
    afterId = id;
  }
}

/// Check the cash state without rewriting candidate history. Pre-v20 rows
/// can lack both FX fields, and historical amounts can exceed today's input cap.
Future<void> _verifyStoredCashEvents(AppDatabase database) async {
  final currencies = PaidCurrency.all
      .map((currency) => "'$currency'")
      .join(',');
  final invalid = await database.customSelect("""
    SELECT id
    FROM transaction_ledger
    WHERE (cash_direction IS NOT NULL AND cash_direction NOT IN ('in', 'out', 'none'))
      OR (paid_amount_cents IS NULL AND
          (paid_currency IS NOT NULL OR paid_base_cents IS NOT NULL OR fx_rate_micros IS NOT NULL))
      OR (paid_amount_cents IS NOT NULL AND
          (paid_amount_cents < 0 OR cash_direction IS NULL
           OR paid_currency IS NULL OR paid_currency NOT IN ($currencies)
           OR (paid_amount_cents = 0 AND cash_direction <> 'none')
           OR (paid_amount_cents > 0 AND cash_direction = 'none')))
      OR ((paid_base_cents IS NULL) <> (fx_rate_micros IS NULL))
      OR (paid_base_cents IS NOT NULL AND
          (paid_base_cents < 0 OR fx_rate_micros <= 0
           OR (paid_currency = 'CNY' AND
               (paid_base_cents <> paid_amount_cents OR fx_rate_micros <> $kFxMicrosPerUnit))
           OR (paid_currency <> 'CNY' AND (paid_amount_cents = 0 OR paid_base_cents = 0))))
    LIMIT 1
    """).getSingleOrNull();
  if (invalid != null) {
    throw FormatException('备份中的流水 #${invalid.read<int>('id')} 实付组合无效，无法恢复');
  }

  // Evaluate the same exact rounding rule as JSON exchange. Page by primary
  // key to keep memory bounded even when the candidate has a long ledger.
  const pageSize = 500;
  int? afterId;
  while (true) {
    final rows = await database.customSelect(
      '''
      SELECT id, paid_amount_cents, paid_base_cents, fx_rate_micros
      FROM transaction_ledger
      WHERE paid_currency <> 'CNY' AND paid_base_cents IS NOT NULL
        ${afterId == null ? '' : 'AND id > ?'}
      ORDER BY id
      LIMIT $pageSize
      ''',
      variables: [if (afterId != null) Variable<int>(afterId)],
    ).get();
    for (final row in rows) {
      if (!isConsistentFxPair(
        row.read<int>('paid_amount_cents'),
        row.read<int>('paid_base_cents'),
        row.read<int>('fx_rate_micros'),
        acceptLegacyRatePrecision: true,
      )) {
        throw FormatException(
          '备份中的流水 #${row.read<int>('id')} 实付折算无效，无法恢复',
        );
      }
    }
    if (rows.length < pageSize) return;
    afterId = rows.last.read<int>('id');
  }
}

/// Several legacy business links have no SQLite foreign key declaration.
/// Verify them on the candidate before replacing or discarding the old file.
Future<void> _verifyRestoredBusinessLinks(AppDatabase database) async {
  final invalid = await database.customSelect('''
    SELECT '权益商户' AS kind, a.id
    FROM asset_base a LEFT JOIN merchants m ON m.id = a.platform_id
    WHERE m.id IS NULL OR (m.user_id IS NOT NULL AND m.user_id IS NOT a.user_id)
    UNION ALL
    SELECT '商户行业', m.id
    FROM merchants m LEFT JOIN platform_category c ON c.id = m.platform_category_id
    WHERE m.platform_category_id IS NOT NULL AND
      (c.id IS NULL OR (c.user_id IS NOT NULL AND c.user_id IS NOT m.user_id))
    UNION ALL
    SELECT '权益标签', t.asset_id
    FROM asset_tag t
    LEFT JOIN asset_base a ON a.id = t.asset_id
    LEFT JOIN tag d ON d.id = t.tag_id
    WHERE a.id IS NULL OR d.id IS NULL OR d.user_id IS NOT a.user_id
    UNION ALL
    SELECT '积分扩展', p.asset_id
    FROM asset_points p LEFT JOIN asset_base a ON a.id = p.asset_id
    GROUP BY p.asset_id HAVING COUNT(a.id) <> 1
    UNION ALL
    SELECT '储值扩展', s.asset_id
    FROM asset_stored_value s LEFT JOIN asset_base a ON a.id = s.asset_id
    GROUP BY s.asset_id HAVING COUNT(a.id) <> 1
    UNION ALL
    SELECT '储值卡替换引用 (asset_stored_value.replaced_by)', s.id
    FROM asset_stored_value s
    JOIN asset_base a ON a.id = s.asset_id
    LEFT JOIN asset_base replacement ON replacement.id = s.replaced_by
    WHERE s.replaced_by IS NOT NULL AND
      (replacement.id IS NULL OR replacement.user_id IS NOT a.user_id)
    UNION ALL
    SELECT '订阅扩展', s.asset_id
    FROM asset_subscription s LEFT JOIN asset_base a ON a.id = s.asset_id
    GROUP BY s.asset_id HAVING COUNT(a.id) <> 1
    UNION ALL
    SELECT '流水', l.id
    FROM transaction_ledger l
    LEFT JOIN asset_base a ON a.id = l.asset_id
    LEFT JOIN asset_items i ON i.id = l.item_id
    WHERE a.id IS NULL OR (
      l.item_id IS NOT NULL AND (
        i.id IS NULL OR i.asset_id <> a.id OR i.user_id IS NOT a.user_id
      )
    )
    UNION ALL
    SELECT '条目', i.id
    FROM asset_items i LEFT JOIN asset_base a ON a.id = i.asset_id
    WHERE a.id IS NULL OR i.user_id IS NOT a.user_id
    UNION ALL
    SELECT '凭据', c.id
    FROM asset_credential c LEFT JOIN asset_base a ON a.id = c.asset_id
    WHERE a.id IS NULL OR c.user_id IS NOT a.user_id
    UNION ALL
    SELECT '积分批次', b.id
    FROM points_batch b
    LEFT JOIN asset_points p ON p.id = b.asset_points_id
    LEFT JOIN asset_base a ON a.id = p.asset_id
    WHERE a.id IS NULL
    LIMIT 1
    ''').getSingleOrNull();
  if (invalid != null) {
    throw FormatException(
      '备份中的${invalid.read<String>('kind')} #${invalid.read<int>('id')} 归属无效，无法恢复',
    );
  }
}
