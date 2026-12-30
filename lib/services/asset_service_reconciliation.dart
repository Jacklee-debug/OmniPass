part of 'asset_service.dart';

/// Immutable current evidence, not proof of a particular migration or user intent.
class PointsReconciliationPreview {
  final int assetId;
  final String owner;
  final int generation;
  final List<AssetItem> items;
  final bool isCandidate;
  final String evidenceJson;
  String get digest => sha256.convert(utf8.encode(evidenceJson)).toString();
  const PointsReconciliationPreview._(
    this.assetId,
    this.owner,
    this.generation,
    this.items,
    this.isCandidate,
    this.evidenceJson,
  );
}

enum PointsReconciliationStatus {
  applied,
  alreadyApplied,
  staleSnapshot,
  rejected,
  archiveTooLarge,
  cancelled,

  /// 调用方持有外层事务/作用域引擎时拒绝：嵌套 RELEASE 不是耐久 COMMIT，
  /// 不得在跨 store 身份或通知发布前把内层返回当作已提交。
  unsupportedTransaction,
}

/// Largest quantity that retains unit-level precision in a double.
const maxReconciliationQuantity = maxAssetQuantity;

bool validReconciliationQuantity(double value) =>
    isValidAssetQuantity(value, nonNegative: true);

class PointsReconciliationChange {
  final int itemId;
  final double current;
  final bool confirmBaseline;
  final double? baseline;
  const PointsReconciliationChange({
    required this.itemId,
    required this.current,
    this.confirmBaseline = false,
    this.baseline,
  });
}

class PointsReconciliationPlan {
  final String operationId;
  final PointsReconciliationPreview preview;
  final List<PointsReconciliationChange> changes;
  PointsReconciliationPlan({
    required this.operationId,
    required this.preview,
    required List<PointsReconciliationChange> changes,
  }) : changes = List.unmodifiable(changes);
}

class _ExpiredReconciliation implements Exception {
  const _ExpiredReconciliation();
}

class _StaleReconciliation implements Exception {
  const _StaleReconciliation();
}

DateTime? _reconciliationDate(Object? date) => date == null
    ? null
    : DateTime.fromMillisecondsSinceEpoch((date as int) * 1000);

bool _reconciliationDateExpired(DateTime? date, DateTime now) =>
    date != null && AppDateUtils.isExpiredAtDayEnd(date, now);

String _reconciliationExpiry(Map<String, dynamic> evidence, DateTime now) {
  String category(Object? rawDate) {
    final date = _reconciliationDate(rawDate);
    if (date == null) return 'undated';
    return _reconciliationDateExpired(date, now) ? 'expired' : 'available';
  }

  return canonicalReconciliationJson({
    'parent': category((evidence['parent'] as List).single['effective_until']),
    'items': [
      for (final item in evidence['items'] as List)
        [item['id'], category(item['expires_at'])],
    ],
    'batches': [
      for (final batch in evidence['batches'] as List)
        [batch['id'], category(batch['expires_at'])],
    ],
  });
}

