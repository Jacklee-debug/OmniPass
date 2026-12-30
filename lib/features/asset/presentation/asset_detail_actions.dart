part of 'asset_detail_page.dart';

extension _AssetDetailActions on _AssetDetailPageState {
  Widget _buildInfoCard(String title, List<Widget> children) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontWeight: FontWeight.w500,
                fontSize: 14,
                color: valueColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ===== 操作按钮 =====
  Widget _buildActionButtons(
    AssetBaseData asset, {
    required bool legacyAmounts,
  }) {
    return Row(
      children: [
        Expanded(
          child: KeyedSubtree(
            key: ValueKey('renew-asset-${asset.id}'),
            child: _actionButton(
              label: '续费',
              icon: Icons.autorenew,
              color: Colors.blue,
              onTap: () => _showRenewAssetDialog(asset),
            ),
          ),
        ),
        if (legacyAmounts) ...[
          const SizedBox(width: 12),
          Expanded(
            child: _actionButton(
              label: asset.assetType == 'points' ? '积分入账' : '充值',
              icon: Icons.add_circle_outline,
              color: Colors.green,
              onTap: () => _showRechargeDialog(asset),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _actionButton(
              label: asset.assetType == 'points' ? '积分消费' : '消费',
              icon: Icons.remove_circle_outline,
              color: Colors.orange,
              onTap: () => _showConsumeDialog(asset),
            ),
          ),
        ],
      ],
    );
  }

  Widget _actionButton({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.2)),
        ),
        child: Column(
          children: [
            Icon(icon, color: color, size: 24),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w600,
                fontSize: 13,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ===== 状态管理 =====
  Widget _buildStatusManagement(AssetBaseData asset) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '状态管理',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _statusButton(
                  '激活',
                  Icons.play_circle_outline,
                  Colors.green,
                  asset.status != 'active',
                  () => _updateStatus('active'),
                ),
                const SizedBox(width: 8),
                _statusButton(
                  '冻结',
                  Icons.pause_circle_outline,
                  Colors.orange,
                  asset.status != 'frozen',
                  () => _updateStatus('frozen'),
                ),
                const SizedBox(width: 8),
                _statusButton(
                  '过期',
                  Icons.cancel_outlined,
                  Colors.red,
                  asset.status != 'expired',
                  () => _updateStatus('expired'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusButton(
    String label,
    IconData icon,
    Color color,
    bool enabled,
    VoidCallback onTap,
  ) {
    return Expanded(
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            color: enabled
                ? color.withValues(alpha: 0.08)
                : Colors.grey.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: enabled
                  ? color.withValues(alpha: 0.3)
                  : Colors.grey.withValues(alpha: 0.2),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: enabled ? color : Colors.grey),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: enabled ? color : Colors.grey,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ===== 交易记录 =====
  Widget _buildTransactionList(List<TransactionLedgerData> transactions) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  '交易记录',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                Text(
                  '共${transactions.length}笔',
                  style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...transactions.take(10).map((t) => _transactionItem(t)),
            if (transactions.length > 10)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Center(
                  child: Text(
                    '还有${transactions.length - 10}笔记录',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _transactionItem(TransactionLedgerData t) {
    final isPositive = t.txDirection == 'in';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: isPositive
                  ? Colors.green.withValues(alpha: 0.1)
                  : Colors.orange.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              isPositive ? Icons.add : Icons.remove,
              size: 16,
              color: isPositive ? Colors.green : Colors.orange,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.remark ??
                      const {
                        'purchase': '开通',
                        'renewal': '续费',
                        'recharge': '充值',
                        'earn': '获得',
                        'adjust': '核对修正',
                        'redeem': '兑换',
                        'consume': '使用',
                        'repay': '还款或恢复额度',
                        'bill': '新增欠款',
                        'refund': '退款',
                      }[t.txType] ??
                      t.txType,
                  style: const TextStyle(
                    fontWeight: FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
                Text(
                  DateFormat('MM-dd HH:mm').format(t.txTime),
                  style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
                ),
              ],
            ),
          ),
          Flexible(
            child: Text(
              '${isPositive ? '+' : '-'}${itemNumber(t.txAmount)} ${t.txUnit}',
              style: TextStyle(
                color: isPositive ? Colors.green : Colors.red,
                fontWeight: FontWeight.w600,
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ===== 方法 =====
  (String, String) _getCategoryInfo(String categoryId) {
    final canonicalId = canonicalAssetCategoryId(categoryId);
    final category = assetCategories.firstWhere(
      (item) => item.id == canonicalId,
      orElse: () => assetCategories.last,
    );
    return (category.icon, category.name);
  }

  String _getStatusText(String status) {
    switch (status) {
      case 'active':
        return '正常';
      case 'frozen':
        return '冻结';
      case 'expired':
        return '过期';
      default:
        return status;
    }
  }

  void _showRechargeDialog(AssetBaseData asset) {
    final isPoints = asset.assetType == 'points';
    final amountController = TextEditingController();
    final remarkController = TextEditingController();

    // A1-3：两步采集——先选本次事件性质，再填金额。
    // 性质决定 cashDirection，金额只影响 paidAmountCents；
    // 未确认金额不能反过来撤销已确认的方向。
    final paidController = TextEditingController();
    final fxRateController = TextEditingController();
    final fxBaseController = TextEditingController();
    String? cashDirection = isPoints ? null : 'out';
    String paidCurrency = PaidCurrency.cny;
    // 命令构造层生成一次；重试沿用同一个 ID，才谈得上幂等。
    final operationId = const Uuid().v4();
    final lease = SessionNotificationAction.captureBusinessLease();
    final assetService = ref.read(assetServiceProvider);
    var saving = false;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: Text(isPoints ? '积分入账' : '充值'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    enabled: !saving,
                    controller: amountController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: '到账数量',
                      suffixText: asset.valueUnit,
                    ),
                  ),
                  if (!isPoints) ...[
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: cashDirection ?? 'unknown',
                      decoration: const InputDecoration(labelText: '本次是否花钱'),
                      items: const [
                        DropdownMenuItem(
                          value: 'out',
                          child: Text('花钱充值 / 续费'),
                        ),
                        DropdownMenuItem(value: 'none', child: Text('免费 / 赠送')),
                        DropdownMenuItem(value: 'unknown', child: Text('稍后确认')),
                      ],
                      onChanged: saving
                          ? null
                          : (value) => setDialogState(
                              () => cashDirection = value == 'unknown'
                                  ? null
                                  : value,
                            ),
                    ),
                  ],
                  if (cashDirection == 'out') ...[
                    const SizedBox(height: 12),
                    TextField(
                      enabled: !saving,
                      controller: paidController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '实付金额（可留空）',
                        helperText: '到账量填在上面；这里填实际付出去的钱，留空表示未知',
                      ),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: paidCurrency,
                      decoration: const InputDecoration(labelText: '币种'),
                      items: [
                        for (final code in PaidCurrency.all)
                          DropdownMenuItem(
                            value: code,
                            child: Text(PaidCurrency.label(code)),
                          ),
                      ],
                      onChanged: saving
                          ? null
                          : (value) => setDialogState(
                              () => paidCurrency = changePaymentFxCurrency(
                                paidCurrency,
                                value,
                                rate: fxRateController,
                                base: fxBaseController,
                              ),
                            ),
                    ),
                    if (paidCurrency != PaidCurrency.cny)
                      PaidFxFields(
                        currency: paidCurrency,
                        amountCents: () =>
                            AmountInput.parse(paidController.text).cents,
                        amountChanges: paidController,
                        rateController: fxRateController,
                        baseController: fxBaseController,
                        compact: true,
                      ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    enabled: !saving,
                    controller: remarkController,
                    decoration: const InputDecoration(labelText: '备注（可选）'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: saving
                    ? null
                    : () async {
                        if (saving) return;
                        final messenger = ScaffoldMessenger.of(context);
                        final amount = double.tryParse(
                          amountController.text.trim(),
                        );
                        if (amount == null || !amount.isFinite || amount <= 0) {
                          messenger.showSnackBar(
                            const SnackBar(content: Text('请输入有效的到账数量')),
                          );
                          return;
                        }
                        int? paidCents;
                        if (cashDirection == 'out') {
                          final parsed = AmountInput.parse(paidController.text);
                          if (parsed.isInvalid) {
                            messenger.showSnackBar(
                              SnackBar(
                                content: Text(parsed.error ?? '请输入有效的实付金额'),
                              ),
                            );
                            return;
                          }
                          paidCents = parsed.isValid ? parsed.cents : null;
                        } else if (cashDirection == 'none') {
                          paidCents = 0;
                        }
                        setDialogState(() => saving = true);
                        try {
                          if (isPoints) {
                            await assetService.earnPoints(
                              widget.assetId,
                              amount,
                              description: remarkController.text,
                              operationId: operationId,
                              admissionLease: lease,
                            );
                          } else {
                            final currency = cashDirection == 'out'
                                ? paidCurrency
                                : PaidCurrency.cny;
                            final fx = parsePaymentFx(
                              amountCents: paidCents,
                              currency: currency,
                              rateText: fxRateController.text,
                              baseText: fxBaseController.text,
                            );
                            await assetService.recharge(
                              widget.assetId,
                              amount,
                              remark: remarkController.text,
                              cashDirection: cashDirection,
                              paidAmountCents: paidCents,
                              paidCurrency: paidCents == null ? null : currency,
                              paidBaseCents: fx.baseCents,
                              fxRateMicros: fx.rateMicros,
                              operationId: operationId,
                              admissionLease: lease,
                            );
                          }
                        } catch (error) {
                          if (ctx.mounted && mounted) {
                            messenger.showSnackBar(
                              SnackBar(content: Text('入账失败：$error')),
                            );
                            setDialogState(() => saving = false);
                          }
                          return;
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) refresh(() {});
                      },
                child: const Text('确认'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 契约 5.6：展示「已确认付费 N 次」，不写成「N 期」；
  /// 零金额/免费/仅延期不计，未知金额次数另列。
  Widget _buildPaidLine(AssetBaseData asset) {
    return FutureBuilder<PaidSummary>(
      future: ref.read(assetServiceProvider).getAssetPaidSummary(asset.id),
      builder: (context, snapshot) {
        final summary = snapshot.data;
        if (summary == null) return const SizedBox.shrink();
        final parts = <String>['已确认付费 ${summary.paymentCount} 次'];
        if (summary.exactKnownByCurrency.isNotEmpty) {
          final money = summary.exactKnownByCurrency.entries
              .map(
                (e) => '${e.key} ${formatBigCents(e.value, currency: e.key)}',
              )
              .join(' · ');
          parts.add('实付合计 $money');
        }
        if (summary.unknownPaymentCount > 0) {
          parts.add('其中 ${summary.unknownPaymentCount} 次金额未知');
        }
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            parts.join(' · '),
            style: TextStyle(fontSize: 13, color: AppTheme.textSecondary),
          ),
        );
      },
    );
  }

  /// A1-3：续费实付换算（分）。免费=0，留空或未分类=null，最多两位小数。
  int? _renewalPaidCents(String? cashDirection, String raw) {
    if (cashDirection == 'none') return 0;
    if (cashDirection != 'out') return null;
    final amount = AmountInput.parse(raw);
    if (amount.isInvalid) throw ArgumentError(amount.error);
    if (amount.cents == 0) throw ArgumentError('确认免费时请选择「免费 / 赠送」');
    return amount.cents;
  }

  void _showConsumeDialog(AssetBaseData asset) {
    final amountController = TextEditingController();
    final remarkController = TextEditingController();
    final operationId = const Uuid().v4();
    final lease = SessionNotificationAction.captureBusinessLease();
    final assetService = ref.read(assetServiceProvider);
    final isPoints = asset.assetType == 'points';
    var saving = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: Text(isPoints ? '积分消费' : '消费'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  enabled: !saving,
                  controller: amountController,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: '数量',
                    suffixText: asset.valueUnit,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  enabled: !saving,
                  controller: remarkController,
                  decoration: const InputDecoration(labelText: '备注（可选）'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: saving
                    ? null
                    : () async {
                        if (saving) return;
                        final messenger = ScaffoldMessenger.of(context);
                        final amount = double.tryParse(
                          amountController.text.trim(),
                        );
                        if (amount == null || !amount.isFinite || amount <= 0) {
                          messenger.showSnackBar(
                            const SnackBar(content: Text('请输入有效的消费数量')),
                          );
                          return;
                        }
                        setDialogState(() => saving = true);
                        try {
                          if (isPoints) {
                            await assetService.redeemPoints(
                              widget.assetId,
                              amount,
                              description: remarkController.text,
                              operationId: operationId,
                              admissionLease: lease,
                            );
                          } else {
                            await assetService.consume(
                              widget.assetId,
                              amount,
                              remark: remarkController.text,
                              operationId: operationId,
                              admissionLease: lease,
                            );
                          }
                        } catch (error) {
                          if (ctx.mounted && mounted) {
                            messenger.showSnackBar(
                              SnackBar(content: Text('消费失败：$error')),
                            );
                            setDialogState(() => saving = false);
                          }
                          return;
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) refresh(() {});
                      },
                child: const Text('确认'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
