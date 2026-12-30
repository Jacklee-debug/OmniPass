part of 'asset_detail_page.dart';

extension _ItemChange on _AssetDetailPageState {
  Future<void> _change(
    AssetDetail detail,
    AssetItem initial,
    String action,
  ) async {
    if (!_isCurrentSession) return;
    final service = ref.read(assetServiceProvider);
    final lease = SessionNotificationAction.captureBusinessLease();
    final notifications = await NotificationService.captureActionFor(service);
    if (!mounted || !_isCurrentSession) return;
    final changed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ItemChangeSheet(
        detail: detail,
        initial: initial,
        action: action,
        service: service,
        lease: lease,
      ),
    );
    if (changed != true || !mounted || !_isCurrentSession) return;
    refresh(() {});
    final synced = await attemptNotificationSync(notifications.run);
    if (mounted && _isCurrentSession) {
      showNotificationFeedback(
        ScaffoldMessenger.of(context),
        savedMessage: '条目变动已保存',
        synced: synced,
        action: notifications,
      );
    }
  }
}

class _ItemChangeSheet extends StatefulWidget {
  const _ItemChangeSheet({
    required this.detail,
    required this.initial,
    required this.action,
    required this.service,
    required this.lease,
  });
  final AssetDetail detail;
  final AssetItem initial;
  final String action;
  final AssetService service;
  final CommitAdmissionLease lease;
  @override
  State<_ItemChangeSheet> createState() => _ItemChangeState();
}

class _ItemChangeState extends State<_ItemChangeSheet> {
  late AssetItem item = widget.initial;
  late String action = widget.action;
  final amount = TextEditingController(),
      paid = TextEditingController(),
      base = TextEditingController(),
      rate = TextEditingController();
  String currency = PaidCurrency.cny;
  final operationId = const Uuid().v4();
  String? error;
  bool saving = false, confirmed = false;
  bool get canPurchase => const {
    'balance',
    'usage_quota',
    'ticket',
    'times',
    'duration',
  }.contains(item.itemType);
  bool get purchase => action == 'increase' && canPurchase;
  bool get adjust => action == 'adjust';
  bool get decrease => action == 'decrease';
  bool get active {
    final now = AppDateUtils.now();
    return item.itemType == 'debt' ||
        (item.expiresAt == null ||
                !AppDateUtils.isExpiredAtDayEnd(item.expiresAt!, now)) &&
            (item.startAt == null ||
                !DateUtils.dateOnly(item.startAt!).isAfter(now));
  }

  Map<String, String> get actions => {
    if (active) 'increase': itemFields(item.itemType).increase,
    if (active) 'decrease': itemFields(item.itemType).decrease,
    'adjust': '核对',
    if (active && canPurchase) 'gift': '获赠',
  };
  String get txType {
    if (adjust) return 'adjust';
    if (action == 'gift') return 'earn';
    return switch (canonicalItemType(item.itemType)) {
      'debt' => decrease ? 'repay' : 'bill',
      'credit' => decrease ? 'consume' : 'repay',
      'points' || 'mileage' => decrease ? 'redeem' : 'earn',
      _ => decrease ? 'consume' : 'recharge',
    };
  }

  double? get value =>
      parseItemNumber(item.itemType, amount.text, current: adjust);
  double? get next {
    final n = value;
    if (n == null) return null;
    return adjust
        ? n
        : itemAfterDelta(item.itemType, item.current, decrease ? -n : n);
  }

  String? get invalid {
    final n = value, after = next;
    if (n == null || after == null) {
      return itemQuantityError(item.itemType, amount.text, current: adjust) ??
          '请输入本次数量';
    }
    if (!adjust && n <= 0) return '变动量必须大于 0';
    if (after == item.current) return '当前值没有变化，请核对';
    if (!isValidAssetQuantity(after)) return '变动后数量超出范围';
    if (after < 0 && !(item.itemType == 'balance' && (adjust || !decrease))) {
      return '超出当前可用量';
    }
    if (canonicalItemType(item.itemType) == 'credit' &&
        item.baseline != null &&
        after > item.baseline!) {
      return '可用额度不能超过总授信';
    }
    return null;
  }

