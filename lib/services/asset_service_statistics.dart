part of 'asset_service.dart';

/// 只读事实投影；父字段仅适配无条目旧数据，绝不覆盖条目的空值或零值。
/// 持久化标记在最后条目删除后仍保留条目事实源。
class AssetFactProjection {
  final AssetBaseData asset;
  final List<AssetItem> items;

  AssetFactProjection({required this.asset, required this.items});

  Map<String, Map<String, double>> get currentByTypeAndUnit =>
      quantitySummary.byTypeAndUnit;

  String get varietyLabel {
    final name = asset.subCategory?.trim();
    return name == null || name.isEmpty ? '未标注权益类型' : name;
  }

  Iterable<String> get quotaLabels sync* {
    final now = AppDateUtils.now();
    for (final item in items.where((e) => e.itemType == 'usage_quota')) {
      final start = item.startAt;
      if ((start != null &&
              DateTime(start.year, start.month, start.day).isAfter(now)) ||
          (item.expiresAt != null &&
              AppDateUtils.isExpiredAtDayEnd(item.expiresAt!, now))) {
        continue;
      }
      yield '${item.name} ${itemNumber(item.current)} ${item.unit}';
    }
  }

  String get quantityTitle {
    final types = currentByTypeAndUnit.keys.toList();
    if (types.length != 1) return '条目汇总';
    return switch (types.single) {
      'balance' => '可用余额',
      'points' => '积分余额',
      'mileage' || 'miles' => '里程余额',
      'credit' || 'credits' => '可用额度',
      'debt' => '待还欠款',
      'times' => '剩余次数',
      'duration' => '剩余时长',
      'ticket' => '剩余张数',
      _ => '条目汇总',
    };
  }

  ({Map<String, Map<String, double>> byTypeAndUnit, int excludedCount})
  get quantitySummary {
    final result = <String, Map<String, double>>{};
    var excluded = 0;
    void add(String type, String unit, double current) {
      if (type == 'membership' || type == 'service') return;
      if (!isValidAssetQuantity(
        current,
        nonNegative: isRewardQuantityType(type),
      )) {
        excluded++;
        return;
      }
      final units = result.putIfAbsent(type, () => {});
      units[unit] = (units[unit] ?? 0) + current;
    }

    if (items.isEmpty && !asset.itemsAuthoritative) {
      final type = switch (asset.assetType) {
        'stored_value' => 'balance',
        'subscription' => 'membership',
        _ => asset.assetType,
      };
      if (type != AssetTypes.other ||
          asset.remainingValue != 0 ||
          asset.valueUnit.isNotEmpty) {
        add(type, asset.valueUnit, asset.remainingValue);
      }
    } else {
      for (final item in items) {
        // A quota belongs to this specific account, product and batch.
        // Even identical units from different pools are not interchangeable.
        if (item.itemType == 'usage_quota') continue;
        final now = AppDateUtils.now();
        if (item.startAt != null &&
            DateTime(
              item.startAt!.year,
              item.startAt!.month,
              item.startAt!.day,
            ).isAfter(now)) {
          continue;
        }
        if (item.itemType != 'debt' &&
            item.expiresAt != null &&
            AppDateUtils.isExpiredAtDayEnd(
              item.expiresAt!,
              AppDateUtils.now(),
            )) {
          continue;
        }
        add(item.itemType, item.unit, item.current);
      }
    }
    return (byTypeAndUnit: result, excludedCount: excluded);
  }

  AssetLifecycle lifecycleAt(DateTime now) {
    final base = deriveAssetLifecycle(
      status: asset.status,
      isDeleted: asset.isDeleted,
      effectiveUntil: effectiveUntil,
      now: now,
    );
    if (!tracksExpiryDates(status: asset.status, isDeleted: asset.isDeleted) ||
        items.isEmpty) {
      return base;
    }
    final expired = items
        .where(
          (item) =>
              item.itemType != 'debt' &&
              item.expiresAt != null &&
              AppDateUtils.isExpiredAtDayEnd(item.expiresAt!, now),
        )
        .length;
    if (expired > 0 && expired < items.length) {
      return AssetLifecycle.partiallyExpired;
    }
    return base;
  }

