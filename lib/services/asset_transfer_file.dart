part of 'asset_service.dart';

// Serialize only final import admission/writes, not parsing or file IO. All
// service instances for this exact database share the same queue. Tail futures
// never fail, so a rejected import cannot poison subsequent operations.
final _importWriteTails = Expando<Future<void>>();

final class AssetImportTargetNotEmpty extends StateError {
  AssetImportTargetNotEmpty() : super('目标账户已有数据，请导入到空目标；现有数据未修改');
}

/// Minimal result; no source owner, staging locator, key or business row escapes.
final class AssetFileTransferResult {
  const AssetFileTransferResult(
    this.operationId,
    this.assetCount, {
    this.alreadyImported = false,
  });
  final String operationId;
  final int assetCount;
  final bool alreadyImported;
}

/// A failed transaction acknowledgement/readback is not proof of non-commit.
/// The caller may only check this operation under current authority, not replay.
final class AssetFileTransferNeedsCheck implements Exception {
  const AssetFileTransferNeedsCheck(this.operationId);
  final String operationId;
  @override
  String toString() => '迁移提交状态待核对 ($operationId)，请勿重复导入';
}

enum AssetFileTransferCheck { committed, notFoundNeedsCheck }

final class _TransferDigestSink implements Sink<Digest> {
  Digest? digest;
  @override
  void add(Digest value) {
    digest = value;
  }

  @override
  void close() {}
}

extension AssetServiceFileTransfer on AssetService {
  void _requireTopLevelImport() {
    // ignore: invalid_use_of_internal_member
    if (!identical(_db.resolvedEngine, _db)) {
      throw StateError('导入必须独立提交，不能在外层事务或独占作用域中执行');
    }
  }

