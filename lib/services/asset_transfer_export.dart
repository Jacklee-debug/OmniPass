part of 'asset_service.dart';

typedef TransferCleanupCounts = ({int payments, int prices, int archives});

/// A completed bounded export, fully validated before any byte is produced.
/// The file lives under `stagingRoot`; the caller (a future Settings/file
/// adapter) owns atomic delivery and eventual deletion.
final class AssetExportArtifact {
  const AssetExportArtifact({
    required this.path,
    required this.sha256,
    required this.byteCount,
    required this.assetCount,
    this.cleanupCounts = (payments: 0, prices: 0, archives: 0),
  });
  final String path;
  final String sha256;
  final int byteCount;
  final int assetCount;
  final TransferCleanupCounts cleanupCounts;

  AssetExportArtifact deliveredTo(String path) => AssetExportArtifact(
    path: path,
    sha256: sha256,
    byteCount: byteCount,
    assetCount: assetCount,
    cleanupCounts: cleanupCounts,
  );
}

/// Export failed before delivery and plaintext cleanup also failed.
final class AssetExportCleanupFailure implements Exception {
  const AssetExportCleanupFailure(this.path);
  final String path;
  @override
  String toString() => '临时导出文件清理失败: $path';
}

extension AssetServiceFileExport on AssetService {
  /// Rows fetched per keyset page. A bounded-read engineering knob, not a
  /// measured capacity guarantee.
  static const exportPageSize = 256;