  DateTime? get nextDeadline {
    if (items.isEmpty) return effectiveUntil;
    final dates =
        items
            .map((item) => item.expiresAt)
            .whereType<DateTime>()
            .where(
              (date) =>
                  !AppDateUtils.isExpiredAtDayEnd(date, AppDateUtils.now()),
            )
            .toList()
          ..sort();
    return dates.isEmpty ? null : dates.first;
  }

  /// 最近子条目期限只供投影，不作为订阅服务期写回。
  DateTime? get effectiveUntil {
    if (items.isEmpty) {
      return asset.itemsAuthoritative ? null : asset.effectiveUntil;
    }
    DateTime? earliest;
    for (final item in items) {
      if (item.itemType == 'debt') continue;
      final date = item.expiresAt;
      if (date != null && (earliest == null || date.isBefore(earliest))) {
        earliest = date;
      }
    }
    return earliest;
  }
}

/// 实付统计（契约九）：已知实付按币种、未知笔数、性质待确认条数、权益减值。
///
/// 只读派生：不从资产主表累计字段推断，也不把「权益数量」当钱。
class PaidSummary {
  const PaidSummary({
    Map<String, int> knownByCurrency = const {},
    Map<String, BigInt>? exactKnownByCurrency,
    required this.unknownCount,
    required this.pendingCount,
    required this.depletionYuan,
    this.paymentCount = 0,
    this.unknownPaymentCount = 0,
    int baseTotalCents = 0,
    BigInt? exactBaseTotalCents,
    this.unconvertedCount = 0,
  }) : _knownByCurrency = knownByCurrency,
       _exactKnownByCurrency = exactKnownByCurrency,
       _baseTotalCents = baseTotalCents,
       _exactBaseTotalCents = exactBaseTotalCents;

  /// 币种 → 整数分合计（只含 `cash_direction='out'` 且金额已知）。
  final Map<String, int> _knownByCurrency;
  final Map<String, BigInt>? _exactKnownByCurrency;
  Map<String, BigInt> get exactKnownByCurrency =>
      _exactKnownByCurrency ??
      _knownByCurrency.map(
        (currency, cents) => MapEntry(currency, BigInt.from(cents)),
      );

  /// Compatibility accessor for callers requiring machine integers.
  Map<String, int> get knownByCurrency => _exactKnownByCurrency == null
      ? _knownByCurrency
      : _exactKnownByCurrency.map(
          (currency, cents) => MapEntry(currency, _knownCentsAsInt(cents)),
        );

  int _knownCentsAsInt(BigInt cents) {
    if (!cents.isValidInt) {
      throw StateError('原币实付合计超出 int 范围，请读取 exactKnownByCurrency');
    }
    return cents.toInt();
  }

  final int unknownCount; // out + 金额未知
  final int pendingCount; // 性质待确认（cash_direction IS NULL）
  final double depletionYuan; // 权益减值（consume/expire 且单位为元）
  /// 契约 5.6：订阅 purchase/renewal 的已确认支出事件（正金额或金额未知）。
  /// 零金额、none、仅延期不计；旧 totalPaidPeriods 不作事实源。
  final int paymentCount;
  final int unknownPaymentCount; // 上面这些里金额未知的次数
  /// v20：折算成人民币的已花合计（只含 out 且已折算的流水）。
  final int _baseTotalCents;
  final BigInt? _exactBaseTotalCents;
  BigInt get exactBaseTotalCents =>
      _exactBaseTotalCents ?? BigInt.from(_baseTotalCents);

  /// Compatibility accessor for callers that need a machine integer.
  int get baseTotalCents {
    final total = exactBaseTotalCents;
    if (!total.isValidInt) {
      throw StateError('实付合计超出 int 范围，请读取 exactBaseTotalCents');
    }
    return total.toInt();
  }

