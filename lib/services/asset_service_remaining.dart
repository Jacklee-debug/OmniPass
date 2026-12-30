part of 'asset_service.dart';

/// 一条「还剩什么」：某个条目（或资产级余额）当前剩余量与到期信息。
class RemainingRightLine {
  const RemainingRightLine({
    required this.name,
    required this.itemType,
    required this.remaining,
    required this.unit,
    required this.expiresAt,
    required this.expired,
  });

  final String name;

  /// balance / times / points / miles / service / credit
  final String itemType;
  final double remaining;
  final String unit;
  final DateTime? expiresAt;

  /// 该条目自身是否已过期（过期条目不再算「还剩」）。
  final bool expired;
}

/// 一个资产下全部仍然可用的剩余权益。
class AssetRemainingRights {
  const AssetRemainingRights({
    required this.assetId,
    required this.name,
    required this.lifecycle,
    required this.lines,
  });

  final int assetId;
  final String name;
  final AssetLifecycle lifecycle;
  final List<RemainingRightLine> lines;

  bool get isEmpty => lines.isEmpty;
}

/// A-5 剩余权益：统计页按资产展开「还剩什么」。
///
/// 口径：
/// - 手动标为过期和已删除的权益不列入；有条目时，以各条目的期限为准；
/// - 保留仍持有的冻结和归档记录及其状态；
/// - 欠款（`debt`）不是权益，不列入；
/// - 无条目的旧数据按资产级 `remainingValue` 列一行。
extension AssetServiceRemaining on AssetService {
  Future<List<AssetRemainingRights>> getRemainingRights({DateTime? now}) {
    final at = now ?? AppDateUtils.now();
    // Keep the parent balance and batch states from the same snapshot, even
    // when a concurrent statistics load persists a batch expiry.
    return _readForCurrentSession(
      (userId) => _db.transaction(() => _remainingRightsFor(userId, at)),
    );
  }

  Future<List<AssetRemainingRights>> _remainingRightsFor(
    String userId,
    DateTime at,
  ) async {
    final assets = await _db.getAllAssets(userId: userId);

    final result = <AssetRemainingRights>[];

    for (final asset in assets) {
      if (asset.isDeleted || asset.status == 'expired') continue;
      final items = await _db.getItemsByAsset(asset.id, userId: userId);
      final lines = <RemainingRightLine>[];

      if (items.isEmpty && !asset.itemsAuthoritative) {
        final lifecycle = deriveAssetLifecycle(
          status: asset.status,
          isDeleted: asset.isDeleted,
          effectiveUntil: asset.effectiveUntil,
          now: at,
        );
        var remaining = asset.remainingValue;
        if (asset.assetType == 'points' &&
            isValidAssetQuantity(remaining, nonNegative: true)) {
          final batches = await _pointsBatchesFor(asset.id, userId);
          for (final batch in batches) {
            if (_isBatchDue(batch, at) &&
                isValidAssetQuantity(
                  batch.remainingAmount,
                  nonNegative: true,
                )) {
              remaining = (remaining - batch.remainingAmount).clamp(
                0.0,
                remaining,
              );
            }
          }
        }
        if (asset.assetType != 'debt' &&
            isValidAssetQuantity(remaining) &&
            remaining > 0 &&
            lifecycle != AssetLifecycle.expired) {
          lines.add(
            RemainingRightLine(
              name: asset.name?.trim().isNotEmpty == true
                  ? asset.name!
                  : '未命名权益',
              itemType: asset.assetType,
              remaining: remaining,
              unit: asset.valueUnit,
              expiresAt: asset.effectiveUntil,
              expired: false,
            ),
          );
        }
      } else {
        for (final item in items) {
          if (item.itemType == 'debt') continue;
          final start = item.startAt;
          if (start != null &&
              DateTime(start.year, start.month, start.day).isAfter(at)) {
            continue;
          }
          if (!isValidAssetQuantity(item.current) || item.current <= 0) {
            continue;
          }
          final expiresAt = item.expiresAt;
          final itemExpired =
              expiresAt != null &&
              AppDateUtils.isExpiredAtDayEnd(expiresAt, at);
          if (itemExpired) continue;
          lines.add(
            RemainingRightLine(
              name: item.name,
              itemType: item.itemType,
              remaining: item.current,
              unit: item.unit,
              expiresAt: expiresAt,
              expired: false,
            ),
          );
        }
      }

      if (lines.isEmpty) continue;
      result.add(
        AssetRemainingRights(
          assetId: asset.id,
          name: asset.name?.trim().isNotEmpty == true ? asset.name! : '未命名权益',
          lifecycle: deriveAssetLifecycle(
            status: asset.status,
            isDeleted: asset.isDeleted,
            effectiveUntil: _earliestExpiry(lines),
            now: at,
          ),
          lines: lines,
        ),
      );
    }

    // 快到期的排前面，其余按名称，保证展示顺序稳定。
    result.sort((a, b) {
      final aDate = _earliestExpiry(a.lines);
      final bDate = _earliestExpiry(b.lines);
      if (aDate == null && bDate == null) return a.name.compareTo(b.name);
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return aDate.compareTo(bDate);
    });
    return result;
  }

  DateTime? _earliestExpiry(List<RemainingRightLine> lines) {
    DateTime? earliest;
    for (final line in lines) {
      final date = line.expiresAt;
      if (date != null && (earliest == null || date.isBefore(earliest))) {
        earliest = date;
      }
    }
    return earliest;
  }
}
