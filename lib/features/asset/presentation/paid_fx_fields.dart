/// 外币折算输入：手填汇率自动算折算额，也可直接改折算额反算汇率。
///
/// 契约 v20：外币付款必须有折算依据（不联网取实时汇率），
/// 人民币付款不需要这两个字段（折算额自动等于原金额）。
library;

import 'package:flutter/material.dart';

import '../../../core/constants/currency.dart';
import '../../../core/money/fx_amount.dart';

/// 从两个输入框解析出汇率（1 外币 = rate/1e6 CNY）与折算额（分）。
///
/// 空串表示没填，格式和范围错误作为字段提示返回。
({int? baseCents, int? rateMicros, String? error}) parseFxInput({
  required String rateText,
  required String baseText,
}) {
  final rateRaw = rateText.trim();
  final baseRaw = baseText.trim();
  final rate = parsePositiveFxDecimal(rateRaw, digits: 6);
  final base = parsePositiveFxDecimal(baseRaw, digits: 2);
  if (rateRaw.isNotEmpty && rate == null) {
    return (baseCents: null, rateMicros: null, error: '请输入范围内的正汇率，最多六位小数');
  }
  if (baseRaw.isNotEmpty && base == null) {
    return (baseCents: null, rateMicros: null, error: '请输入范围内的正折算额，最多两位小数');
  }
  if (rate == null && base == null) {
    return (baseCents: null, rateMicros: null, error: '外币需要填写汇率或折算成人民币的金额');
  }
  return (baseCents: base, rateMicros: rate, error: null);
}

({int? baseCents, int? rateMicros}) parsePaymentFx({
  required int? amountCents,
  required String currency,
  required String rateText,
  required String baseText,
}) {
  if (amountCents == null || currency == PaidCurrency.cny) {
    return (baseCents: null, rateMicros: null);
  }
  final parsed = parseFxInput(rateText: rateText, baseText: baseText);
  if (parsed.error case final error?) throw ArgumentError(error);
  return (baseCents: parsed.baseCents, rateMicros: parsed.rateMicros);
}

/// 汇率（1 外币 = rate 元）→ 折算人民币（元）文本。
///
/// [amountCents] 是外币金额的整数分；rate 为普通小数（如 7.25）。
double fxBaseYuanFromRate(int amountCents, double rate) =>
    amountCents * rate / 100;

/// 折算人民币（元）→ 汇率（1 外币 = ? 元），与上式互逆。
double fxRateFromBaseYuan(int amountCents, double baseYuan) =>
    baseYuan * 100 / amountCents;

/// An exchange quote is tied to the currency that was selected when entered.
String changePaymentFxCurrency(
  String current,
  String? selected, {
  required TextEditingController rate,
  required TextEditingController base,
}) {
  final next = selected ?? PaidCurrency.cny;
  if (next != current) {
    rate.clear();
    base.clear();
  }
  return next;
}

class PaidFxFields extends StatefulWidget {
  const PaidFxFields({
    super.key,
    required this.currency,
    required this.amountCents,
    required this.rateController,
    required this.baseController,
    this.amountChanges,
    this.compact = false,
  });

  final String currency;

  /// 当前外币金额（分）；金额还没填完时返回 null，联动算不出结果就不算。
  final int? Function() amountCents;
  final Listenable? amountChanges;

  final TextEditingController rateController;
  final TextEditingController baseController;
  final bool compact;

  @override
  State<PaidFxFields> createState() => _PaidFxFieldsState();
}

class _PaidFxFieldsState extends State<PaidFxFields> {
  bool? _rateIsBasis;

  @override
  void initState() {
    super.initState();
    widget.amountChanges?.addListener(_refreshDerived);
  }

  @override
  void didUpdateWidget(PaidFxFields oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.amountChanges != widget.amountChanges) {
      oldWidget.amountChanges?.removeListener(_refreshDerived);
      widget.amountChanges?.addListener(_refreshDerived);
    }
    final currencyChanged = oldWidget.currency != widget.currency;
    if (currencyChanged) _rateIsBasis = null;
    final currency = widget.currency;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.currency != currency) return;
      if (currencyChanged && _rateIsBasis == null) {
        changePaymentFxCurrency(
          oldWidget.currency,
          currency,
          rate: widget.rateController,
          base: widget.baseController,
        );
      } else {
        _refreshDerived();
      }
    });
  }

  @override
  void dispose() {
    widget.amountChanges?.removeListener(_refreshDerived);
    super.dispose();
  }

  void _refreshDerived() {
    final useRate = _rateIsBasis;
    if (useRate == null) return;
    final basis = useRate ? widget.rateController : widget.baseController;
    final derived = useRate ? widget.baseController : widget.rateController;
    final amount = widget.amountCents();
    final value = parsePositiveFxDecimal(
      basis.text.trim(),
      digits: useRate ? 6 : 2,
    );
    var text = '';
    if (amount != null && amount > 0 && value != null) {
      final result = useRate
          ? roundedFxRatio(amount, value, kFxMicrosPerUnit)
          : roundedFxRatio(value, kFxMicrosPerUnit, amount);
      if (result > BigInt.zero &&
          result <= BigInt.from(kPortableIntegerLimit)) {
        if (useRate) {
          text = formatExactCents(result);
        } else {
          final micros = result.toInt();
          final fraction = (micros % kFxMicrosPerUnit).toString().padLeft(
            6,
            '0',
          );
          text = '${micros ~/ kFxMicrosPerUnit}.$fraction';
        }
      }
    }
    if (derived.text != text) derived.text = text;
  }

  void _rateChanged(String _) {
    _rateIsBasis = true;
    _refreshDerived();
  }

  void _baseChanged(String _) {
    _rateIsBasis = false;
    _refreshDerived();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: widget.compact ? 8 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${widget.currency} 付款请填汇率或折算人民币（不联网取实时汇率）',
            style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: widget.rateController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: '汇率（1 外币 = ? 元）',
                    isDense: true,
                  ),
                  onChanged: _rateChanged,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: widget.baseController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: '折算人民币（元）',
                    isDense: true,
                  ),
                  onChanged: _baseChanged,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