  /// 外币但缺折算额的笔数（历史数据或导入），不进 [baseTotalCents]。
  final int unconvertedCount;

  int? get knownCnyCents {
    final exact = _exactKnownByCurrency;
    if (exact == null) return _knownByCurrency['CNY'];
    final cents = exact['CNY'];
    return cents == null ? null : _knownCentsAsInt(cents);
  }

  bool get isEmpty =>
      (_exactKnownByCurrency?.isEmpty ?? _knownByCurrency.isEmpty) &&
      unknownCount == 0 &&
      pendingCount == 0;
}

/// 统计、到期与续费视图。
// v18/19 recorded known CNY before the separate base-cents column existed.
const _paidBaseCentsSql =
    "COALESCE(paid_base_cents, CASE WHEN paid_currency = 'CNY' THEN paid_amount_cents END)";

/// Sum two 32-bit limbs in rowid buckets, then combine them exactly. Each
/// bucket has at most one million distinct ledger IDs, even for old int64 rows.
Future<BigInt?> _sumPaidBaseCents(
  AppDatabase db,
  String fromAndFilter,
  List<Variable> variables,
) async {
  final rows = await db
      .customSelect(
        'SELECT SUM(($_paidBaseCentsSql) >> 32) AS high, '
        'SUM(($_paidBaseCentsSql) & 4294967295) AS low '
        '$fromAndFilter AND $_paidBaseCentsSql IS NOT NULL '
        'GROUP BY l.id / 1000000',
        variables: variables,
      )
      .get();
  if (rows.isEmpty) return null;
  return rows.fold<BigInt>(
    BigInt.zero,
    (sum, row) =>
        sum +
        (BigInt.from(row.read<int>('high')) << 32) +
        BigInt.from(row.read<int>('low')),
  );
}

extension AssetServiceStatistics on AssetService {
  Future<AssetFactProjection> getFactProjection(AssetBaseData asset) =>
      _readForCurrentSession((userId) => _factProjectionFor(asset.id, userId));

  Future<AssetFactProjection> _factProjectionFor(int assetId, String userId) =>
      _db.transaction(() async {
        final current = await _db.getAssetById(assetId, userId: userId);
        if (current == null) throw StateError('权益不存在或不属于当前账户');
        final items = await _db.getItemsByAsset(assetId, userId: userId);
        return AssetFactProjection(asset: current, items: items);
      });

