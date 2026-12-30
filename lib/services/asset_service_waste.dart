part of 'asset_service.dart';

/// 一条浪费明细：某项权益过期时仍然剩余、且没有被用掉的那部分。
///
/// 金额三态（与实付口径一致，不猜）：
/// - `amountCents != null && !estimated`：已知实付折算（确定值）
/// - `amountCents != null && estimated`：用参考成本折算，必须标「参考估算」
/// - `amountCents == null`：没有支付证据也没有成本，金额未知
class WasteLine {
  const WasteLine({
    required this.assetId,
    required this.name,
    required this.expiredAt,
    required this.remaining,
    required this.unit,
    required this.amountCents,
    required this.estimated,
  });

  final int assetId;
  final String name;

  /// 手动过期时可能没有已发生的期限，此时只进入总计。
  final DateTime? expiredAt;
  final double remaining;
  final String unit;
  final int? amountCents;
  final bool estimated;
}

/// 按月聚合的一桶浪费。
class WasteMonthBucket {
  WasteMonthBucket(this.month);

  /// `yyyy-MM`
  final String month;
  BigInt exactKnownCents = BigInt.zero;
  BigInt exactEstimatedCents = BigInt.zero;
  int knownCount = 0;
  int unknownCount = 0;

  int get knownCents => _wasteCentsAsInt(exactKnownCents);
  int get estimatedCents => _wasteCentsAsInt(exactEstimatedCents);
  bool get isEmpty =>
      knownCount == 0 &&
      exactEstimatedCents == BigInt.zero &&
      unknownCount == 0;
}

/// 浪费分析结果（只读派生，不落库）。
class WasteSummary {
  const WasteSummary({
    required this.lines,
    required this.exactKnownCents,
    required this.exactEstimatedCents,
    required this.knownCount,
    required this.unknownCount,
  });

  final List<WasteLine> lines;

  /// 已知实付折算的浪费合计（分）。
  final BigInt exactKnownCents;
  final int knownCount;

  /// 参考成本折算的浪费合计（分），展示时必须标注「参考估算」。
  final BigInt exactEstimatedCents;

  int get knownCents => _wasteCentsAsInt(exactKnownCents);
  int get estimatedCents => _wasteCentsAsInt(exactEstimatedCents);

  /// 无法折算金额的项数。
  final int unknownCount;

  bool get isEmpty => lines.isEmpty;

  List<WasteMonthBucket> get monthsByDescending {
    final buckets = <String, WasteMonthBucket>{};
    for (final line in lines) {
      final date = line.expiredAt;
      if (date == null) continue;
      final key =
          '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}';
      final bucket = buckets.putIfAbsent(key, () => WasteMonthBucket(key));
      if (line.amountCents == null) {
        bucket.unknownCount++;
      } else if (line.estimated) {
        bucket.exactEstimatedCents += BigInt.from(line.amountCents!);
      } else {
        bucket.exactKnownCents += BigInt.from(line.amountCents!);
        bucket.knownCount++;
      }
    }
    final list = buckets.values.toList()
      ..sort((a, b) => b.month.compareTo(a.month));
    return list;
  }
}

int _wasteCentsAsInt(BigInt cents) {
  if (!cents.isValidInt) throw StateError('浪费金额合计超出 int 范围');
  return cents.toInt();
}

/// 浪费 = 过期时仍剩余、且未用掉的权益按单价折算的金额。
///
/// 口径（与契约 5.4「实付≠资产减值」一致）：
/// - 只统计**已过期**的权益（含手动置为 expired 的）剩余部分；
/// - 支付和数量可归属同一批次时按实付折算。无成本事件时，能确认范围的
///   `acquireCost` 标作「参考估算」。范围或成本不明确时保留数量，金额未知；
/// - 单位本身就是钱（元/¥/CNY）时，剩余量直接就是金额，不需要单价；
/// - 剩余为 0 的项不产生浪费，不列入。
extension AssetServiceWaste on AssetService {
  Future<WasteSummary> getWasteAnalysis({DateTime? now}) async {
    final epoch = SessionNotificationAction.commitEpoch;
    final generation = epoch.value;
    final userId = await _requireCurrentUserId();
    final summary = await _db.transaction(() async {
      final at = now ?? DateTime.now();
      final assets = await _db.getAllAssets(userId: userId);
      final costEventsByAsset = await _wasteCostEventsByAsset(userId);

      final lines = <WasteLine>[];

      for (final asset in assets) {
        final lifecycle = deriveAssetLifecycle(
          status: asset.status,
          isDeleted: asset.isDeleted,
          effectiveUntil: asset.effectiveUntil,
          now: at,
        );
        final items = await _db.getItemsByAsset(asset.id, userId: userId);
        final hasItems = items.isNotEmpty || asset.itemsAuthoritative;
        final costEvent = costEventsByAsset[asset.id];

        if (hasItems) {
          final eventItemId = costEvent?.readNullable<int>('item_id');
          // 条目过期以自己的日期为准，整体手动过期也停止使用。
          for (final item in items) {
            final expiresAt = _occurredExpiry(item.expiresAt, at);
            if (expiresAt == null && asset.status != 'expired') continue;
            if (const {
              'debt',
              'credit',
              'credits',
              'usage_quota',
            }.contains(item.itemType)) {
              continue;
            }
            final remaining = item.current;
            if (!isValidAssetQuantity(remaining) || remaining <= 0) continue;
            final resolved = _wasteAmountCents(
              remaining: remaining,
              unit: item.unit,
              isBalance: item.itemType == 'balance',
              totalQuantity: items.length == 1 || eventItemId == item.id
                  ? item.baseline
                  : null,
              itemId: item.id,
              costEvent: costEvent,
              acquireCost: asset.acquireCost,
            );
            lines.add(
              WasteLine(
                assetId: asset.id,
                name: item.name,
                expiredAt: expiresAt,
                remaining: remaining,
                unit: item.unit,
                amountCents: resolved.$1,
                estimated: resolved.$2,
              ),
            );
          }
          continue;
        }

        // 资产级（无条目旧数据）：整体过期时剩余部分全算浪费。
        if (lifecycle != AssetLifecycle.expired) continue;
        final effectiveUntil = _occurredExpiry(asset.effectiveUntil, at);
        if (asset.assetType == 'debt' || asset.assetType == 'credit') continue;
        final remaining = asset.remainingValue;
        if (!isValidAssetQuantity(remaining) || remaining <= 0) continue;
        final resolved = _wasteAmountCents(
          remaining: remaining,
          unit: asset.valueUnit,
          isBalance: asset.assetType == 'stored_value',
          totalQuantity: asset.totalValue,
          costEvent: costEvent,
          acquireCost: asset.acquireCost,
        );
        lines.add(
          WasteLine(
            assetId: asset.id,
            name: asset.name?.trim().isNotEmpty == true ? asset.name! : '未命名权益',
            expiredAt: effectiveUntil,
            remaining: remaining,
            unit: asset.valueUnit,
            amountCents: resolved.$1,
            estimated: resolved.$2,
          ),
        );
      }

      var knownCents = BigInt.zero;
      var estimatedCents = BigInt.zero;
      var knownCount = 0;
      var unknownCount = 0;
      for (final line in lines) {
        final amount = line.amountCents;
        if (amount == null) {
          unknownCount++;
        } else if (line.estimated) {
          estimatedCents += BigInt.from(amount);
        } else {
          knownCents += BigInt.from(amount);
          knownCount++;
        }
      }

      return WasteSummary(
        lines: lines,
        exactKnownCents: knownCents,
        exactEstimatedCents: estimatedCents,
        knownCount: knownCount,
        unknownCount: unknownCount,
      );
    });
    if (await _requireCurrentUserId() != userId || epoch.value != generation) {
      throw const ExpiredBusinessIntent();
    }
    return summary;
  }