  /// Bounded, owner-scoped, ownerless v2 export written to a one-shot artifact
  /// file. The whole account is copied into the encrypted stage inside one
  /// consistent source read transaction, validated exactly once, portable-
  /// transformed in place, then emitted row-by-row — no account-sized list,
  /// map or JSON string is ever materialized in memory.
  Future<AssetExportArtifact> exportToFile({
    required Directory stagingRoot,
    AssetTransferLease? transferLease,
    bool cleanLegacy = false,
  }) async {
    final cleanup = cleanLegacy ? _LegacyExportCleanup() : null;
    final lease = transferLease ?? await captureTransferLease();
    final userId = lease._owner;
    await validateTransferLease(lease);
    final stage = await _DiskTransferGraph.open(stagingRoot);
    File? artifactFile;
    Directory? artifactDir;
    var delivered = false;
    try {
      late AssetExportArtifact artifact;
      try {
        _checkTransferEpoch(lease);
        // 1. Consistent snapshot: bounded keyset copy of all 13 tables into the
        //    encrypted stage, inside one source read transaction.
        await _db.transaction(() async {
          await _guardTransferCommit(lease);
          final filters = AssetServiceIo._accountFilters();
          for (final table in AssetServiceIo._jsonTables) {
            final filter = filters[table]!;
            final userIdBindings = '?'.allMatches(filter).length;
            final pageSize = table == AssetServiceIo._archiveTable ? 1 : exportPageSize;
            var lastRowid = 0;
            while (true) {
              final rows = await _db
                  .customSelect(
                    'SELECT *, rowid AS __rowid FROM "$table" '
                    'WHERE $filter AND rowid > ? ORDER BY rowid LIMIT ?',
                    variables: [
                      for (var i = 0; i < userIdBindings; i++)
                        Variable.withString(userId),
                      Variable.withInt(lastRowid),
                      Variable.withInt(pageSize),
                    ],
                  )
                  .get();
              if (rows.isEmpty) break;
              for (final row in rows) {
                final data = Map<String, dynamic>.from(row.data);
                lastRowid = data.remove('__rowid') as int;
                data.remove('user_id');
                if (cleanup == null ||
                    await _keepLegacyExportRow(table, data, cleanup)) {
                  stage.append(table, data);
                }
              }
              if (rows.length < pageSize) break;
            }
          }
          await validateTransferLease(lease);
        });
        await validateTransferLease(lease);

        // 2. Full-graph validation exactly once (indexes the stage graph; a
        //    second pass would collide on the disk graph's unique keys).
        await _validateTransferGraph(stage, portableArchive: false);

        // 3. Portable transform in place, inside rows() iteration so
        //    replaceCurrent targets the current row (V08): strip owner, recompute
        //    digest, then re-validate that one archive as ownerless.
        for (final row in stage.rows('points_reconciliation_operations')) {
          final evidence =
              jsonDecode(row['evidence_json'] as String)
                  as Map<String, dynamic>;
          evidence.remove('owner');
          row['evidence_json'] = canonicalReconciliationJson(evidence);
          final plan =
              jsonDecode(row['plan_json'] as String) as Map<String, dynamic>;
          plan['digest'] = sha256
              .convert(utf8.encode(row['evidence_json'] as String))
              .toString();
          row['plan_json'] = canonicalReconciliationJson(plan);
          stage.replaceCurrent(row);
          await _validateReconciliationArchive(row, portable: true);
        }
        await validateTransferLease(lease);

        // 4. Emit the artifact row-by-row, digesting the exact bytes.
        artifactDir = await stagingRoot.createTemp('asset-export-');
        artifactFile = File('${artifactDir.path}/export.json');
        final sink = artifactFile.openWrite();
        final digestSink = _TransferDigestSink();
        final digest = sha256.startChunkedConversion(digestSink);
        var bytes = 0;
        var rows = 0;
        void emit(String text) {
          final encoded = utf8.encode(text);
          bytes += encoded.length;
          if (bytes > AssetServiceFileTransfer.provisionalMaxFileBytes) {
            throw const FormatException('迁移文件超过暂定工程预算');
          }
          digest.add(encoded);
          sink.add(encoded);
        }

        try {
          emit(
            '{"format":"omnipass-assets","version":2,'
            '"schemaVersion":${_db.schemaVersion},'
            '"timestampEncoding":"unix-seconds","tables":{',
          );
          var firstTable = true;
          for (final table in AssetServiceIo._jsonTables) {
            emit('${firstTable ? '' : ','}"$table":[');
            firstTable = false;
            var firstRow = true;
            for (final row in stage.rows(table)) {
              final encoded = jsonEncode(row);
              if (utf8.encode(encoded).length > AssetServiceIo._rowByteLimit(table)) {
                throw const FormatException('单条迁移记录超过导入预算');
              }
              if (++rows > AssetServiceFileTransfer.provisionalMaxFileRows) {
                throw const FormatException('迁移记录超过暂定工程预算');
              }
              emit('${firstRow ? '' : ','}$encoded');
              firstRow = false;
            }
            emit(']');
          }
          emit('}}');
          await sink.flush();
          digest.close();
        } finally {
          await sink.close();
        }
        // 明文 artifact 交付前收紧权限（防其他进程/备份读取）。
        try {
          Process.runSync('chmod', ['600', artifactFile.path]);
        } catch (_) {
          // chmod 失败不阻断导出（沙箱测试环境限制；生产环境正常）。
        }
        await validateTransferLease(lease);
        _checkTransferEpoch(lease);
        artifact = AssetExportArtifact(
          path: artifactFile.path,
          sha256: digestSink.digest!.toString(),
          byteCount: bytes,
          assetCount: stage.count('asset_base'),
          cleanupCounts: cleanup?.counts ?? (payments: 0, prices: 0, archives: 0),
        );
      } finally {
        await stage.close();
      }
      // Closing the encrypted stage is asynchronous and can fail or outlive
      // the initiating session. Admit only after cleanup and final validation.
      await validateTransferLease(lease);
      _checkTransferEpoch(lease);
      delivered = true;
      return artifact;
    } finally {
      if (!delivered && artifactDir != null) {
        try {
          if (await artifactDir.exists()) {
            await artifactDir.delete(recursive: true);
          }
        } catch (_) {
          throw AssetExportCleanupFailure(artifactDir.path);
        }
      }
    }
  }
}