extension AssetServiceReconciliation on AssetService {
  Future<PointsReconciliationStatus> applyPointsReconciliation(
    PointsReconciliationPlan plan, {
    required bool confirmed,
  }) async {
    if (!confirmed) return PointsReconciliationStatus.cancelled;
    // A nested completion is only RELEASE, not a durable COMMIT. Reject any
    // scoped engine (including exclusively(), which can hide an outer
    // transaction) before touching SQL, items, operation records or any
    // cross-store side effect the caller would publish after this returns.
    // ignore: invalid_use_of_internal_member
    if (!identical(_db.resolvedEngine, _db)) {
      return PointsReconciliationStatus.unsupportedTransaction;
    }
    final preview = plan.preview;
    final generation = SessionNotificationAction.generationChanges.value;
    bool live() =>
        generation == preview.generation &&
        generation == SessionNotificationAction.generationChanges.value;
    final owner = await _currentUserId();
    if (!live() || owner == null || owner != preview.owner) {
      return PointsReconciliationStatus.rejected;
    }
    final changes = plan.changes.toList()
      ..sort((a, b) => a.itemId.compareTo(b.itemId));
    if (plan.operationId.trim().isEmpty ||
        plan.operationId.length > 200 ||
        changes.isEmpty ||
        changes.map((c) => c.itemId).toSet().length != changes.length ||
        changes.any(
          (c) =>
              !validReconciliationQuantity(c.current) ||
              (!c.confirmBaseline && c.baseline != null) ||
              (c.baseline != null && !validReconciliationQuantity(c.baseline!)),
        )) {
      return PointsReconciliationStatus.rejected;
    }
    final binding = canonicalReconciliationJson({
      'assetId': preview.assetId,
      'digest': preview.digest,
      'changes': [
        for (final c in changes)
          {
            'itemId': c.itemId,
            'current': c.current,
            'confirmBaseline': c.confirmBaseline,
            'baseline': c.baseline,
          },
      ],
    });
    try {
      return await _db.transaction(() async {
        final existing =
            await (_db.select(_db.pointsReconciliationOperations)..where(
                  (r) =>
                      r.userId.equals(owner) &
                      r.operationId.equals(plan.operationId),
                ))
                .getSingleOrNull();
        if (!live() || await _currentUserId() != owner || !live()) {
          throw const _ExpiredReconciliation();
        }
        if (existing != null) {
          return existing.planJson == binding
              ? PointsReconciliationStatus.alreadyApplied
              : PointsReconciliationStatus.rejected;
        }
        final fresh = await _pointsEvidence(preview.assetId, owner, generation);
        if (!live() || await _currentUserId() != owner || !live()) {
          throw const _ExpiredReconciliation();
        }
        if (fresh == null || fresh.digest != preview.digest) {
          return PointsReconciliationStatus.staleSnapshot;
        }
        if (!fresh.isCandidate ||
            changes.any(
              (c) => !fresh.items.any(
                (i) => i.id == c.itemId && i.itemType == 'points',
              ),
            )) {
          return PointsReconciliationStatus.rejected;
        }
        final proposed = {
          for (final change in changes) change.itemId: change.current,
        };
        final totals = <String, double>{};
        for (final item in fresh.items) {
          if (item.itemType != 'points') continue;
          final total =
              (totals[item.unit] ?? 0) + (proposed[item.id] ?? item.current);
          if (!total.isFinite) return PointsReconciliationStatus.rejected;
          totals[item.unit] = total;
        }
        final result = canonicalReconciliationJson({
          'status': 'applied',
          'changes': jsonDecode(binding)['changes'],
        });
        final createdAt = DateTime.now();
        final wire = <String, dynamic>{
          'id': kPortableIntegerLimit,
          'operation_id': plan.operationId,
          'plan_json': binding,
          'evidence_json': preview.evidenceJson,
          'result_json': result,
          'created_at': createdAt.millisecondsSinceEpoch ~/ 1000,
        };
        try {
          _checkReconciliationArchiveBudget(wire);
          _checkImportBudget(
            jsonEncode(wire),
            json: true,
            byteLimit: AssetServiceIo._maxArchiveWireBytes,
          );
        } on FormatException {
          return PointsReconciliationStatus.archiveTooLarge;
        }
        final originalEvidence =
            jsonDecode(preview.evidenceJson) as Map<String, dynamic>;
        try {
          verifyReconciliationSnapshot(originalEvidence, preview.assetId);
        } on FormatException {
          return PointsReconciliationStatus.rejected;
        }
        final expiry = originalEvidence['expiry'] as Map<String, dynamic>;
        final ranges = <CommitAdmissionRange>[];
        void bindExpiry(Object? date, Object? category) {
          if (date == null) return;
          final d = DateTime.fromMillisecondsSinceEpoch((date as int) * 1000);
          final end = DateTime(
            d.year,
            d.month,
            d.day + 1,
          ).millisecondsSinceEpoch;
          ranges.add(
            CommitAdmissionRange.wall(
              reconciliationClock,
              minimum: category == 'expired' ? end : null,
              maximum: category == 'expired' ? null : end,
            ),
          );
        }

        bindExpiry(
          (originalEvidence['parent'] as List).single['effective_until'],
          expiry['parent'],
        );
        for (final group in ['items', 'batches']) {
          final rows = originalEvidence[group] as List;
          final categories = expiry[group] as List;
          for (var i = 0; i < rows.length; i++) {
            bindExpiry(rows[i]['expires_at'], categories[i][1]);
          }
        }
        final guard = CommitAdmissionGuard(
          leases: [SessionNotificationAction.commitEpoch.capture(generation)],
          ranges: ranges,
          invalidLease: const _ExpiredReconciliation(),
          invalidTime: const _StaleReconciliation(),
        );

        // No callback or injected function can enter the final native seam.
        // Freeze evidence bounds before the first business write; the leaf only
        // compares closed epoch/clock values after interceptor/scheduler awaits.
        await _db.requireCommitAdmission(guard);
        for (final change in changes) {
          if (!live()) throw const _ExpiredReconciliation();
          await (_db.update(_db.assetItems)..where(
                (i) =>
                    i.id.equals(change.itemId) &
                    i.userId.equals(owner) &
                    i.assetId.equals(preview.assetId),
              ))
              .write(
                AssetItemsCompanion(
                  current: Value(change.current),
                  baseline: change.confirmBaseline
                      ? Value(change.baseline)
                      : const Value.absent(),
                  updatedAt: Value(DateTime.now()),
                ),
              );
        }
        if (!live()) throw const _ExpiredReconciliation();
        await _db
            .into(_db.pointsReconciliationOperations)
            .insert(
              PointsReconciliationOperationsCompanion.insert(
                userId: owner,
                operationId: plan.operationId,
                planJson: binding,
                evidenceJson: preview.evidenceJson,
                resultJson: result,
                createdAt: createdAt,
              ),
            );
        if (await _currentUserId() != owner || !live()) {
          throw const _ExpiredReconciliation();
        }
        guard.check();
        return PointsReconciliationStatus.applied;
      });
    } on _ExpiredReconciliation {
      return PointsReconciliationStatus.rejected;
    } on _StaleReconciliation {
      return PointsReconciliationStatus.staleSnapshot;
    }
  }