  /// 实付汇总：已知金额按币种、未知笔数、性质待确认条数、权益减值。
  ///
  /// 契约 9.1–9.7：所有查询 JOIN asset_base 限定账户；软删除资产的历史花费
  /// 仍计入（已发生事实）；币种合计与未知笔数共用同一时间筛选。
  Future<PaidSummary> getPaidSummary({
    DateTime? from,
    DateTime? to,
    int? assetId,
  }) async {
    final epoch = SessionNotificationAction.commitEpoch;
    final generation = epoch.value;
    final userId = await _requireCurrentUserId();
    final where = <String>['a.user_id = ?'];
    final variables = <Variable>[Variable.withString(userId)];
    if (assetId != null) {
      where.add('l.asset_id = ?');
      variables.add(Variable.withInt(assetId));
    }
    // Drift stores UTC UNIX seconds. Compare the stored instant to the
    // inclusive bounds without rounding the lower bound into an earlier second.
    int floorSeconds(DateTime time) {
      final micros = time.microsecondsSinceEpoch;
      return (micros - micros % Duration.microsecondsPerSecond) ~/
          Duration.microsecondsPerSecond;
    }

    if (from != null) {
      where.add('l.tx_time >= ?');
      final floor = floorSeconds(from);
      final onSecond =
          from.microsecondsSinceEpoch % Duration.microsecondsPerSecond == 0;
      variables.add(Variable.withInt(onSecond ? floor : floor + 1));
    }
    if (to != null) {
      where.add('l.tx_time <= ?');
      variables.add(Variable.withInt(floorSeconds(to)));
    }
    final filter = where.join(' AND ');

    // One statement gives every metric the same read snapshot without
    // holding a write reservation. Buckets keep the integer limbs in range.
    final rows = await _db.customSelect('''
      WITH events AS (
        SELECT l.id, l.paid_currency AS currency, l.paid_amount_cents AS amount,
               l.cash_direction AS cash, $_paidBaseCentsSql AS base,
               l.tx_type, l.tx_unit, l.tx_amount,
               a.asset_type = 'subscription' AND
                 l.tx_type IN ('purchase', 'renewal') AND
                 (l.tx_type = 'purchase' OR
                   (l.tx_unit <> '次' AND (l.item_id IS NULL OR
                     i.item_type IN ('service', 'membership')))) AS is_payment
        FROM transaction_ledger l JOIN asset_base a ON a.id = l.asset_id
        LEFT JOIN asset_items i ON i.id = l.item_id
          AND i.asset_id = a.id AND i.user_id = a.user_id
        WHERE $filter
      )
      SELECT currency,
             SUM(CASE WHEN cash = 'out' THEN amount >> 32 END) AS known_high,
             SUM(CASE WHEN cash = 'out' THEN amount & 4294967295 END) AS known_low,
             SUM(CASE WHEN cash = 'out' THEN base >> 32 END) AS base_high,
             SUM(CASE WHEN cash = 'out' THEN base & 4294967295 END) AS base_low,
             COUNT(CASE WHEN cash = 'out' AND amount IS NULL THEN 1 END) AS unknown_n,
             COUNT(CASE WHEN cash IS NULL THEN 1 END) AS pending_n,
             COUNT(CASE WHEN cash = 'out' AND amount IS NOT NULL AND base IS NULL THEN 1 END) AS unconverted_n,
             COUNT(CASE WHEN is_payment AND cash = 'out' AND (amount IS NULL OR amount > 0) THEN 1 END) AS payment_n,
             COUNT(CASE WHEN is_payment AND cash = 'out' AND amount IS NULL THEN 1 END) AS unknown_payment_n,
             SUM(CASE WHEN tx_type IN ('consume', 'expire') AND tx_unit = '元' THEN tx_amount END) AS depletion
      FROM events
      GROUP BY currency, id / 1000000
      ''', variables: variables).get();
    if (await _requireCurrentUserId() != userId || epoch.value != generation) {
      throw const ExpiredBusinessIntent();
    }

    BigInt cents(int high, int low) =>
        (BigInt.from(high) << 32) + BigInt.from(low);
    final known = <String, BigInt>{};
    var base = BigInt.zero;
    var unknownCount = 0, pendingCount = 0, unconvertedCount = 0;
    var paymentCount = 0, unknownPaymentCount = 0;
    var depletion = 0.0;
    for (final row in rows) {
      final knownHigh = row.readNullable<int>('known_high');
      if (knownHigh != null) {
        final currency = row.readNullable<String>('currency') ?? 'CNY';
        known[currency] =
            (known[currency] ?? BigInt.zero) +
            cents(knownHigh, row.read<int>('known_low'));
      }
      base += cents(
        row.readNullable<int>('base_high') ?? 0,
        row.readNullable<int>('base_low') ?? 0,
      );
      unknownCount += row.read<int>('unknown_n');
      pendingCount += row.read<int>('pending_n');
      unconvertedCount += row.read<int>('unconverted_n');
      paymentCount += row.read<int>('payment_n');
      unknownPaymentCount += row.read<int>('unknown_payment_n');
      depletion += (row.data['depletion'] as num?)?.toDouble() ?? 0;
    }
    return PaidSummary(
      exactKnownByCurrency: Map.unmodifiable(known),
      unknownCount: unknownCount,
      pendingCount: pendingCount,
      depletionYuan: depletion,
      paymentCount: paymentCount,
      unknownPaymentCount: unknownPaymentCount,
      exactBaseTotalCents: base,
      unconvertedCount: unconvertedCount,
    );
  }