  String _newImportOperation() {
    final random = Random.secure();
    return List.generate(
      24,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  Future<T> _serializeImport<T>(
    AssetTransferLease lease,
    Future<T> Function() action,
  ) async {
    final previous = _importWriteTails[_db] ?? Future<void>.value();
    final done = Completer<void>();
    _importWriteTails[_db] = done.future;
    try {
      await previous;
      await validateTransferLease(lease);
      return await action();
    } finally {
      done.complete();
      if (identical(_importWriteTails[_db], done.future)) {
        _importWriteTails[_db] = null;
      }
    }
  }

  Future<AssetFileTransferResult?> _completedImport(
    String owner,
    String digest,
  ) async {
    final rows = await _db
        .customSelect(
          'SELECT operation_id,counts_json FROM asset_transfer_receipts WHERE user_id=? AND source_digest=? ORDER BY created_at,operation_id LIMIT 1',
          variables: [Variable.withString(owner), Variable.withString(digest)],
        )
        .get();
    if (rows.isEmpty) return null;
    final counts = jsonDecode(rows.single.read<String>('counts_json'));
    if (counts is! Map ||
        counts['asset_base'] is! int ||
        (counts['asset_base'] as int) < 0) {
      throw StateError('原导入回执无效，拒绝重复写入');
    }
    return AssetFileTransferResult(
      rows.single.read<String>('operation_id'),
      counts['asset_base'] as int,
      alreadyImported: true,
    );
  }

  Future<void> _requireEmptyImportTarget(String owner) async {
    // Include soft-deleted assets, owner-only histories and private dictionaries;
    // an empty visible list is not proof that the business graph is empty.
    final row = await _db
        .customSelect(
          '''
      SELECT 1 AS occupied FROM (
        SELECT user_id FROM asset_base UNION ALL
        SELECT user_id FROM asset_items UNION ALL
        SELECT user_id FROM tag UNION ALL
        SELECT user_id FROM points_reconciliation_operations UNION ALL
        SELECT user_id FROM platform_category UNION ALL
        SELECT user_id FROM platform_category_asset_type UNION ALL
        SELECT user_id FROM merchants
      ) WHERE user_id=? LIMIT 1
    ''',
          variables: [Variable.withString(owner)],
        )
        .get();
    if (row.isNotEmpty) throw AssetImportTargetNotEmpty();
  }

  /// Engineering guardrails only: these are NOT a measured support capacity.
  static const provisionalMaxFileBytes = 128 * 1024 * 1024;
  static const provisionalMaxFileRows = 1000000;

  Future<AssetFileTransferResult> importFromJsonStream(
    Stream<List<int>> input, {
    required Directory stagingRoot,
    AssetTransferLease? transferLease,
  }) async {
    _requireTopLevelImport();
    final lease = transferLease ?? await captureTransferLease();
    var operation = _newImportOperation();
    var replayed = false;
    var admitted = false;
    AssetFileTransferResult? result;
    await validateTransferLease(lease);
    final stage = await _DiskTransferGraph.open(stagingRoot);
    try {
      _checkTransferEpoch(lease);
      var rows = 0, bytes = 0;
      final digestOutput = _TransferDigestSink();
      final digest = sha256.startChunkedConversion(digestOutput);
      final scanner = _TransferJsonScanner((table, row) {
        if (++rows > provisionalMaxFileRows) {
          throw const FormatException('迁移记录超过暂定工程预算');
        }
        stage.append(table, row);
      }, (table, raw) => _checkImportBudget(
        raw,
        json: true,
        byteLimit: AssetServiceIo._rowByteLimit(table),
      ));
      Stream<List<int>> bounded() async* {
        await for (final chunk in input) {
          _checkTransferEpoch(lease);
          bytes += chunk.length;
          if (bytes > provisionalMaxFileBytes) {
            throw const FormatException('迁移文件超过暂定工程预算');
          }
          // The adapter never sends an unbounded caller chunk to UTF8/scanner.
          for (var start = 0; start < chunk.length; start += 4096) {
            final part = chunk.sublist(start, min(start + 4096, chunk.length));
            digest.add(part);
            yield part;
          }
        }
      }

      try {
        await for (final text in bounded().transform(utf8.decoder)) {
          scanner.feed(text);
        }
      } finally {
        digest.close();
      }
      final metadata = scanner
          .end(); // exact EOF before any target business write
      final sourceDigest = digestOutput.digest!.toString();
      final sourceSchema = metadata['schemaVersion'] as int;
      for (final table in AssetServiceIo._sourceColumns.keys) {
        for (final row in stage.rows(table)) {
          if (AssetServiceIo._normalizeSourceRow(table, row, sourceSchema)) {
            stage.replaceCurrent(row);
          }
        }
      }
      await _validateTransferGraph(
        stage,
        portableArchive: metadata['version'] == 2,
      );
      await validateTransferLease(lease);
      final counts = {
        for (final t in AssetServiceIo._jsonTables) t: stage.count(t),
      };
      final countsJson = jsonEncode(counts);
      final graph = stage;
      await _serializeImport(
        lease,
        () => _db.runOwnedTopLevelTransaction((write) async {
          write.claim(_db);
          await _guardTransferCommit(lease);
          await validateTransferLease(lease);
          final previous = await _completedImport(lease._owner, sourceDigest);
          if (previous != null) {
            operation = previous.operationId;
            replayed = true;
            return;
          }
          await _requireEmptyImportTarget(lease._owner);
          admitted = true;
          for (final table in AssetServiceIo._jsonTables) {
            for (final source in graph.rows(table)) {
              final row = _fileDestinationRow(
                graph,
                table,
                source,
                lease._owner,
                metadata['version'] == 2,
              );
              await _db.customStatement(
                'INSERT INTO "$table" (${row.keys.map((k) => '"$k"').join(',')}) VALUES (${row.keys.map((_) => '?').join(',')})',
                row.values.toList(),
              );
              if (source['id'] != null) {
                final id =
                    (await _db
                            .customSelect('SELECT last_insert_rowid() id')
                            .getSingle())
                        .read<int>('id');
                graph.mapId(table, source['id'] as int, id);
              }
            }
          }
          await _db.customStatement(
            'INSERT INTO asset_transfer_receipts(operation_id,user_id,source_version,source_schema,source_digest,counts_json) VALUES(?,?,?,?,?,?)',
            [
              operation,
              lease._owner,
              metadata['version'],
              metadata['schemaVersion'],
              sourceDigest,
              countsJson,
            ],
          );
          await validateTransferLease(lease);
        }),
      ); // DB-owned leaf acknowledgement is required by this API itself.
      await validateTransferLease(lease);
      final receipt = await _db
          .customSelect(
            'SELECT * FROM asset_transfer_receipts WHERE operation_id=? AND user_id=?',
            variables: [
              Variable.withString(operation),
              Variable.withString(lease._owner),
            ],
          )
          .getSingle();
      if (receipt.data['source_digest'] != sourceDigest ||
          receipt.data['counts_json'] != countsJson ||
          receipt.data['source_version'] != metadata['version'] ||
          receipt.data['source_schema'] != metadata['schemaVersion']) {
        throw StateError('迁移凭据读回不一致');
      }
      // Independently query every newly mapped row after actual COMMIT. Bounded
      // one-row SQL reads, not an account-sized returned list or snapshot.
      if (!replayed) {
        for (final table in AssetServiceIo._jsonTables) {
          for (final source in graph.rows(table)) {
            final expected = _fileDestinationRow(
              graph,
              table,
              source,
              lease._owner,
              metadata['version'] == 2,
            );
            if (source['id'] != null) {
              expected['id'] = graph.mapped(table, source['id'] as int);
            }
            final matches = await _db
                .customSelect(
                  'SELECT COUNT(*) n FROM "$table" WHERE ${expected.keys.map((k) => '"$k" IS ?').join(' AND ')}',
                  variables: [for (final v in expected.values) Variable(v)],
                )
                .getSingle();
            if (matches.read<int>('n') != 1) {
              throw StateError('迁移业务读回不一致');
            }
          }
        }
      }
      _db.markTablesUpdated(
        _db.allTables.where(
          (t) => AssetServiceIo._jsonTables.contains(t.actualTableName),
        ),
      );
      result = AssetFileTransferResult(
        operation,
        counts['asset_base']!,
        alreadyImported: replayed,
      );
    } catch (_) {
      if (admitted) throw AssetFileTransferNeedsCheck(operation);
      rethrow;
    } finally {
      try {
        await stage.close();
      } catch (_) {
        if (admitted) throw AssetFileTransferNeedsCheck(operation);
        rethrow;
      }
    }
    try {
      await validateTransferLease(
        lease,
      ); // includes cleanup await; never recapture
      _checkTransferEpoch(lease);
    } catch (_) {
      // COMMIT already happened. Withhold old-session result, but retain the
      // opaque exact operation needed for a fresh-authority read-only check.
      throw AssetFileTransferNeedsCheck(operation);
    }
    return result;
  }

  Map<String, dynamic> _fileDestinationRow(
    _DiskTransferGraph graph,
    String table,
    Map<String, dynamic> source,
    String owner,
    bool portable,
  ) {
    final row = Map<String, dynamic>.from(source)..remove('id');
    if (table == 'asset_base' && graph.hasItems(source['id'] as int)) {
      row['items_authoritative'] = 1;
    }
    for (final link in AssetServiceIo._jsonLinks.entries) {
      if (row[link.key] != null) {
        row[link.key] = graph.mapped(link.value, row[link.key] as int);
      }
    }
    if (table == 'points_reconciliation_operations') {
      if (portable) _bindPortableReconciliationOwner(row, owner);
      _remapReconciliationArchive(row, owner);
    }
    if (AssetServiceIo._jsonOwnerTables.contains(table)) row['user_id'] = owner;
    return row;
  }

  /// Exact-operation, current-authority SELECT only. Absence is deliberately
  /// unresolved: it never authorizes automatic re-import or creates a receipt.
  Future<AssetFileTransferCheck> checkFileTransfer(String operationId) async {
    final lease = await captureTransferLease();
    if (!RegExp(r'^[0-9a-f]{48}$').hasMatch(operationId)) {
      throw const FormatException('无效迁移操作标识');
    }
    final rows = await _db
        .customSelect(
          'SELECT operation_id FROM asset_transfer_receipts WHERE operation_id=? AND user_id=?',
          variables: [
            Variable.withString(operationId),
            Variable.withString(lease._owner),
          ],
        )
        .get();
    await validateTransferLease(lease);
    _checkTransferEpoch(lease);
    return rows.length == 1
        ? AssetFileTransferCheck.committed
        : AssetFileTransferCheck.notFoundNeedsCheck;
  }
}
