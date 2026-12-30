/// 权益详情「流水」区块：列出这次权益的变动记录，可按事件修改支付信息。
///
/// 契约 5.7：编辑针对具体 eventId；金额/币种/方向各有「保持不变 / 清空 / 填入」三态。
/// 折叠时不查询数据库（与「账号与访问」一致）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../app/theme.dart';
import '../../../core/constants/currency.dart';
import '../../../core/money/amount_input.dart';
import '../../../database/app_database.dart';
import '../../../services/asset_service.dart';
import '../../../services/session_notification_action.dart';
import 'paid_fx_fields.dart';

class AssetLedgerSection extends ConsumerStatefulWidget {
  const AssetLedgerSection({super.key, required this.assetId});

  final int assetId;

  @override
  ConsumerState<AssetLedgerSection> createState() => _AssetLedgerSectionState();
}

class _AssetLedgerSectionState extends ConsumerState<AssetLedgerSection> {
  List<TransactionLedgerData> _rows = const [];
  bool _loading = false;
  bool _loaded = false;
  bool _loadFailed = false;
  late final int _sessionGeneration;
  final _sessionChanges = SessionNotificationAction.generationChanges;

  bool get _isCurrentSession => _sessionChanges.value == _sessionGeneration;

  @override
  void initState() {
    super.initState();
    _sessionGeneration = _sessionChanges.value;
    _sessionChanges.addListener(_sessionChanged);
  }

  @override
  void dispose() {
    _sessionChanges.removeListener(_sessionChanged);
    super.dispose();
  }

  void _sessionChanged() {
    setState(() => _rows = const []);
  }

  Future<void> _ensureLoaded() async {
    if (!_loaded) await _load();
  }

  Future<void> _load() async {
    if (_loading || !_isCurrentSession) return;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    final List<TransactionLedgerData> list;
    try {
      list = await ref
          .read(assetServiceProvider)
          .getTransactions(widget.assetId);
    } on Object {
      if (!mounted || !_isCurrentSession) return;
      setState(() {
        _loading = false;
        _loaded = false;
        _loadFailed = true;
      });
      return;
    }
    if (!mounted || !_isCurrentSession) return;
    setState(() {
      _rows = list;
      _loading = false;
      _loaded = true;
    });
  }

  String _txTypeLabel(String raw) =>
      const {
        'purchase': '开通',
        'renewal': '续费',
        'recharge': '充值',
        'consume': '消费',
        'earn': '获得',
        'adjust': '核对修正',
        'bill': '新增欠款',
        'repay': '还款或恢复额度',
        'redeem': '兑换',
        'expire': '过期',
        'refund': '退款',
      }[raw] ??
      raw;

  String _rowLabel(TransactionLedgerData row) {
    if (const {'Credits', 'Token'}.contains(row.txUnit)) {
      if (row.txType == 'recharge') return '加购额度';
      if (row.txType == 'consume') return '使用额度';
    }
    return _txTypeLabel(row.txType);
  }

  String _paidLabel(TransactionLedgerData row) {
    final cents = row.paidAmountCents;
    if (cents == null) {
      return switch (row.cashDirection) {
        null => '实付未确认',
        'none' => '无现金事件',
        _ => '实付未知',
      };
    }
    if (cents == 0) return '免费';
    final symbol =
        const {
          'CNY': '¥',
          'HKD': 'HK\$',
          'USD': '\$',
          'EUR': '€',
          'JPY': '¥',
        }[row.paidCurrency] ??
        '${row.paidCurrency ?? ''} ';
    final whole = cents ~/ 100;
    final frac = cents % 100;
    final text = frac == 0
        ? '$whole'
        : '$whole.${frac.toString().padLeft(2, '0')}';
    final inbound = row.cashDirection == 'in';
    return '${inbound ? '退回' : '实付'} $symbol$text';
  }