  /// 单个权益的实付汇总（详情页「已付 N 次 · 共 ¥X」用）。
  Future<PaidSummary> getAssetPaidSummary(int assetId) =>
      getPaidSummary(assetId: assetId);

  Future<Map<String, dynamic>> getStatistics() {
    final lease = SessionNotificationAction.captureBusinessLease();
    return _readForCurrentSession((userId) => _statisticsFor(userId, lease));
  }

  Future<Map<String, dynamic>> _statisticsFor(
    String userId,
    CommitAdmissionLease lease,
  ) async {
    // 清扫先于快照，避免把已过期批次计入本轮可用量。
    for (final asset in await _db.getAllAssets(userId: userId)) {
      if (asset.assetType == 'points') {
        await _expireDueBatches(asset.id, admissionLease: lease);
      }
    }
    final allAssets = await _db.getAllAssets(userId: userId);

    int totalCount = allAssets.length;
    Map<String, int> categoryCount = {};
    Map<String, double> categoryValue = {};
    Map<String, int> typeCount = {
      'points': 0,
      'stored_value': 0,
      'subscription': 0,
      'credit': 0,
      'mileage': 0,
      'debt': 0,
      'other': 0,
    };
    int expiringCount = 0;
    int expiredCount = 0;
    int partiallyExpiredCount = 0;

    // 按单位分别统计价值
    Map<String, double> valueByUnit = {};

    // 订阅分析
    final yearlyAgreementByCurrency = <String, BigInt>{};
    var unknownSubscriptionAgreementCount = 0;
    final subscriptionList = <Map<String, dynamic>>[];

    // 平台分布
    Map<int, int> platformCount = {};
    Map<int, String> platformNames = {};

    // 到期时间线（按月）
    Map<String, int> expiryTimeline = {};

    final now = AppDateUtils.now();

    final currentByTypeAndUnit = <String, Map<String, double>>{};
    var excludedQuantityCount = 0;

    void addCurrent(String type, String unit, double current) {
      final units = currentByTypeAndUnit.putIfAbsent(type, () => {});
      units[unit] = (units[unit] ?? 0) + current;
      // 信用额度不是资产，欠款不是正余额；服务状态不参加数量汇总。
      if (type != 'credits' && type != 'credit' && type != 'debt') {
        valueByUnit[unit] = (valueByUnit[unit] ?? 0) + current;
      }
    }

    for (final asset in allAssets) {
      final facts = await _factProjectionFor(asset.id, userId);
      final quantities = facts.quantitySummary;
      excludedQuantityCount += quantities.excludedCount;
      for (final type in quantities.byTypeAndUnit.entries) {
        for (final unit in type.value.entries) {
          addCurrent(type.key, unit.key, unit.value);
        }
      }

      final categoryId = canonicalAssetCategoryId(asset.categoryId);
      categoryCount[categoryId] = (categoryCount[categoryId] ?? 0) + 1;
      // 分类数量用于图表；不同类型/单位的数量不得压成一个分类价值。
      typeCount[asset.assetType] = (typeCount[asset.assetType] ?? 0) + 1;

      final lifecycle = facts.lifecycleAt(now);
      if (lifecycle == AssetLifecycle.expired) expiredCount++;
      if (lifecycle == AssetLifecycle.partiallyExpired) partiallyExpiredCount++;
      if (lifecycle == AssetLifecycle.expiring ||
          (lifecycle == AssetLifecycle.partiallyExpired &&
              facts.nextDeadline != null &&
              AppDateUtils.calendarDaysUntil(facts.nextDeadline!, now) <=
                  kExpiringWindowDays)) {
        expiringCount++;
      }

      // 订阅分析
      if (asset.assetType == 'subscription') {
        final subscription = await _db.getSubscriptionExtension(
          asset.id,
          userId: userId,
        );
        final price = subscription?.agreedPriceCents;
        final cycle = SubscriptionBillingCycle.fromId(
          subscription?.billingCycle,
        );
        final confirmed =
            PaidCurrency.isSupported(subscription?.agreedCurrency) &&
            price != null &&
            price >= 0 &&
            price <= kAmountMaxCents &&
            cycle != null;
        if (confirmed) {
          final currency = subscription!.agreedCurrency!;
          yearlyAgreementByCurrency[currency] =
              (yearlyAgreementByCurrency[currency] ?? BigInt.zero) +
              BigInt.from(price * cycle.periodsPerYear);
        } else {
          unknownSubscriptionAgreementCount++;
        }
        subscriptionList.add({
          'id': asset.id,
          'platformId': asset.platformId,
          'value': confirmed ? price / 100 : null,
          'billingCycle': subscription?.billingCycle,
          'unit': subscription?.agreedCurrency,
        });
      }

      // 平台分布
      platformCount[asset.platformId] =
          (platformCount[asset.platformId] ?? 0) + 1;

      // 到期时间线
      final timelineDeadline = facts.nextDeadline;
      if (timelineDeadline != null &&
          (lifecycle == AssetLifecycle.active ||
              lifecycle == AssetLifecycle.partiallyExpired ||
              lifecycle == AssetLifecycle.expiring)) {
        final monthKey =
            '${timelineDeadline.year}-${timelineDeadline.month.toString().padLeft(2, '0')}';
        expiryTimeline[monthKey] = (expiryTimeline[monthKey] ?? 0) + 1;
      }
    }

    // 获取平台名称
    for (final platformId in platformCount.keys) {
      final merchant = await _db.getMerchantById(platformId, userId);
      if (merchant != null) {
        platformNames[platformId] = merchant.name;
      }
    }

    // 平台TOP5
    final sortedPlatforms = platformCount.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final topPlatforms = sortedPlatforms
        .take(5)
        .map((e) => {'name': platformNames[e.key] ?? '未知', 'count': e.value})
        .toList();

    // 到期清扫已在统计前完成，这里只读取同一账号的批次。
    final expiredLossByUnit = <String, double>{};
    for (final asset in allAssets.where((a) => a.assetType == 'points')) {
      final batches = await _pointsBatchesFor(asset.id, userId);
      var loss = 0.0;
      for (final batch in batches) {
        if (!isValidAssetQuantity(batch.remainingAmount, nonNegative: true)) {
          excludedQuantityCount++;
        } else if (batch.status == 'expired') {
          loss += batch.remainingAmount;
        }
      }
      if (loss > 0) {
        expiredLossByUnit[asset.valueUnit] =
            (expiredLossByUnit[asset.valueUnit] ?? 0) + loss;
      }
    }

    return {
      'expiredLossByUnit': expiredLossByUnit,
      'totalCount': totalCount,
      'valueByUnit': valueByUnit,
      'currentByTypeAndUnit': currentByTypeAndUnit,
      'excludedQuantityCount': excludedQuantityCount,
      'categoryCount': categoryCount,
      'categoryValue': categoryValue,
      'typeCount': typeCount,
      'expiringCount': expiringCount,
      'expiredCount': expiredCount,
      'partiallyExpiredCount': partiallyExpiredCount,
      'monthlyCost':
          (yearlyAgreementByCurrency['CNY'] ?? BigInt.zero).toDouble() / 1200,
      'yearlyCost':
          (yearlyAgreementByCurrency['CNY'] ?? BigInt.zero).toDouble() / 100,
      'yearlyAgreementByCurrency': yearlyAgreementByCurrency,
      'unknownSubscriptionAgreementCount': unknownSubscriptionAgreementCount,
      'subscriptionList': subscriptionList,
      'topPlatforms': topPlatforms,
      'expiryTimeline': expiryTimeline,
    };
  }