  @override
  void dispose() {
    for (final c in [amount, paid, base, rate]) {
      c.dispose();
    }
    super.dispose();
  }

  void select(AssetItem chosen, String mode) {
    if (chosen == item && action == mode) return;
    setState(() {
      item = chosen;
      action = mode;
      if (!actions.containsKey(mode)) action = 'adjust';
      error = null;
      confirmed = false;
      currency = PaidCurrency.cny;
      for (final c in [amount, paid, base, rate]) {
        c.clear();
      }
    });
  }

  Future<void> save() async {
    if (saving) return;
    if (invalid != null) {
      setState(() => error = invalid);
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final input = AmountInput.parse(purchase && confirmed ? paid.text : '');
      if (input.isInvalid) throw ArgumentError(input.error);
      final cents = input.cents;
      final fx = parsePaymentFx(
        amountCents: cents,
        currency: cents == null ? PaidCurrency.cny : currency,
        rateText: cents == null ? '' : rate.text,
        baseText: cents == null ? '' : base.text,
      );
      await widget.service.recordChange(
        itemId: item.id,
        expectedItem: item,
        txType: txType,
        amount: adjust
            ? itemAfterDelta(item.itemType, next!, -item.current).abs()
            : value!,
        targetCurrent: adjust ? next : null,
        note: '${item.name} · ${actions[action]}',
        cashDirection: purchase ? 'out' : 'none',
        paidAmountCents: cents,
        paidCurrency: cents == null ? null : currency,
        paidBaseCents: fx.baseCents,
        fxRateMicros: fx.rateMicros,
        operationId: operationId,
        admissionLease: widget.lease,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = e is ArgumentError ? e.message.toString() : e.toString();
        });
      }
    }
  }

  Widget preview(String label, double? number, {bool highlight = false}) =>
      Expanded(
        child: Column(
          children: [
            Text(label),
            Text(
              number == null ? '—' : itemNumber(number),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.bold,
                color: highlight ? Theme.of(context).colorScheme.primary : null,
              ),
            ),
            Text(item.unit),
          ],
        ),
      );
  @override
  Widget build(BuildContext context) {
    final heading = Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold);
    final color = Theme.of(context).colorScheme;
    const gap = SizedBox(height: 14);
    return PopScope(
      canPop: !saving,
      child: AbsorbPointer(
        absorbing: saving,
        child: EquitySheet(
          title: '权益变动',
          action: saving ? '保存中…' : '确认${actions[action] ?? '变动'}',
          save: save,
          child: EquityColumns(
            preview: [
              EquitySummary(
                caption: widget.detail.asset.name ?? '权益',
                title: item.name,
                note: itemFields(item.itemType).current,
                value: '${itemNumber(item.current)} ${item.unit}',
              ),
              EquityReview('变动核对', [
                ('权益类型', widget.detail.asset.subCategory ?? '未标注'),
                ('变动方式', actions[action] ?? '变动'),
                if (item.expiresAt != null)
                  ('条目到期', DateFormat('yyyy-MM-dd').format(item.expiresAt!)),
                if (widget.detail.extension is AssetSubscriptionData)
                  ('订阅合同', '保持不变'),
              ]),
            ],
            right: const [],
            left: [
              EquityPanel([
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: ItemBadge(item.itemType),
                  title: Text(widget.detail.asset.name ?? '权益'),
                  subtitle: Text(
                    '${widget.detail.merchant == null ? '' : merchantDisplayName(widget.detail.merchant!.name, system: widget.detail.merchant!.userId == null)} · ${widget.detail.asset.subCategory ?? '未标注'}',
                  ),
                ),
              ]),
              EquityPanel([
                Text('选择条目', style: heading),
                for (final it in widget.detail.items)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: ItemBadge(it.itemType),
                    selected: it.id == item.id,
                    title: Text(it.name),
                    subtitle: Text(
                      kQuantityItemTypes.contains(it.itemType)
                          ? '${itemNumber(it.current)} ${it.unit}'
                          : it.expiresAt == null
                          ? '期限待确认'
                          : DateFormat('yyyy-MM-dd').format(it.expiresAt!),
                    ),
                    trailing: it.id == item.id ? const Icon(Icons.check) : null,
                    onTap: kQuantityItemTypes.contains(it.itemType)
                        ? () => select(it, action)
                        : null,
                  ),
              ]),
              EquityPanel([
                Text('记录${actions[action] ?? '变动'}', style: heading),
                gap,
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final e in actions.entries)
                      ChoiceChip(
                        selected: action == e.key,
                        showCheckmark: false,
                        labelStyle: Theme.of(context).textTheme.labelLarge
                            ?.copyWith(
                              color: action == e.key
                                  ? color.primary
                                  : color.onSurface,
                            ),
                        label: Text(e.value),
                        onSelected: (_) => select(item, e.key),
                      ),
                  ],
                ),
                gap,
                TextField(
                  key: const ValueKey('change-quantity'),
                  controller: amount,
                  onChanged: (_) => setState(() => error = null),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    labelText: adjust
                        ? '核对后的当前值'
                        : decrease
                        ? '本次${actions[action]}'
                        : purchase || action == 'gift'
                        ? '本次到账'
                        : '本次增加',
                    suffixText: item.unit,
                  ),
                ),
                gap,
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: color.primary.withValues(alpha: .08),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        preview('变动前', item.current),
                        const Icon(Icons.arrow_forward),
                        preview(
                          '保存后',
                          invalid == null ? next : null,
                          highlight: true,
                        ),
                      ],
                    ),
                  ),
                ),
                gap,
                Text(
                  adjust ? '只记录实际差额，不计入实付。' : '仅调整「${item.name}」，其他条目与期限保持不变。',
                ),
                if (amount.text.isNotEmpty && invalid != null)
                  Text(invalid!, style: TextStyle(color: color.error)),
              ]),
              if (purchase)
                EquityPanel([
                  Text('支付信息', style: heading),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('确认本次实付'),
                    value: confirmed,
                    onChanged: (s) => setState(() => confirmed = s!),
                  ),
                  if (!confirmed) const Text('支出金额未知，不计入已知实付合计。'),
                  if (confirmed) ...[
                    FieldPair(
                      TextField(
                        controller: paid,
                        key: const ValueKey('change-paid'),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        onChanged: (s) {
                          if (s.trim().isEmpty) {
                            setState(() => confirmed = false);
                          }
                        },
                        decoration: const InputDecoration(
                          labelText: '本次实付',
                          helperText: '免费填 0，留空为未知',
                        ),
                      ),
                      DropdownButtonFormField<String>(
                        initialValue: currency,
                        decoration: const InputDecoration(labelText: '实付币种'),
                        items: [
                          for (final code in PaidCurrency.all)
                            DropdownMenuItem(value: code, child: Text(code)),
                        ],
                        onChanged: (v) => setState(
                          () => currency = changePaymentFxCurrency(
                            currency,
                            v,
                            rate: rate,
                            base: base,
                          ),
                        ),
                      ),
                    ),
                    if (currency != PaidCurrency.cny)
                      PaidFxFields(
                        currency: currency,
                        amountCents: () => AmountInput.parse(paid.text).cents,
                        amountChanges: paid,
                        rateController: rate,
                        baseController: base,
                      ),
                  ],
                ]),
              if (error != null)
                Text(error!, style: TextStyle(color: color.error)),
            ],
          ),
        ),
      ),
    );
  }
}