  Future<PointsReconciliationPreview?> previewPointsReconciliation(
    int assetId,
  ) async {
    final generation = SessionNotificationAction.generationChanges.value;
    final owner = await _requireCurrentUserId();
    if (generation != SessionNotificationAction.generationChanges.value) {
      return null;
    }
    return _db.transaction(() async {
      final preview = await _pointsEvidence(assetId, owner, generation);
      if (await _requireCurrentUserId() != owner ||
          generation != SessionNotificationAction.generationChanges.value) {
        return null;
      }
      return preview;
    });
  }

  Future<PointsReconciliationPreview?> _pointsEvidence(
    int assetId,
    String owner,
    int generation,
  ) async {
    final parent = await _db.getAssetById(assetId, userId: owner);
    if (parent == null || parent.assetType != 'points') return null;
    final items = await _db.getItemsByAsset(assetId, userId: owner);
    // A corrupt cross-owner child is never evidence for this account.
    final foreign = await _db
        .customSelect(
          'SELECT id FROM asset_items WHERE asset_id = ? AND user_id != ?',
          variables: [Variable.withInt(assetId), Variable.withString(owner)],
        )
        .get();
    if (foreign.isNotEmpty) return null;
    final evidence = <String, Object?>{
      // Archive envelope version; transfer validates the business row shape
      // separately against the known additive schema changes.
      'schemaVersion': 14,
      'owner': owner,
    };
    Future<List<Map<String, Object?>>> rows(
      String table,
      String filter,
    ) async =>
        (await _db
                .customSelect(
                  'SELECT * FROM $table WHERE $filter ORDER BY id',
                  variables: [Variable.withInt(assetId)],
                )
                .get())
            .map((r) => Map<String, Object?>.from(r.data)..remove('user_id'))
            .toList();
    evidence['parent'] = await rows('asset_base', 'id = ?');
    evidence['items'] = await rows('asset_items', 'asset_id = ?');
    final extensions = await rows('asset_points', 'asset_id = ?');
    evidence['extensions'] = extensions;
    final batches = await rows(
      'points_batch',
      'asset_points_id IN (SELECT id FROM asset_points WHERE asset_id = ?)',
    );
    evidence['batches'] = batches;
    evidence['ledger'] = await rows('transaction_ledger', 'asset_id = ?');
    final now = reconciliationClock();
    evidence['expiry'] = jsonDecode(_reconciliationExpiry(evidence, now));
    final points = items.where((i) => i.itemType == 'points').toList();
    // Older parents and migrated/UI items use these two generic spellings.
    String comparisonUnit(String unit) => unit == '分' ? '积分' : unit;
    // A dated source still proves its unit after expiry, with zero available.
    double available(double quantity, DateTime? expiry) =>
        _reconciliationDateExpired(expiry, now) ? 0 : quantity;

    final quantities = <String, double>{};
    for (final item in points) {
      final unit = comparisonUnit(item.unit);
      quantities[unit] =
          (quantities[unit] ?? 0) + available(item.current, item.expiresAt);
    }
    final batchesByExtension = <int, double>{};
    var activeBatchTotal = 0.0;
    var expiredActiveTotal = 0.0;
    var validActiveBatches = true;
    for (final batch in batches) {
      final extensionId = batch['asset_points_id'] as int;
      final active = batch['status'] == 'active';
      final amount = (batch['remaining_amount'] as num).toDouble();
      final expiry = _reconciliationDate(batch['expires_at']);
      final remaining = active ? available(amount, expiry) : 0.0;
      batchesByExtension[extensionId] =
          (batchesByExtension[extensionId] ?? 0) + remaining;
      if (active) {
        validActiveBatches &= validReconciliationQuantity(amount);
        activeBatchTotal += amount;
        if (_reconciliationDateExpired(expiry, now)) {
          expiredActiveTotal += amount;
        }
      }
    }
    final legacy =
        batches.isNotEmpty ||
        extensions.any(
          (row) => row['legacy_source'] != 0 && row['legacy_source'] != false,
        ) ||
        points.any((item) => item.total != 0 || item.used != 0);
    // Historical cumulative fields can be defaults even for an active account.
    // Keep them in the evidence without using them to infer a discrepancy.
    const tolerance = 0.000001;
    final parentUnit = comparisonUnit(parent.valueUnit);
    final itemQuantityForParent = quantities[parentUnit];
    // Only adjust a legacy parent that is accounted for by its active batches.
    // A partial or cross-unit batch history cannot explain away a discrepancy.
    final batchesExplainParent =
        extensions.length == 1 &&
        comparisonUnit(extensions.single['points_unit'] as String) ==
            parentUnit &&
        validActiveBatches &&
        validReconciliationQuantity(parent.remainingValue) &&
        (parent.remainingValue - activeBatchTotal).abs() <= tolerance;
    final parentAvailable = available(
      batchesExplainParent
          ? max(0.0, parent.remainingValue - expiredActiveTotal)
          : parent.remainingValue,
      parent.effectiveUntil,
    );
    final conflict =
        (itemQuantityForParent != null &&
            (parentAvailable - itemQuantityForParent).abs() > tolerance) ||
        extensions.any((extension) {
          final batchTotal = batchesByExtension[extension['id']];
          final itemQuantity =
              quantities[comparisonUnit(extension['points_unit'] as String)];
          return batchTotal != null &&
              itemQuantity != null &&
              (batchTotal - itemQuantity).abs() > tolerance;
        });
    return PointsReconciliationPreview._(
      assetId,
      owner,
      generation,
      List.unmodifiable(items),
      points.isNotEmpty && legacy && conflict,
      canonicalReconciliationJson(evidence),
    );
  }
}