  DateTime? _occurredExpiry(DateTime? deadline, DateTime now) =>
      deadline != null && AppDateUtils.isExpiredAtDayEnd(deadline, now)
      ? deadline
      : null;

  /// 返回 (金额分, 是否参考估算)。
  (int?, bool) _wasteAmountCents({
    required double remaining,
    required String unit,
    required bool isBalance,
    required double? totalQuantity,
    int? itemId,
    required QueryRow? costEvent,
    required double? acquireCost,
  }) {
    if (isBalance && _isMoneyUnit(unit)) {
      final whole = remaining.truncate();
      return (whole * 100 + ((remaining - whole) * 100).round(), false);
    }
    if (totalQuantity == null ||
        !isValidAssetQuantity(totalQuantity) ||
        totalQuantity < remaining) {
      return (null, false);
    }

    // Only one identified acquisition can cover this denominator. Additional
    // inflows, unresolved cash or refunds require a cost allocation we lack.
    final event = costEvent;
    if (event != null && event.read<int>('event_count') == 1) {
      final eventItemId = event.readNullable<int>('item_id');
      final cents = event.readNullable<int>('paid_amount_cents');
      final direction = event.readNullable<String>('cash_direction');
      final currency = event.readNullable<String>('paid_currency');
      if (event.read<String>('tx_type') == 'purchase' &&
          event.read<String>('tx_direction') == 'in' &&
          event.read<double>('tx_amount') == totalQuantity &&
          event.read<String>('tx_unit').trim() == unit.trim() &&
          (eventItemId == null || eventItemId == itemId)) {
        if (direction == 'none' && cents == 0) return (0, false);
        if (direction == 'out' &&
            currency == 'CNY' &&
            cents != null &&
            cents > 0 &&
            cents <= kAmountMaxCents) {
          return ((remaining * (cents / totalQuantity)).round(), false);
        }
      }
    }
    if (costEvent == null &&
        acquireCost != null &&
        acquireCost.isFinite &&
        acquireCost > 0 &&
        acquireCost <= kAmountMaxCents / 100) {
      return ((remaining * (acquireCost * 100 / totalQuantity)).round(), true);
    }
    return (null, false);
  }

  bool _isMoneyUnit(String unit) {
    final normalized = unit.trim();
    return normalized == '元' ||
        normalized == '¥' ||
        normalized == '￥' ||
        normalized == 'CNY' ||
        normalized == '人民币';
  }

  Future<Map<int, QueryRow>> _wasteCostEventsByAsset(String userId) async {
    final rows = await _db
        .customSelect(
          """
      SELECT l.asset_id, COUNT(*) AS event_count,
             MIN(l.item_id) AS item_id, MIN(l.tx_type) AS tx_type,
             MIN(l.tx_direction) AS tx_direction, MIN(l.tx_amount) AS tx_amount,
             MIN(l.tx_unit) AS tx_unit, MIN(l.cash_direction) AS cash_direction,
             MIN(l.paid_amount_cents) AS paid_amount_cents,
             MIN(l.paid_currency) AS paid_currency
      FROM transaction_ledger l
      JOIN asset_base a ON a.id = l.asset_id
      WHERE a.user_id = ? AND a.is_deleted = 0 AND (
        l.cash_direction IN ('out', 'in') OR l.tx_type IN
          ('purchase', 'renewal', 'recharge', 'earn', 'refund', 'bill', 'adjust')
      )
      GROUP BY l.asset_id
      """,
          variables: [Variable.withString(userId)],
        )
        .get();
    return {for (final row in rows) row.read<int>('asset_id'): row};
  }
}