  // ===== 提醒相关 =====
  Future<List<AssetWithPlatform>> getExpiringAssets({int days = 30}) =>
      _readForCurrentSession((userId) async {
        final assets = await _db.getAllAssets(userId: userId);
        final result = <AssetWithPlatform>[];
        final now = AppDateUtils.now();

        for (final asset in assets) {
          final facts = await _factProjectionFor(asset.id, userId);
          if (!tracksExpiryDates(
            status: facts.asset.status,
            isDeleted: facts.asset.isDeleted,
          )) {
            continue;
          }
          final deadline = facts.nextDeadline;
          if (deadline != null &&
              !AppDateUtils.isExpiredAtDayEnd(deadline, now) &&
              AppDateUtils.calendarDaysUntil(deadline, now) <= days) {
            final merchant = await _db.getMerchantById(
              asset.platformId,
              userId,
            );
            result.add(
              AssetWithPlatform(
                asset: asset.copyWith(effectiveUntil: Value(deadline)),
                merchant: merchant,
              ),
            );
          }
        }

        return result;
      });

  Future<List<AssetWithPlatform>> getExpiredAssets() => _readForCurrentSession((
    userId,
  ) async {
    final assets = await _db.getAllAssets(userId: userId);
    final result = <AssetWithPlatform>[];
    final now = AppDateUtils.now();

    for (final asset in assets) {
      final facts = await _factProjectionFor(asset.id, userId);
      final deadline = facts.effectiveUntil;
      if (deriveAssetLifecycle(
            status: asset.status,
            isDeleted: asset.isDeleted,
            effectiveUntil: deadline,
            now: now,
          ) ==
          AssetLifecycle.expired) {
        final merchant = await _db.getMerchantById(asset.platformId, userId);
        result.add(
          AssetWithPlatform(
            asset: asset.copyWith(effectiveUntil: Value(deadline)),
            merchant: merchant,
          ),
        );
      }
    }

    return result;
  });

