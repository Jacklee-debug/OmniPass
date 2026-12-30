part of 'asset_service.dart';

/// Incremental JSON envelope grammar. The only large token is one bounded SQL
/// row; no account-sized text/list/map is built. UTF-8 decoding is upstream and
/// strict, preserving code points split across arbitrarily small byte chunks.
final class _TransferJsonScanner {
  _TransferJsonScanner(this.onRow, this.checkBudget);
  final void Function(String, Map<String, dynamic>) onRow;
  final void Function(String, String) checkBudget;
  final metadata = <String, dynamic>{};
  final tables = <String>{}; // fixed whitelist size, not source ID inventory
  String state = 'root', key = '', table = '';
  String? kind;
  var token = StringBuffer();
  var length = 0, depth = 0;
  bool quoted = false, escaped = false, emptyAllowed = true;
  Never bad() => throw const FormatException('迁移 JSON 语法或重复字段无效');
  bool white(int c) => c == 32 || c == 9 || c == 10 || c == 13;
  void start(String k, int c) {
    kind = k;
    token = StringBuffer()..writeCharCode(c);
    length = 1;
    quoted = c == 34;
    escaped = false;
    depth = c == 123 || c == 91 ? 1 : 0;
  }

  void finish() {
    final k = kind!, raw = token.toString();
    kind = null;
    if (k == 'row') checkBudget(table, raw);
    final dynamic value = jsonDecode(raw);
    if (k == 'key') {
      if (value is! String) bad();
      if (state == 'rootKey') {
        if (metadata.containsKey(value) || value == 'tables' && tablesSeen) {
          bad();
        }
        if (!const {
          'format',
          'version',
          'schemaVersion',
          'timestampEncoding',
          'catalogVersion',
          'tables',
        }.contains(value)) {
          bad();
        }
        key = value;
        state = 'rootColon';
      } else {
        if (!AssetServiceIo._jsonTables.contains(value) || !tables.add(value)) {
          bad();
        }
        table = value;
        state = 'tableColon';
      }
    } else if (k == 'row') {
      if (value is! Map<String, dynamic>) bad();
      onRow(table, value);
      state = 'rowSeparator';
    } else {
      metadata[key] = value;
      state = 'rootSeparator';
    }
  }

  bool tablesSeen = false;
  void feed(String chunk) {
    for (var i = 0; i < chunk.length; i++) {
      final c = chunk.codeUnitAt(i);
      if (kind != null) {
        if (kind == 'value' &&
            !quoted &&
            depth == 0 &&
            (c == 44 || c == 125 || white(c))) {
          finish();
          i--;
          continue;
        }
        token.writeCharCode(c);
        if (++length > (kind == 'row' ? AssetServiceIo._rowByteLimit(table) : 1024)) {
          bad();
        }
        if (quoted) {
          if (escaped) {
            escaped = false;
          } else if (c == 92) {
            escaped = true;
          } else if (c == 34) {
            quoted = false;
            if (kind == 'key') finish();
          }
        } else if (c == 34) {
          quoted = true;
        } else if (c == 123 || c == 91) {
          if (++depth > AssetServiceIo.maxImportDepth) bad();
        } else if (c == 125 || c == 93) {
          depth--;
          if (kind == 'row' && depth == 0) finish();
        }
        continue;
      }
      if (white(c)) continue;
      switch (state) {
        case 'root':
          if (c != 123) bad();
          state = 'rootKey';
          emptyAllowed = true;
        case 'rootKey':
          if (c == 125 && emptyAllowed) {
            state = 'done';
          } else {
            if (c != 34) bad();
            start('key', c);
          }
        case 'rootColon':
          if (c != 58) bad();
          state = 'rootValue';
        case 'rootValue':
          if (key == 'tables') {
            if (c != 123) bad();
            tablesSeen = true;
            state = 'tableKey';
            emptyAllowed = true;
          } else {
            start('value', c);
          }
        case 'rootSeparator':
          if (c == 125) {
            state = 'done';
          } else {
            if (c != 44) bad();
            state = 'rootKey';
            emptyAllowed = false;
          }
        case 'tableKey':
          if (c == 125 && emptyAllowed) {
            state = 'rootSeparator';
          } else {
            if (c != 34) bad();
            start('key', c);
          }
        case 'tableColon':
          if (c != 58) bad();
          state = 'array';
        case 'array':
          if (c != 91) bad();
          state = 'row';
          emptyAllowed = true;
        case 'row':
          if (c == 93 && emptyAllowed) {
            state = 'tableSeparator';
          } else {
            if (c != 123) bad();
            start('row', c);
          }
        case 'rowSeparator':
          if (c == 93) {
            state = 'tableSeparator';
          } else {
            if (c != 44) bad();
            state = 'row';
            emptyAllowed = false;
          }
        case 'tableSeparator':
          if (c == 125) {
            state = 'rootSeparator';
          } else {
            if (c != 44) bad();
            state = 'tableKey';
            emptyAllowed = false;
          }
        case 'done':
          bad();
        default:
          bad();
      }
    }
  }

  Map<String, dynamic> end() {
    // 4 个必需元数据键（+ 可选 catalogVersion）。
    if (kind != null ||
        state != 'done' ||
        !tablesSeen ||
        metadata.length < 4 ||
        metadata.length > 5) {
      bad();
    }
    final schema = metadata['schemaVersion'];
    if (metadata['format'] != 'omnipass-assets' ||
        !const {1, 2}.contains(metadata['version']) ||
        metadata['version'] is! int ||
        schema is! int ||
        !AssetServiceIo._supportedSourceSchemas.contains(schema) ||
        metadata['timestampEncoding'] != 'unix-seconds') {
      bad();
    }
    if (schema < 14) {
      if (tables.contains('points_reconciliation_operations')) bad();
      tables.add('points_reconciliation_operations');
    }
    if (tables.length != AssetServiceIo._jsonTables.length) bad();
    return metadata;
  }
}
