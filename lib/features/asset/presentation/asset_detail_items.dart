part of 'asset_detail_page.dart';

/// 权益条目区（v9）：一权益多条目——余额/次数/积分/会员期。
extension _AssetDetailItems on _AssetDetailPageState {
  Widget _buildItemsSection(AssetDetail detail) {
    final now = AppDateUtils.now();
    return EquityPanel([
      Row(
        children: [
          Expanded(
            child: Text('权益条目', style: Theme.of(context).textTheme.titleMedium),
          ),
          TextButton.icon(
            icon: const Icon(Icons.add, size: 17),
            label: const Text('添加条目'),
            onPressed: () => _editItem(detail),
          ),
        ],
      ),
      if (detail.items.isEmpty) const Text('暂无条目，可按实际情况补录'),
      for (final it in detail.items)
        Builder(
          builder: (context) {
            final expired =
                it.expiresAt != null &&
                AppDateUtils.isExpiredAtDayEnd(it.expiresAt!, now);
            final pending =
                it.startAt != null &&
                DateUtils.dateOnly(it.startAt!).isAfter(now);
            final canUse = it.itemType == 'debt' || (!expired && !pending);
            final quantity = kQuantityItemTypes.contains(it.itemType);
            final repair = _needsQuantityCorrection(it);
            return Column(
              key: ValueKey('item-row-${it.id}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Divider(height: 22),
                Row(
                  children: [
                    ItemBadge(it.itemType),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            it.name,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          Text(
                            '${itemTypeLabel(it.itemType) ?? it.itemType}${expired
                                ? (it.itemType == 'debt' ? ' · 已过还款日' : ' · 已到期')
                                : pending
                                ? ' · 未生效'
                                : ''}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: '编辑条目',
                      key: ValueKey('edit-item-${it.id}'),
                      icon: const Icon(Icons.edit_outlined, size: 19),
                      onPressed: () => _editItem(detail, it),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(_itemSummary(it)),
                if (it.startAt != null)
                  Text('生效日期  ${DateFormat('yyyy-MM-dd').format(it.startAt!)}'),
                if (it.termInherited) const Text('跟随权益有效期'),
                if (it.itemType == 'balance' && it.current < 0)
                  const Text('余额为负，请核对待缴金额'),
                if (it.itemType == 'debt' && it.current < 0)
                  const Text('历史待还为负，请核对是否为溢缴款'),
                if (it.billingDay != null) Text('每月 ${it.billingDay} 日出账'),
                if (it.dueDay != null) Text('每月 ${it.dueDay} 日还款'),
                Wrap(
                  spacing: 4,
                  children: [
                    if (repair)
                      _itemActionButton('修正数量', () => _editItem(detail, it)),
                    if (quantity && !repair) ...[
                      if (canUse) ...[
                        _itemActionButton(
                          _amountAction(it, consume: false),
                          () => _change(detail, it, 'increase'),
                        ),
                        _itemActionButton(
                          _amountAction(it, consume: true),
                          () => _change(detail, it, 'decrease'),
                        ),
                      ],
                      _itemActionButton(
                        '核对',
                        () => _change(detail, it, 'adjust'),
                      ),
                    ],
                    if (it.expiresAt != null &&
                        it.itemType != 'debt' &&
                        it.itemType != 'usage_quota')
                      _itemActionButton('续费', () => _showRenewItemDialog(it)),
                    _itemActionButton(
                      '删除',
                      () => _confirmDeleteItem(it),
                      key: ValueKey('delete-item-${it.id}'),
                      danger: true,
                    ),
                  ],
                ),
              ],
            );
          },
        ),
    ]);
  }

  Widget _itemActionButton(
    String label,
    VoidCallback onPressed, {
    Key? key,
    bool danger = false,
  }) {
    return TextButton(
      key: key,
      onPressed: onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: danger ? AppTheme.error : AppTheme.primaryBlue,
      ),
      child: Text(label, style: const TextStyle(fontSize: 13)),
    );
  }

  bool _isQuantityItem(AssetItem item) =>
      kQuantityItemTypes.contains(item.itemType);

  String _amountAction(AssetItem item, {required bool consume}) =>
      switch (item.itemType) {
        'usage_quota' => consume ? '使用' : '加购额度',
        'debt' => consume ? '还款' : '新增欠款',
        'credits' || 'credit' => consume ? '使用额度' : '恢复额度',
        'times' => consume ? '使用' : '增加次数',
        'duration' => consume ? '使用' : '增加时长',
        'ticket' => consume ? '使用' : '增加张数',
        'points' => consume ? '兑换' : '积分入账',
        'mileage' || 'miles' => consume ? '兑换' : '里程入账',
        _ => consume ? '消费' : '充值',
      };

  String _itemSummary(AssetItem item) {
    final expires = item.expiresAt == null
        ? ''
        : ' · 至 ${DateFormat('yyyy-MM-dd').format(item.expiresAt!)}';
    if (!_isQuantityItem(item)) {
      return '${item.state == 'permanent'
          ? '永久有效'
          : item.state != null
          ? '状态：${item.state}'
          : (expires.isEmpty ? '期限待确认' : '服务权益')}$expires${item.autoRenew ? ' · 自动续费' : ''}';
    }
    final (currentLabel, baselineLabel) = switch (item.itemType) {
      'usage_quota' => ('当前可用量', '初始额度'),
      'times' => ('剩余', '总量'),
      'duration' => ('剩余时长', '总时长'),
      'ticket' => ('剩余张数', '总张数'),
      'points' => ('当前积分', '初始积分'),
      'credits' || 'credit' => ('可用额度', '授信额度'),
      'mileage' || 'miles' => ('当前里程', '初始里程'),
      'debt' => ('当前欠款', '初始欠款'),
      _ => ('当前余额', '初始余额'),
    };
    final baseline = item.baseline == null
        ? ''
        : ' · $baselineLabel：${_fmtNum(item.baseline!)} ${item.unit}';
    final term = item.state == 'permanent' && item.expiresAt == null
        ? ' · 永久有效'
        : expires;
    return '$currentLabel：${_fmtNum(item.current)} ${item.unit}$baseline$term';
  }