  Future<List<AssetWithPlatform>> getRenewalAssets({
    int days = 7,
    bool autoRenewOnly = true,
  }) => _readForCurrentSession((userId) async {
    final assets = await _db.getAllAssets(userId: userId);
    final result = <AssetWithPlatform>[];
    final now = AppDateUtils.now();

    for (final asset in assets) {
      if (asset.assetType != AssetTypes.subscription ||
          !tracksExpiryDates(
            status: asset.status,
            isDeleted: asset.isDeleted,
          )) {
        continue;
      }
      final subscription = await _db.getSubscriptionExtension(
        asset.id,
        userId: userId,
      );
      final serviceItems = (await _db.getItemsByAsset(
        asset.id,
        userId: userId,
      )).where((item) => isSubscriptionServiceItemType(item.itemType));
      final autoRenew = serviceItems.isEmpty
          ? subscription?.autoRenew == true
          : serviceItems.any((item) => item.autoRenew);
      if (autoRenewOnly && !autoRenew) continue;

      // Contract dates refer to the service itself. Old records may only
      // carry a service-item expiry or the legacy parent deadline.
      var deadline =
          subscription?.nextRenewDate ?? subscription?.currentPeriodEnd;
      if (deadline == null) {
        final items = await _db.getItemsByAsset(asset.id, userId: userId);
        if (items.isEmpty && !asset.itemsAuthoritative) {
          deadline = asset.effectiveUntil;
        } else {
          for (final item in items) {
            final expiresAt = item.expiresAt;
            if (isSubscriptionServiceItemType(item.itemType) &&
                expiresAt != null &&
                (deadline == null || expiresAt.isBefore(deadline))) {
              deadline = expiresAt;
            }
          }
        }
      }
      if (deadline == null ||
          AppDateUtils.isExpiredAtDayEnd(deadline, now) ||
          AppDateUtils.calendarDaysUntil(deadline, now) > days) {
        continue;
      }
      final merchant = await _db.getMerchantById(asset.platformId, userId);
      result.add(
        AssetWithPlatform(
          asset: asset.copyWith(effectiveUntil: Value(deadline)),
          merchant: merchant,
        ),
      );
    }
    return result;
  });
}
