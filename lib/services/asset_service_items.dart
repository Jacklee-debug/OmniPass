part of 'asset_service.dart';

/// 权益条目（v10）：一账户多条目，类型化双值 + 变动记录两层设计。
///
/// 语义原则：每种权益同时呈现「基准状态」（baseline：初始/总量/累计）与
/// 「当前状态」（current：当前余额/剩余/可用/欠款）；字段按业务性质可空，
/// 不机械要求每种权益都具备初始值与剩余值。
/// 变动记录（transaction_ledger，挂 item_id）为可选追踪层——不记账也能用。
extension AssetServiceItems on AssetService {
  Future<List<AssetItem>> getItems(int assetId) => _readForCurrentSession(
    (userId) => _db.getItemsByAsset(assetId, userId: userId),
  );

  Future<AssetItem?> getItem(int id) =>
      _readForCurrentSession((userId) => _db.getItemById(id, userId: userId));

  /// 新增权益条目（校验账户归属当前账户）。
  Future<int> addItem({
    required int assetId,
    required String itemType,
    required String name,
    String unit = '次',
    double? baseline,
    double? current,
    String? state,
    DateTime? expiresAt,
    DateTime? startAt,
    int? billingDay,
    int? dueDay,
    String? renewCycle,
    bool autoRenew = false,
    String? scene,
    String? variety,
    int sortOrder = 0,
    bool termInherited = false,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    if (itemType == 'usage_quota' && current == null) {
      throw ArgumentError('请明确填写当前可用量');
    }
    current ??= 0;
    if (!isValidAssetQuantity(
          current,
          nonNegative: !allowsSignedItemCurrent(itemType),
        ) ||
        (baseline != null &&
            !isValidAssetQuantity(baseline, nonNegative: true))) {
      throw ArgumentError('条目基准值或当前值超出允许范围（上限 $maxAssetQuantity）');
    }
    final payload = <String, Object?>{
      'assetId': assetId,
      'itemType': itemType,
      'name': name,
      'unit': unit,
      'baseline': baseline,
      'current': current,
      'state': state,
      'expiresAt': expiresAt?.toUtc().toIso8601String(),
      'startAt': startAt?.toUtc().toIso8601String(),
      'billingDay': billingDay,
      'dueDay': dueDay,
      'renewCycle': renewCycle,
      'autoRenew': autoRenew,
      'scene': scene,
      'variety': variety,
      'sortOrder': sortOrder,
      'termInherited': termInherited,
    };
    return _mutate((userId) async {
      Future<int> write() async {
        await _assertAssetOwned(assetId, userId);
        return _db.insertItem(
          AssetItemsCompanion.insert(
            userId: userId,
            assetId: assetId,
            itemType: itemType,
            name: name,
            unit: Value(unit),
            baseline: Value(baseline),
            current: Value(current!),
            state: Value(state),
            expiresAt: Value(expiresAt),
            startAt: Value(startAt),
            billingDay: Value(billingDay),
            dueDay: Value(dueDay),
            renewCycle: Value(renewCycle),
            autoRenew: Value(autoRenew),
            scene: Value(scene),
            variety: Value(variety),
            sortOrder: Value(sortOrder),
            termInherited: Value(termInherited),
          ),
        );
      }

      return _receipts.runOrWrite<int>(
        userId: userId,
        operationId: operationId,
        commandType: 'item.create',
        payload: payload,
        action: write,
        encode: (itemId) => jsonEncode({'itemId': itemId}),
        decode: (json) => (jsonDecode(json) as Map)['itemId'] as int,
      );
    }, admissionLease: admissionLease);
  }

  Future<void> updateItem(
    int id,
    AssetItemsCompanion item, {
    String? operationId,
    CommitAdmissionLease? admissionLease,
    ({double? baseline, double current})? expectedQuantities,
  }) async {
    final payload = <String, Object?>{
      'itemId': id,
      if (item.termInherited.present) 'termInherited': item.termInherited.value,
      'itemType': item.itemType.present ? item.itemType.value : '#absent',
      'name': item.name.present ? item.name.value : '#absent',
      'unit': item.unit.present ? item.unit.value : '#absent',
      'baseline': item.baseline.present ? item.baseline.value : '#absent',
      'current': item.current.present ? item.current.value : '#absent',
      'state': item.state.present ? item.state.value : '#absent',
      'expiresAt': item.expiresAt.present
          ? item.expiresAt.value?.toUtc().toIso8601String()
          : '#absent',
      'startAt': item.startAt.present
          ? item.startAt.value?.toUtc().toIso8601String()
          : '#absent',
      'billingDay': item.billingDay.present ? item.billingDay.value : '#absent',
      'dueDay': item.dueDay.present ? item.dueDay.value : '#absent',
      'renewCycle': item.renewCycle.present ? item.renewCycle.value : '#absent',
      'autoRenew': item.autoRenew.present ? item.autoRenew.value : '#absent',
      'scene': item.scene.present ? item.scene.value : '#absent',
      'variety': item.variety.present ? item.variety.value : '#absent',
      'sortOrder': item.sortOrder.present ? item.sortOrder.value : '#absent',
      if (expectedQuantities != null)
        'expectedQuantities': [
          expectedQuantities.baseline?.toString(),
          expectedQuantities.current.toString(),
        ],
    };
    return _mutate((userId) async {
      return _receipts.runOrWrite<void>(
        userId: userId,
        operationId: operationId,
        commandType: 'item.update',
        payload: payload,
        action: () async {
          if (expectedQuantities != null) {
            final current = await _db.getItemById(id, userId: userId);
            if (current == null ||
                current.baseline != expectedQuantities.baseline ||
                current.current != expectedQuantities.current) {
              throw StateError('条目数量已变化，请重新打开后修正');
            }
          }
          await _db.updateItem(id, item, userId: userId);
        },
        encode: (_) => '{}',
        decode: (_) {},
      );
    }, admissionLease: admissionLease);
  }

  Future<void> deleteItem(
    int id, {
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    return _mutate((userId) async {
      return _receipts.runOrWrite<void>(
        userId: userId,
        operationId: operationId,
        commandType: 'item.delete',
        payload: {'itemId': id},
        action: () => _db.deleteItem(id, userId: userId),
        encode: (_) => '{}',
        decode: (_) {},
      );
    }, admissionLease: admissionLease);
  }

  void _validateQuotaDelta(AssetItem item, double amount) {
    if (!isValidQuota(amount)) throw ArgumentError('使用额度必须是整数');
    final now = AppDateUtils.now();
    final start = item.startAt;
    if (start != null &&
        DateTime(start.year, start.month, start.day).isAfter(now)) {
      throw StateError('条目尚未生效');
    }
    if (item.expiresAt != null &&
        AppDateUtils.isExpiredAtDayEnd(item.expiresAt!, now)) {
      throw StateError('该条目已过期');
    }
  }

  /// 条目消费/使用：扣减当前值（校验不透支；欠款类型为递减语义例外）。
  Future<void> consumeItem(
    int itemId,
    double amount, {
    String? operationId,
  }) async {
    final payload = <String, Object?>{'itemId': itemId, 'amount': amount};
    if (!amount.isFinite || amount <= 0) throw ArgumentError('消费量必须为有限正数');
    await _mutate((userId) async {
      Future<bool> write() async {
        final item = await _db.getItemById(itemId, userId: userId);
        if (item == null) throw StateError('条目不存在');
        if (item.itemType == 'usage_quota') {
          _validateQuotaDelta(item, amount);
        }
        if (item.expiresAt != null &&
            AppDateUtils.isExpiredAtDayEnd(
              item.expiresAt!,
              AppDateUtils.now(),
            )) {
          throw StateError('该条目已过期，请先核实期限或使用修正功能');
        }
        if (item.itemType != 'debt' && amount > item.current + 1e-9) {
          throw StateError('超出剩余额度（当前 ${_fmt(item.current)}${item.unit}）');
        }
        await _db.updateItem(
          itemId,
          AssetItemsCompanion(
            current: Value(
              itemAfterDelta(item.itemType, item.current, -amount),
            ),
          ),
          userId: userId,
        );
        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'item.consume',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    });
  }

  /// 条目充值/增加：当前值上调（欠款类型=欠款增加）。
  Future<void> rechargeItem(
    int itemId,
    double amount, {
    String? operationId,
  }) async {
    final payload = <String, Object?>{'itemId': itemId, 'amount': amount};
    if (!amount.isFinite || amount <= 0) throw ArgumentError('增加量必须为有限正数');
    await _mutate((userId) async {
      Future<bool> write() async {
        final item = await _db.getItemById(itemId, userId: userId);
        if (item == null) throw StateError('条目不存在');
        if (item.itemType == 'usage_quota') {
          _validateQuotaDelta(item, amount);
        }
        await _db.updateItem(
          itemId,
          AssetItemsCompanion(
            current: Value(itemAfterDelta(item.itemType, item.current, amount)),
          ),
          userId: userId,
        );
        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'item.recharge',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    });
  }

  /// 变动记录层（可选追踪）：记一笔流水并联动当前值。
  /// [txType]：recharge/consume/refund/earn/redeem/repay/bill/adjust
  Future<void> recordChange({
    String? operationId,
    required int itemId,
    required String txType,
    AssetItem? expectedItem,
    double? targetCurrent,
    required double amount,
    String? note,
    DateTime? txTime,
    String? cashDirection,
    int? paidAmountCents,
    String? paidCurrency,
    int? paidBaseCents,
    int? fxRateMicros,
    CommitAdmissionLease? admissionLease,
  }) async {
    final money = AssetService._resolvePaidMoney(
      currency: paidCurrency,
      paidAmountCents: paidAmountCents,
      baseCents: paidBaseCents,
      rateMicros: fxRateMicros,
    );
    AssetService._validateCashEvent(cashDirection, paidAmountCents);
    final payload = <String, Object?>{
      'itemId': itemId,
      'txType': txType,
      if (expectedItem != null) 'expectedItem': expectedItem.toJson(),
      if (targetCurrent != null) 'targetCurrent': targetCurrent,
      'amount': amount,
      'note': note,
      'txTime': txTime?.toUtc().toIso8601String(),
      if (cashDirection != null) 'cashDirection': cashDirection,
      if (paidAmountCents != null) ...{
        'paidAmountCents': paidAmountCents,
        'paidCurrency': money.currency,
        'paidBaseCents': money.baseCents,
        'fxRateMicros': money.rateMicros,
      },
    };
    const types = {
      'recharge',
      'consume',
      'refund',
      'earn',
      'redeem',
      'repay',
      'bill',
      'adjust',
    };
    if (targetCurrent != null &&
        (txType != 'adjust' ||
            expectedItem == null ||
            cashDirection != null && cashDirection != 'none' ||
            paidAmountCents != null ||
            !isValidAssetQuantity(targetCurrent))) {
      throw ArgumentError('核对必须提供原值和有效目标值，且不涉及实付');
    }
    if (!types.contains(txType)) throw ArgumentError('未知变动类型');
    // adjust historically logs a signed amount only; it does not set or change
    // current. Keep finite zero/negative amounts valid for that bookkeeping API.
    if (!amount.isFinite || (txType != 'adjust' && amount <= 0)) {
      throw ArgumentError('变动量必须为有限正数（adjust 可为零或负数）');
    }
    await _mutate((userId) async {
      Future<bool> write() async {
        final fresh = await _db.getItemById(itemId, userId: userId);
        if (fresh == null) throw StateError('条目不存在');
        if (expectedItem != null && fresh != expectedItem) {
          throw StateError('条目已变化，请刷新后重新核对');
        }
        final isQuota = fresh.itemType == 'usage_quota';
        if (isQuota &&
            (!isValidQuota(amount) ||
                !const {
                  'consume',
                  'recharge',
                  'earn',
                  'adjust',
                }.contains(txType) ||
                (txType != 'recharge' &&
                    (paidAmountCents != null ||
                        cashDirection != null && cashDirection != 'none')))) {
          throw ArgumentError('使用额度仅支持整数到账、扣减与非现金核对');
        }
        final needsActive =
            txType != 'adjust' &&
            fresh.itemType != 'debt' &&
            (expectedItem != null ||
                isQuota ||
                const {'consume', 'redeem'}.contains(txType));
        if (needsActive &&
            fresh.startAt != null &&
            AppDateUtils.now().isBefore(
              DateTime(
                fresh.startAt!.year,
                fresh.startAt!.month,
                fresh.startAt!.day,
              ),
            )) {
          throw StateError('条目尚未生效');
        }
        if (needsActive &&
            fresh.expiresAt != null &&
            AppDateUtils.isExpiredAtDayEnd(
              fresh.expiresAt!,
              AppDateUtils.now(),
            )) {
          throw StateError('该条目已过期，请先核实期限或使用修正功能');
        }
        const positive = {'recharge', 'earn', 'refund', 'bill'};
        const negative = {'consume', 'redeem'};
        var delta = 0.0;
        if (positive.contains(txType)) {
          delta = amount;
        } else if (negative.contains(txType)) {
          delta = -amount;
        } else if (txType == 'repay') {
          // 还款：欠款递减；信用额度恢复可用。类型也必须来自同一事务。
          delta = fresh.itemType == 'debt' ? -amount : amount;
        }
        if (targetCurrent != null) {
          delta = itemAfterDelta(fresh.itemType, targetCurrent, -fresh.current);
          if (delta == 0 || delta.abs() != amount) {
            throw ArgumentError('核对差额不一致或没有变化');
          }
        }
        final freshNext =
            targetCurrent ??
            itemAfterDelta(fresh.itemType, fresh.current, delta);
        if (isQuota && !isValidQuota(freshNext)) {
          throw StateError('使用额度不足或超出整数范围');
        }
        if (expectedItem != null &&
            canonicalItemType(fresh.itemType) == 'credit' &&
            fresh.baseline != null &&
            freshNext > fresh.baseline!) {
          throw StateError('可用额度不能超过总授信');
        }
        if (expectedItem != null && fresh.itemType == 'debt' && freshNext < 0) {
          throw StateError('还款超过当前欠款');
        }
        if (!freshNext.isFinite) throw ArgumentError('变动后的当前值必须为有限数值');
        if (delta < 0 &&
            !(targetCurrent != null && fresh.itemType == 'balance') &&
            fresh.itemType != 'debt' &&
            freshNext < -1e-9) {
          throw StateError('超出剩余额度（当前 ${_fmt(fresh.current)}${fresh.unit}）');
        }
        if (delta != 0) {
          await _db.updateItem(
            itemId,
            AssetItemsCompanion(current: Value(freshNext)),
            userId: fresh.userId,
          );
        }
        await _db.insertTransaction(
          TransactionLedgerCompanion(
            assetId: Value(fresh.assetId),
            itemId: Value(fresh.id),
            txType: Value(txType),
            txDirection: Value(delta >= 0 ? 'in' : 'out'),
            txAmount: Value(amount),
            txUnit: Value(fresh.unit),
            balanceAfter: Value(freshNext),
            cashDirection: Value(
              cashDirection ??
                  (const {
                        'consume',
                        'earn',
                        'redeem',
                        'adjust',
                        'bill',
                      }.contains(txType)
                      ? 'none'
                      : null),
            ),
            paidAmountCents: Value(paidAmountCents),
            paidCurrency: Value(money.currency),
            paidBaseCents: Value(money.baseCents),
            fxRateMicros: Value(money.rateMicros),
            txTime: Value(txTime ?? DateTime.now()),
            remark: Value(note),
          ),
          userId: userId,
        );
        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'item.record_change',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    }, admissionLease: admissionLease);
  }

  Future<void> _assertAssetOwned(int assetId, String userId) async {
    final assets = await _db.getAllAssets(userId: userId);
    if (!assets.any((a) => a.id == assetId)) {
      throw StateError('权益不存在或不属于当前账户');
    }
  }

  String _fmt(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  /// 沉睡余额（防遗忘）：余额>0 且 [idleDays] 天内无消费流水的账户。
  Future<List<AssetWithPlatform>> getDormantAssets({int idleDays = 60}) =>
      _readForCurrentSession((userId) => _dormantAssetsFor(userId, idleDays));

  Future<List<AssetWithPlatform>> _dormantAssetsFor(
    String userId,
    int idleDays,
  ) async {
    final cutoff = DateTime.now().subtract(Duration(days: idleDays));
    final assets = await _assetsWithPlatformFor(userId);
    final dormant = <AssetWithPlatform>[];
    for (final a in assets) {
      final facts = await _factProjectionFor(a.asset.id, userId);
      final hasBalance = facts.items.isEmpty && !facts.asset.itemsAuthoritative
          ? facts.asset.remainingValue > 0
          : facts.items.any((i) => i.itemType == 'balance' && i.current > 0);
      if (!hasBalance) continue;
      final txs = await _db.getTransactionsByAsset(a.asset.id, userId: userId);
      final latest = txs.isEmpty ? null : txs.first.txTime;
      final refTime = latest ?? a.asset.acquiredAt;
      if (refTime.isBefore(cutoff)) dormant.add(a);
    }
    return dormant;
  }
}