  String _fmtNum(double v) => itemNumber(v);

  bool _needsQuantityCorrection(AssetItem item) {
    final baseline = item.baseline;
    return (baseline != null &&
            !isValidAssetQuantity(baseline, nonNegative: true)) ||
        !isValidAssetQuantity(
          item.current,
          nonNegative: !allowsSignedItemCurrent(item.itemType),
        );
  }

  Future<void> _editItem(AssetDetail detail, [AssetItem? old]) async {
    if (!_isCurrentSession) return;
    final asset = detail.asset;
    // Adding the first typed item must not silently hide an old balance.
    if (detail.items.isEmpty && !asset.itemsAuthoritative) {
      await _beginEdit();
      return;
    }
    final lease = SessionNotificationAction.captureBusinessLease();
    final service = ref.read(assetServiceProvider);
    final subscription = detail.extension is AssetSubscriptionData
        ? detail.extension as AssetSubscriptionData
        : null;
    final parentEnd = subscription?.currentPeriodEnd ?? asset.effectiveUntil;
    final catalog = ref.read(catalogServiceProvider);
    Map<String, List<String>> options;
    try {
      options = await catalog.itemNameOptions();
    } catch (_) {
      if (!mounted || !_isCurrentSession) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('无法读取自定义条目名称，仍可手动填写')));
      options = const {};
    }
    if (!mounted || !_isCurrentSession) return;
    final input = await editItemSheet(
      context,
      names: options,
      title: asset.name ?? '权益',
      subtitle:
          '${detail.merchant?.name ?? ''} · ${asset.subCategory ?? '未标注'}',
      parentEnd: parentEnd,
      initial: old == null ? null : ItemInput.fromItem(old),
      locked: old != null,
      suggested: asset.assetType == 'subscription' ? 'usage_quota' : 'times',
    );
    if (input == null || !mounted || !_isCurrentSession) return;
    try {
      final notification = await NotificationService.captureActionFor(service);
      final edited = AssetItemsCompanion(
        id: old == null ? const Value.absent() : Value(old.id),
        itemType: Value(input.type),
        unit: Value(input.unit),
        name: Value(input.name),
        current: Value(
          isSubscriptionServiceItemType(input.type)
              ? old?.current ?? 0
              : double.parse(input.current),
        ),
        baseline: Value(double.tryParse(input.baseline)),
        state: Value(input.state),
        startAt: Value(input.start),
        expiresAt: Value(
          input.inherit && old?.termInherited == true
              ? old?.expiresAt
              : input.end,
        ),
        termInherited: Value(input.inherit),
        renewCycle: Value(input.cycle),
        autoRenew: Value(input.autoRenew),
        billingDay: Value(input.billingDay),
        dueDay: Value(input.dueDay),
        sortOrder: Value(old?.sortOrder ?? detail.items.length),
      );
      final syncAutoRenew =
          subscription != null &&
          isSubscriptionServiceItemType(input.type) &&
          old?.autoRenew != input.autoRenew;
      await service.updateAssetProfile(
        expected: detail,
        asset: AssetBaseCompanion(id: Value(asset.id)),
        items: [
          for (final row in detail.items)
            if (row.id == old?.id)
              edited
            else
              AssetItemsCompanion(id: Value(row.id)),
          if (old == null) edited,
        ],
        subscription: syncAutoRenew
            ? AssetSubscriptionCompanion(
                autoRenew: Value(
                  input.autoRenew ||
                      detail.items.any(
                        (i) =>
                            i.id != old?.id &&
                            isSubscriptionServiceItemType(i.itemType) &&
                            i.autoRenew,
                      ),
                ),
              )
            : null,
        operationId: const Uuid().v4(),
        admissionLease: lease,
      );
      if (!mounted || !_isCurrentSession) return;
      refresh(() {});
      final synced = await attemptNotificationSync(notification.run);
      if (mounted && _isCurrentSession) {
        showNotificationFeedback(
          ScaffoldMessenger.of(context),
          savedMessage: '条目已保存',
          synced: synced,
          action: notification,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('条目保存失败  $e')));
      }
    }
  }

  /// 一键续费：从原到期日起顺延（防遗忘核心闭环）。
  Future<void> _showRenewItemDialog(
    AssetItem item, {
    bool fromContract = false,
    CommitAdmissionLease? admissionLease,
  }) async {
    if (_renewing) return;
    final lease =
        admissionLease ?? SessionNotificationAction.captureBusinessLease();
    final contractEnd = _contractEnd;
    final independent =
        !fromContract && !item.termInherited && contractEnd.present;
    final base = AppDateUtils.renewalBase(item.expiresAt, DateTime.now());
    final paidController = TextEditingController();
    final rate = TextEditingController();
    final baseAmount = TextEditingController();
    var currency = PaidCurrency.isSupported(_subscriptionCurrency)
        ? _subscriptionCurrency!
        : PaidCurrency.cny;
    String? cashDirection = 'out';
    String? paidError;
    final operationId = const Uuid().v4();
    final route = DialogRoute<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('续费「${item.name}」'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '当前到期：${item.expiresAt == null ? "未设置" : DateFormat('yyyy-MM-dd').format(item.expiresAt!)}',
                ),
                const SizedBox(height: 12),
                // A1-3：两步采集——先选性质，再填金额（可留空=未知）。
                DropdownButtonFormField<String>(
                  initialValue: cashDirection ?? 'unknown',
                  decoration: const InputDecoration(labelText: '本次是否花钱'),
                  items: const [
                    DropdownMenuItem(value: 'out', child: Text('花钱续费')),
                    DropdownMenuItem(value: 'none', child: Text('免费 / 赠送')),
                    DropdownMenuItem(value: 'unknown', child: Text('稍后确认')),
                  ],
                  onChanged: (value) => setDialogState(() {
                    cashDirection = value == 'unknown' ? null : value;
                    paidError = null;
                  }),
                ),
                if (cashDirection == 'out')
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: TextField(
                      controller: paidController,
                      onChanged: (_) {
                        if (paidError != null) {
                          setDialogState(() => paidError = null);
                        }
                      },
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: '实付金额（$currency，可留空）',
                        errorText: paidError,
                        helperText: '留空表示金额未知',
                      ),
                    ),
                  ),
                if (cashDirection == 'out') ...[
                  DropdownButtonFormField<String>(
                    initialValue: currency,
                    decoration: const InputDecoration(labelText: '实付币种'),
                    items: [
                      for (final code in PaidCurrency.all)
                        DropdownMenuItem(value: code, child: Text(code)),
                    ],
                    onChanged: (value) => setDialogState(() {
                      currency = changePaymentFxCurrency(
                        currency,
                        value,
                        rate: rate,
                        base: baseAmount,
                      );
                    }),
                  ),
                  if (currency != PaidCurrency.cny)
                    PaidFxFields(
                      currency: currency,
                      amountCents: () =>
                          AmountInput.parse(paidController.text).cents,
                      amountChanges: paidController,
                      rateController: rate,
                      baseController: baseAmount,
                    ),
                ],
                const SizedBox(height: 8),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.add_circle_outline),
                  title: const Text('顺延 1 个月'),
                  onTap: () => _renewItem(
                    item,
                    AppDateUtils.addCalendarMonths(base, 1),
                    ctx,
                    lease,
                    cashDirection: cashDirection,
                    paidText: paidController.text,
                    paidCurrency: currency,
                    rateText: rate.text,
                    baseText: baseAmount.text,
                    contractEnd: contractEnd,
                    independent: independent,
                    showPaidError: (message) =>
                        setDialogState(() => paidError = message),
                    operationId: operationId,
                  ),
                ),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.add_circle_outline),
                  title: const Text('顺延 1 年（保险/年审）'),
                  onTap: () => _renewItem(
                    item,
                    AppDateUtils.addCalendarMonths(base, 12),
                    ctx,
                    lease,
                    cashDirection: cashDirection,
                    paidText: paidController.text,
                    paidCurrency: currency,
                    rateText: rate.text,
                    baseText: baseAmount.text,
                    contractEnd: contractEnd,
                    independent: independent,
                    showPaidError: (message) =>
                        setDialogState(() => paidError = message),
                    operationId: operationId,
                  ),
                ),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.calendar_month_outlined),
                  title: const Text('自选日期…'),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: base,
                      firstDate: AppDateUtils.renewalBase(null, DateTime.now()),
                      lastDate: DateTime(
                        base.year >= 2100 ? base.year + 1 : 2100,
                        12,
                        31,
                      ),
                    );
                    if (picked != null && ctx.mounted) {
                      _renewItem(
                        item,
                        picked,
                        ctx,
                        lease,
                        cashDirection: cashDirection,
                        paidText: paidController.text,
                        paidCurrency: currency,
                        rateText: rate.text,
                        baseText: baseAmount.text,
                        contractEnd: contractEnd,
                        independent: independent,
                        showPaidError: (message) =>
                            setDialogState(() => paidError = message),
                        operationId: operationId,
                      );
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
    await Navigator.of(context, rootNavigator: true).push(route);
    await route.completed;
    paidController.dispose();
    rate.dispose();
    baseAmount.dispose();
  }

  Future<void> _renewItem(
    AssetItem item,
    DateTime newExpires,
    BuildContext dialogContext,
    CommitAdmissionLease lease, {
    required String? cashDirection,
    required String paidText,
    required ValueChanged<String> showPaidError,
    required Value<DateTime?> contractEnd,
    required bool independent,
    required String operationId,
    String paidCurrency = 'CNY',
    String rateText = '',
    String baseText = '',
  }) async {
    if (_renewing) return;
    final int? paidAmountCents;
    try {
      paidAmountCents = _renewalPaidCents(cashDirection, paidText);
    } on ArgumentError catch (error) {
      showPaidError(error.message.toString());
      return;
    }
    _renewing = true;
    final service = ref.read(assetServiceProvider);
    try {
      final notificationAction = await NotificationService.captureActionFor(
        service,
      );
      await service.renewAssetExpiry(
        item.assetId,
        newExpires,
        itemId: item.id,
        expectedExpiresAt: item.expiresAt,
        expectedContractEnd: contractEnd,
        independentTerm: independent,
        recordCashEvent: true,
        cashDirection: cashDirection,
        paidAmountCents: paidAmountCents,
        paidCurrency: paidAmountCents == null
            ? null
            : (cashDirection == 'out' ? paidCurrency : PaidCurrency.cny),
        paidBaseCents: parsePaymentFx(
          amountCents: paidAmountCents,
          currency: cashDirection == 'out' ? paidCurrency : PaidCurrency.cny,
          rateText: rateText,
          baseText: baseText,
        ).baseCents,
        fxRateMicros: parsePaymentFx(
          amountCents: paidAmountCents,
          currency: cashDirection == 'out' ? paidCurrency : PaidCurrency.cny,
          rateText: rateText,
          baseText: baseText,
        ).rateMicros,
        operationId: operationId,
        admissionLease: lease,
      );
      // 到期日更新后立即重排提醒（防遗忘闭环）
      final synced = await attemptNotificationSync(notificationAction.run);
      if (!mounted) return;
      if (dialogContext.mounted) Navigator.of(dialogContext).pop();
      showNotificationFeedback(
        ScaffoldMessenger.of(context),
        savedMessage:
            '「${item.name}」已续至 ${DateFormat('yyyy-MM-dd').format(newExpires)}',
        synced: synced,
        successSuffix: '，提醒已更新',
        action: notificationAction,
      );
      refresh(() {});
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('续期失败：$error')));
      }
    } finally {
      _renewing = false;
    }
  }

  Future<void> _confirmDeleteItem(AssetItem item) async {
    final service = ref.read(assetServiceProvider);
    // Capture before the confirmation dialog so a session change while the
    // dialog is open cannot be attached to this deletion intent.
    final lease = SessionNotificationAction.captureBusinessLease();
    final notificationAction = await NotificationService.captureActionFor(
      service,
    );
    if (!mounted || !context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除条目「${item.name}」'),
        content: const Text('删除后不再显示该条目及余额，已发生的流水和实付会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        await service.deleteItem(item.id, admissionLease: lease);
      } on ExpiredBusinessIntent {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('会话已变更，此删除操作已失效；请重新打开并确认'),
            backgroundColor: AppTheme.error,
          ),
        );
        return;
      }
      final synced = await attemptNotificationSync(notificationAction.run);
      if (!mounted) return;
      refresh(() {});
      showNotificationFeedback(
        ScaffoldMessenger.of(context),
        savedMessage: '条目已删除',
        synced: synced,
        action: notificationAction,
      );
    }
  }
}