  @override
  Widget build(BuildContext context) {
    if (!_isCurrentSession) return const SizedBox.shrink();
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 16),
          title: const Text(
            '流水',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          subtitle: const Text(
            '每次开通、充值、消费都记一条；点条目可改支付信息',
            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
          ),
          onExpansionChanged: (open) {
            if (open) _ensureLoaded();
          },
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          children: [
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              )
            else if (_loadFailed)
              TextButton(onPressed: _load, child: const Text('流水加载失败，点击重试'))
            else if (_loaded && _rows.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  '暂无流水',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              )
            else
              ..._rows.map(
                (row) => ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    row.cashDirection == 'in'
                        ? Icons.south_west
                        : row.cashDirection == null
                        ? Icons.help_outline
                        : Icons.north_east,
                    size: 18,
                    color: AppTheme.textSecondary,
                  ),
                  title: Text(
                    '${_rowLabel(row)} '
                    '${row.txDirection == 'in' ? '+' : '-'}'
                    '${row.txAmount.toString()} ${row.txUnit}',
                    style: const TextStyle(fontSize: 13),
                  ),
                  subtitle: Text(
                    '${_formatDate(row.txTime)} · ${_paidLabel(row)}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.edit_outlined, size: 16),
                  onTap: () => _editDialog(row),
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _formatDate(DateTime time) {
    final local = time.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  Future<void> _editDialog(TransactionLedgerData row) async {
    if (!_isCurrentSession) return;
    final lease = SessionNotificationAction.captureBusinessLease();
    var amountMode = 'keep'; // keep / clear / set
    var directionMode = 'keep'; // keep / clear / set
    var direction = row.cashDirection ?? 'out';
    var currency = row.paidCurrency ?? PaidCurrency.cny;
    final amountCtrl = TextEditingController();
    final fxRateCtrl = TextEditingController();
    final fxBaseCtrl = TextEditingController();
    final operationId = const Uuid().v4();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text('修改支付：${_rowLabel(row)}'),
          content: SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('实付金额', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 6),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'keep', label: Text('保持不变')),
                      ButtonSegment(value: 'clear', label: Text('清空')),
                      ButtonSegment(value: 'set', label: Text('填入')),
                    ],
                    selected: {amountMode},
                    onSelectionChanged: (v) =>
                        setState(() => amountMode = v.first),
                  ),
                  if (amountMode == 'set') ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: amountCtrl,
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      decoration: const InputDecoration(
                        labelText: '金额（元）',
                        hintText: '例如 179 或 179.50',
                      ),
                    ),
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: currency,
                      decoration: const InputDecoration(labelText: '币种'),
                      items: [
                        for (final code in PaidCurrency.all)
                          DropdownMenuItem(
                            value: code,
                            child: Text(PaidCurrency.label(code)),
                          ),
                      ],
                      onChanged: (v) => setState(
                        () => currency = changePaymentFxCurrency(
                          currency,
                          v,
                          rate: fxRateCtrl,
                          base: fxBaseCtrl,
                        ),
                      ),
                    ),
                    if (currency != PaidCurrency.cny)
                      PaidFxFields(
                        currency: currency,
                        amountCents: () {
                          final parsed = AmountInput.parse(amountCtrl.text);
                          return parsed.isValid ? parsed.cents : null;
                        },
                        amountChanges: amountCtrl,
                        rateController: fxRateCtrl,
                        baseController: fxBaseCtrl,
                        compact: true,
                      ),
                  ],
                  if (amountMode == 'clear')
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text(
                        '清空金额时会同时清空币种（契约 3.8），现金方向保留。',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  const Text('现金方向', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 6),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'keep', label: Text('保持不变')),
                      ButtonSegment(value: 'clear', label: Text('清除')),
                      ButtonSegment(value: 'set', label: Text('改为')),
                    ],
                    selected: {directionMode},
                    onSelectionChanged: (v) =>
                        setState(() => directionMode = v.first),
                  ),
                  if (directionMode == 'set') ...[
                    const SizedBox(height: 8),
                    DropdownButtonFormField<String>(
                      initialValue: direction,
                      decoration: const InputDecoration(labelText: '方向'),
                      items: const [
                        DropdownMenuItem(value: 'out', child: Text('支出（我付钱）')),
                        DropdownMenuItem(value: 'in', child: Text('回流（退钱给我）')),
                        DropdownMenuItem(
                          value: 'none',
                          child: Text('无现金（免费/赠送）'),
                        ),
                      ],
                      onChanged: (v) => setState(() => direction = v ?? 'out'),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted || !_isCurrentSession) return;

    int? cents;
    if (amountMode == 'set') {
      final parsed = AmountInput.parse(amountCtrl.text);
      if (parsed.status != AmountStatus.valid) {
        _snack(
          parsed.status == AmountStatus.empty
              ? '请输入金额，或选择「保持不变」'
              : '金额格式不对：只接受数字，最多两位小数',
        );
        return;
      }
      cents = parsed.cents;
    }
    try {
      final fx = parsePaymentFx(
        amountCents: cents,
        currency: currency,
        rateText: fxRateCtrl.text,
        baseText: fxBaseCtrl.text,
      );
      await ref
          .read(assetServiceProvider)
          .updatePaymentEvent(
            row.id,
            paidAmountCents: cents,
            clearAmount: amountMode == 'clear',
            paidCurrency: amountMode == 'set' ? currency : null,
            paidBaseCents: fx.baseCents,
            fxRateMicros: fx.rateMicros,
            cashDirection: directionMode == 'set' ? direction : null,
            clearCashNature: directionMode == 'clear',
            operationId: operationId,
            expected: PaymentEventSnapshot.fromRow(row),
            admissionLease: lease,
          );
      await _load();
      _snack('已保存');
    } on Object catch (e) {
      _snack('$e'.replaceFirst('Exception: ', ''));
    }
  }

  void _snack(String text) {
    if (!mounted || !_isCurrentSession) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }
}
