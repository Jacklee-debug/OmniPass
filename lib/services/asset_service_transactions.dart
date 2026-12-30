part of 'asset_service.dart';

/// 权益流水：积分获取/兑换、储值充值/消费、流水查询。
extension AssetServiceTransactions on AssetService {
  Future<void> earnPoints(
    int assetId,
    double amount, {
    String? description,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    final payload = <String, Object?>{
      'assetId': assetId,
      'amount': amount,
      'note': description,
    };
    return _mutate((userId) async {
      Future<bool> write() async {
        if (!amount.isFinite || amount <= 0) {
          throw ArgumentError('变动量必须为有限正数');
        }
        await _expireDueBatches(assetId);
        final asset = await _db.getAssetById(assetId, userId: userId);
        if (asset == null) throw Exception('权益不存在');
        if (asset.assetType != 'points') {
          throw StateError('只有积分权益可以积分入账');
        }
        if (asset.itemsAuthoritative || (await _db.getItemsByAsset(assetId, userId: userId)).isNotEmpty) {
          throw StateError('条目权益请按条目操作，父余额仅为历史兼容字段');
        }

        final now = DateTime.now();
        final newTotal = asset.totalValue + amount;
        final newRemaining = asset.remainingValue + amount;

        // 更新主权益
        await _updateOwnedAsset(
          AssetBaseCompanion(
            id: Value(assetId),
            totalValue: Value(newTotal),
            remainingValue: Value(newRemaining),
            lastUsedAt: Value(now),
            updatedAt: Value(now),
          ), userId: userId);

        // 记录交易
        await _db.insertTransaction(
          TransactionLedgerCompanion(
            assetId: Value(assetId),
            txType: const Value('earn'),
            cashDirection: const Value('none'),
            txDirection: const Value('in'),
            txAmount: Value(amount),
            txUnit: Value(asset.valueUnit),
            balanceAfter: Value(newRemaining),
            remark: Value(description ?? '积分入账'),
            createdAt: Value(now),
          ), userId: userId);

        // 记积分批次（分批过期跟踪；过期日随权益有效期）
        final extension = await _db.getPointsExtension(assetId, userId: userId);
        if (extension != null) {
          await _db.insertPointsBatch(
            PointsBatchCompanion(
              assetPointsId: Value(extension.id),
              source: Value(description ?? '积分入账'),
              originalAmount: Value(amount),
              remainingAmount: Value(amount),
              expiresAt: Value(asset.effectiveUntil),
              createdAt: Value(now),
            ), userId: userId);
        }
        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'points.earn',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    }, admissionLease: admissionLease);
  }

  Future<void> redeemPoints(
    int assetId,
    double amount, {
    String? description,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    final payload = <String, Object?>{
      'assetId': assetId,
      'amount': amount,
      'note': description,
    };
    return _mutate((userId) async {
      Future<bool> write() async {
        if (!amount.isFinite || amount <= 0) {
          throw ArgumentError('变动量必须为有限正数');
        }
        await _expireDueBatches(assetId);
        final asset = await _db.getAssetById(assetId, userId: userId);
        if (asset == null) throw Exception('权益不存在');
        if (asset.assetType != 'points') {
          throw StateError('只有积分权益可以兑换积分');
        }
        if (asset.itemsAuthoritative ||
            (await _db.getItemsByAsset(assetId, userId: userId)).isNotEmpty) {
          throw StateError('条目权益请按条目操作，父余额仅为历史兼容字段');
        }
        if (asset.remainingValue < amount) throw Exception('积分不足');

        final now = DateTime.now();
        final newTotal = asset.totalValue - amount;
        final newRemaining = asset.remainingValue - amount;

        // 更新主权益
        await _updateOwnedAsset(
          AssetBaseCompanion(
            id: Value(assetId),
            totalValue: Value(newTotal),
            remainingValue: Value(newRemaining),
            usedValue: Value(asset.usedValue + amount),
            lastUsedAt: Value(now),
            updatedAt: Value(now),
          ),
          userId: userId,
        );

        // FIFO 扣减积分批次（先过期先扣；历史数据批次不足时不阻断兑换）
        final pointsExtension = await _db.getPointsExtension(
          assetId,
          userId: userId,
        );
        if (pointsExtension != null) {
          final batches =
              (await _db.getPointsBatches(pointsExtension.id, userId: userId))
                  .where((b) => b.status == 'active' && b.remainingAmount > 0)
                  .toList()
                ..sort((a, b) {
                  final ae = a.expiresAt;
                  final be = b.expiresAt;
                  if (ae == null && be == null) return 0;
                  if (ae == null) return 1;
                  if (be == null) return -1;
                  return ae.compareTo(be);
                });
          var toDeduct = amount;
          for (final batch in batches) {
            if (toDeduct <= 0) break;
            final take = batch.remainingAmount < toDeduct
                ? batch.remainingAmount
                : toDeduct;
            final left = batch.remainingAmount - take;
            await _db.deductPointsBatch(
              batch.id,
              remaining: left,
              status: left <= 0 ? 'consumed' : 'active',
              userId: userId,
            );
            toDeduct -= take;
          }
        }

        // 记录交易
        await _db.insertTransaction(
          TransactionLedgerCompanion(
            assetId: Value(assetId),
            txType: const Value('redeem'),
            cashDirection: const Value('none'),
            txDirection: const Value('out'),
            txAmount: Value(amount),
            txUnit: Value(asset.valueUnit),
            balanceAfter: Value(newRemaining),
            remark: Value(description ?? '积分消费'),
            createdAt: Value(now),
          ),
          userId: userId,
        );

        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'points.redeem',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    }, admissionLease: admissionLease);
  }

  /// 积分批次（按当前账户隔离后返回；读取前先执行到期清扫）。
  Future<List<PointsBatchData>> getPointsBatchesForAsset(int assetId) {
    final lease = SessionNotificationAction.captureBusinessLease();
    return _readForCurrentSession((userId) async {
      final asset = await _db.getAssetById(assetId, userId: userId);
      if (asset == null) return [];
      await _expireDueBatches(assetId, admissionLease: lease);
      return _pointsBatchesFor(assetId, userId);
    });
  }

  Future<List<PointsBatchData>> _pointsBatchesFor(int assetId, String userId) async {
    final extension = await _db.getPointsExtension(assetId, userId: userId);
    if (extension == null) return [];
    return _db.getPointsBatches(extension.id, userId: userId);
  }

  /// 到期清扫：过期批次标记 status=expired（保留金额作为损失记录，不清零）、
  /// 从可用余额扣除、累计进 total_expired。可用与过期永不混算。
  /// 过期判定：到期日当天 24:00 之后才算过期（当天全天仍可用）。
  Future<void> _expireDueBatches(
    int assetId, {
    CommitAdmissionLease? admissionLease,
  }) async {
    await _mutate((userId) async {
      final asset = await _db.getAssetById(assetId, userId: userId);
      if (asset == null || asset.assetType != 'points') return;
      if (asset.itemsAuthoritative || (await _db.getItemsByAsset(assetId, userId: userId)).isNotEmpty) {
        return;
      }
      final extension = await _db.getPointsExtension(assetId, userId: userId);
      if (extension == null) return;
      final now = DateTime.now();
      final batches = await _db.getPointsBatches(extension.id, userId: userId);
      // Keep out-of-range legacy records available for inspection and repair.
      // Automatic expiry must not turn a statistics read into a rejected write.
      if (!isValidAssetQuantity(asset.remainingValue, nonNegative: true)) return;
      for (final batch in batches) {
        if (!_isBatchDue(batch, now) ||
            !isValidAssetQuantity(batch.remainingAmount, nonNegative: true)) {
          continue;
        }
        // 每批使用本事务内的最新余额，不能复用清扫前的快照。
        final current = await _db.getAssetById(assetId, userId: userId);
        if (current == null) throw StateError('权益不存在');
        await _expireSingleBatch(assetId, current, extension.id, batch, userId);
      }
    }, admissionLease: admissionLease);
  }

  bool _isBatchDue(PointsBatchData batch, DateTime now) {
    if (batch.status != 'active' || batch.remainingAmount <= 0) return false;
    final expiresAt = batch.expiresAt;
    if (expiresAt == null) return false;
    return AppDateUtils.isExpiredAtDayEnd(expiresAt, now);
  }

  /// 单批次过期动作（自然过期与手动过期同口径）：
  /// 标记过期（金额保留为损失）、扣可用余额、累计损失。
  Future<void> _expireSingleBatch(
    int assetId,
    AssetBaseData asset,
    int extensionId,
    PointsBatchData batch,
    String userId,
  ) async {
    await _db.expirePointsBatch(batch.id, userId: userId);
    final newRemaining = (asset.remainingValue - batch.remainingAmount).clamp(
      0.0,
      double.infinity,
    );
    await _updateOwnedAsset(
      AssetBaseCompanion(
        id: Value(assetId),
        remainingValue: Value(newRemaining.toDouble()),
        updatedAt: Value(DateTime.now()),
      ), userId: userId);
    await _db.addPointsExpired(extensionId, batch.remainingAmount, userId: userId);
  }

  /// 手动将某批次标记为过期（用户主动作废），返回本次计入的损失金额。
  Future<double> markBatchExpired(
    int assetId,
    int batchId, {
    CommitAdmissionLease? admissionLease,
  }) async {
    return _mutate(
      (userId) async {
        await _expireDueBatches(assetId);
        final asset = await _db.getAssetById(assetId, userId: userId);
      if (asset == null) throw Exception('权益不存在');
      if (asset.itemsAuthoritative || (await _db.getItemsByAsset(assetId, userId: userId)).isNotEmpty) {
        throw StateError('条目权益请按条目操作，旧批次仅供历史参考');
      }
      final extension = await _db.getPointsExtension(assetId, userId: userId);
      if (extension == null) throw Exception('非积分权益');
      final batches = await _db.getPointsBatches(extension.id, userId: userId);
      final batch = batches.where((b) => b.id == batchId).firstOrNull;
      if (batch == null) throw Exception('批次不存在');
      if (batch.status != 'active' || batch.remainingAmount <= 0) {
        throw Exception('该批次已用完或已过期，无法标记');
      }
      await _expireSingleBatch(assetId, asset, extension.id, batch, userId);
      return batch.remainingAmount;
      },
      admissionLease: admissionLease,
    );
  }

  // ===== 预存卡相关 =====

  Future<void> recharge(
    int assetId,
    double amount, {
    String? remark,
    String? cashDirection,
    int? paidAmountCents,
    String? paidCurrency,
    int? paidBaseCents,
    int? fxRateMicros,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    // A1-3：实付与到账量分开。null=未知 / 0=确认免费 / 有限非负=实付；
    // 方向与金额的组合在服务层校验，不能只依赖 UI。
    AssetService._validateCashEvent(cashDirection, paidAmountCents);
    final money = AssetService._resolvePaidMoney(
      currency: paidCurrency,
      paidAmountCents: paidAmountCents,
      baseCents: paidBaseCents,
      rateMicros: fxRateMicros,
    );
    final resolvedCurrency = money.currency;
    final payload = <String, Object?>{
      'assetId': assetId,
      'amount': amount,
      'note': remark,
      'cashDirection': cashDirection,
      'paidAmountCents': paidAmountCents,
      'paidCurrency': resolvedCurrency,
      'paidBaseCents': money.baseCents,
      'fxRateMicros': money.rateMicros,
    };
    return _mutate((userId) async {
      Future<bool> write() async {
      if (!amount.isFinite || amount <= 0) throw ArgumentError('变动量必须为有限正数');
      final asset = await _db.getAssetById(assetId, userId: userId);
      if (asset == null) throw Exception('权益不存在');
      if (asset.assetType != 'stored_value') throw StateError('只有储值权益可以充值');
      if (asset.itemsAuthoritative || (await _db.getItemsByAsset(assetId, userId: userId)).isNotEmpty) {
        throw StateError('条目权益请按条目操作，父余额仅为历史兼容字段');
      }

      final now = DateTime.now();
      final newTotal = asset.totalValue + amount;
      final newRemaining = asset.remainingValue + amount;

      // 更新主权益
      await _updateOwnedAsset(
        AssetBaseCompanion(
          id: Value(assetId),
          totalValue: Value(newTotal),
          remainingValue: Value(newRemaining),
          lastUsedAt: Value(now),
          updatedAt: Value(now),
        ), userId: userId);

      // 更新预存卡扩展
      final ext = await _db.getStoredValueExtension(assetId, userId: userId);
      if (ext != null) {
        await _updateOwnedAsset(
          AssetBaseCompanion(id: Value(assetId), updatedAt: Value(now)), userId: userId);
      }

      // 记录交易
      await _db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(assetId),
          txType: const Value('recharge'),
          txDirection: const Value('in'),
          txAmount: Value(amount),
          txUnit: Value(asset.valueUnit),
          balanceAfter: Value(newRemaining),
          remark: Value(remark ?? '充值'),
          cashDirection: Value(cashDirection),
          paidAmountCents: Value(paidAmountCents),
          paidCurrency: Value(resolvedCurrency),
          paidBaseCents: Value(money.baseCents),
          fxRateMicros: Value(money.rateMicros),
          createdAt: Value(now),
        ), userId: userId);
        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.recharge',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    }, admissionLease: admissionLease);
  }

  Future<void> consume(
    int assetId,
    double amount, {
    String? remark,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    final payload = <String, Object?>{
      'assetId': assetId,
      'amount': amount,
      'note': remark,
    };
    return _mutate((userId) async {
      Future<bool> write() async {
      if (!amount.isFinite || amount <= 0) throw ArgumentError('变动量必须为有限正数');
      final asset = await _db.getAssetById(assetId, userId: userId);
      if (asset == null) throw Exception('权益不存在');
      if (asset.assetType != 'stored_value') throw StateError('只有储值权益可以消费');
      if (asset.itemsAuthoritative || (await _db.getItemsByAsset(assetId, userId: userId)).isNotEmpty) {
        throw StateError('条目权益请按条目操作，父余额仅为历史兼容字段');
      }
      if (asset.remainingValue < amount) throw Exception('余额不足');

      final now = DateTime.now();
      final newRemaining = asset.remainingValue - amount;

      // 更新主权益
      await _updateOwnedAsset(
        AssetBaseCompanion(
          id: Value(assetId),
          remainingValue: Value(newRemaining),
          usedValue: Value(asset.usedValue + amount),
          lastUsedAt: Value(now),
          updatedAt: Value(now),
        ), userId: userId);

      // 记录交易
      await _db.insertTransaction(
        TransactionLedgerCompanion(
          assetId: Value(assetId),
          txType: const Value('consume'),
          cashDirection: const Value('none'),
          txDirection: const Value('out'),
          txAmount: Value(amount),
          txUnit: Value(asset.valueUnit),
          balanceAfter: Value(newRemaining),
          remark: Value(remark ?? '消费'),
          createdAt: Value(now),
        ), userId: userId);
        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.consume',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    }, admissionLease: admissionLease);
  }

  // ===== 订阅相关 =====

  Future<List<TransactionLedgerData>> getTransactions(int assetId) =>
      _readForCurrentSession(
        (userId) => _db.getTransactionsByAsset(assetId, userId: userId),
      );

  // ===== 更新权益 =====
}

/// 一条流水的支付信息快照，用于编辑时的乐观并发校验（契约 5.7）。
class PaymentEventSnapshot {
  const PaymentEventSnapshot({
    this.paidAmountCents,
    this.paidCurrency,
    this.cashDirection,
    this.paidBaseCents,
    this.fxRateMicros,
  });

  factory PaymentEventSnapshot.fromRow(TransactionLedgerData row) =>
      PaymentEventSnapshot(
        paidAmountCents: row.paidAmountCents,
        paidCurrency: row.paidCurrency,
        cashDirection: row.cashDirection,
        paidBaseCents: row.paidBaseCents,
        fxRateMicros: row.fxRateMicros,
      );

  final int? paidAmountCents;
  final String? paidCurrency;
  final String? cashDirection;
  final int? paidBaseCents;
  final int? fxRateMicros;

  bool matches(TransactionLedgerData row) =>
      paidAmountCents == row.paidAmountCents &&
      paidCurrency == row.paidCurrency &&
      cashDirection == row.cashDirection &&
      (paidCurrency == PaidCurrency.cny ||
          (paidBaseCents == row.paidBaseCents &&
              fxRateMicros == row.fxRateMicros));
}

extension AssetServicePaymentEdit on AssetService {
  /// 契约 5.7：按 eventId 修改某一次支付事件的金额/币种/方向。
  ///
  /// 三态语义：字段缺省=保持不变，`clearAmount`/`clearCashNature`=清空，
  /// 传值=写入。清金额时按决策 B1 同时清币种（服从契约 3.8）。
  /// 结果返回改前/改后快照，随回执一起持久化，作为变更留痕。
  Future<Map<String, Object?>> updatePaymentEvent(
    int eventId, {
    int? paidAmountCents,
    bool clearAmount = false,
    String? paidCurrency,
    int? paidBaseCents,
    int? fxRateMicros,
    String? cashDirection,
    bool clearCashNature = false,
    String? operationId,
    PaymentEventSnapshot? expected,
    CommitAdmissionLease? admissionLease,
  }) async {
    if (clearAmount && paidAmountCents != null) {
      throw ArgumentError('不能同时清空实付金额和写入新金额');
    }
    if (clearCashNature && cashDirection != null) {
      throw ArgumentError('不能同时清空现金方向和写入新方向');
    }
    // ignore: invalid_use_of_internal_member
    if (!identical(_db.resolvedEngine, _db)) {
      throw StateError('编辑支付信息必须独立提交，不能在外层事务中执行');
    }
    final payload = <String, Object?>{
      'eventId': eventId,
      'paidAmountCents': paidAmountCents,
      'clearAmount': clearAmount,
      'paidCurrency': paidCurrency,
      'paidBaseCents': paidBaseCents,
      'fxRateMicros': fxRateMicros,
      'cashDirection': cashDirection,
      'clearCashNature': clearCashNature,
      'expectedPaidAmountCents': expected?.paidAmountCents,
      'expectedPaidCurrency': expected?.paidCurrency,
      'expectedCashDirection': expected?.cashDirection,
      // Keep old CNY receipts compatible. Its base amount and rate are derived.
      if (expected?.paidBaseCents != null && expected?.paidCurrency != PaidCurrency.cny)
        'expectedPaidBaseCents': expected?.paidBaseCents,
      if (expected?.fxRateMicros != null && expected?.paidCurrency != PaidCurrency.cny)
        'expectedFxRateMicros': expected?.fxRateMicros,
    };
    return _mutate((userId) async {
      Future<Map<String, Object?>> write() async {
        final row = await (_db.select(_db.transactionLedger)
              ..where((t) => t.id.equals(eventId)))
            .getSingleOrNull();
        if (row == null) throw StateError('这条流水已不存在，请刷新');
        final asset = await _db.getAssetById(row.assetId, userId: userId);
        if (asset == null) throw StateError('权益不存在或不属于当前账户');
        if (expected != null && !expected.matches(row)) {
          throw StateError('这条流水的支付信息已变化，请重新读取后再改');
        }
        final amount = clearAmount
            ? null
            : (paidAmountCents ?? row.paidAmountCents);
        final direction = clearCashNature
            ? null
            : (cashDirection ?? row.cashDirection);
        AssetService._validateCashEvent(direction, amount);
        // B1：金额为 null 时币种必须为空（契约 3.8），所以清金额连带清币种。
        // v20：折算额随金额/币种一起重算；外币缺折算依据会在校验里被拒。
        final keepFx = amount == row.paidAmountCents &&
            (paidCurrency == null || paidCurrency == row.paidCurrency) &&
            paidBaseCents == null &&
            fxRateMicros == null;
        final money = amount == null
            ? (currency: null as String?, baseCents: null as int?, rateMicros: null as int?)
            : keepFx && row.paidCurrency != PaidCurrency.cny
            ? (currency: row.paidCurrency, baseCents: row.paidBaseCents, rateMicros: row.fxRateMicros)
            : AssetService._resolvePaidMoney(
                currency: paidCurrency ?? row.paidCurrency,
                paidAmountCents: amount,
                baseCents: paidBaseCents,
                rateMicros: fxRateMicros,
              );
        final currency = money.currency;
        final before = <String, Object?>{
          'paidAmountCents': row.paidAmountCents,
          'paidCurrency': row.paidCurrency,
          'paidBaseCents': row.paidBaseCents,
          'fxRateMicros': row.fxRateMicros,
          'cashDirection': row.cashDirection,
        };
        final after = <String, Object?>{
          'paidAmountCents': amount,
          'paidCurrency': currency,
          'paidBaseCents': money.baseCents,
          'fxRateMicros': money.rateMicros,
          'cashDirection': direction,
        };
        await (_db.update(_db.transactionLedger)
              ..where((t) => t.id.equals(eventId)))
            .write(
              TransactionLedgerCompanion(
                paidAmountCents: Value(amount),
                paidCurrency: Value(currency),
                paidBaseCents: Value(money.baseCents),
                fxRateMicros: Value(money.rateMicros),
                cashDirection: Value(direction),
              ),
            );
        return <String, Object?>{
          'eventId': eventId,
          'before': before,
          'after': after,
        };
      }

      return _receipts.runOrWrite<Map<String, Object?>>(
        userId: userId,
        operationId: operationId,
        commandType: 'payment.update_event',
        payload: payload,
        action: write,
        encode: jsonEncode,
        decode: (raw) => jsonDecode(raw) as Map<String, Object?>,
      );
    }, admissionLease: admissionLease);
  }
}
