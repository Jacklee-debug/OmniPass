import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../core/constants/item_fields.dart';
import '../../../core/constants/item_types.dart';
import '../../../database/app_database.dart';
import '../../../services/equity_catalog_service.dart';
import 'equity_layout.dart';

class ItemInput {
  const ItemInput({
    required this.type,
    this.name = '',
    this.unit = '',
    this.current = '',
    this.baseline = '',
    this.start,
    this.end,
    this.inherit = false,
    this.state,
    this.billingDay,
    this.dueDay,
    this.cycle,
    this.autoRenew = false,
  });
  final String type, name, unit, current, baseline;
  final DateTime? start, end;
  final String? state, cycle;
  final int? billingDay, dueDay;
  final bool inherit, autoRenew;
  factory ItemInput.fromItem(AssetItem item) => ItemInput(
    type: item.itemType,
    name: item.name,
    unit: item.unit,
    current: itemNumber(item.current),
    baseline: item.baseline == null ? '' : itemNumber(item.baseline!),
    start: item.startAt,
    end: item.expiresAt,
    inherit: item.termInherited,
    state: item.state,
    billingDay: item.billingDay,
    dueDay: item.dueDay,
    cycle: item.renewCycle,
    autoRenew: item.autoRenew,
  );
}

Future<ItemInput?> editItemSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  DateTime? parentEnd,
  ItemInput? initial,
  bool locked = false,
  Map<String, List<String>> names = const {},
  String suggested = 'times',
}) => showDialog<ItemInput>(
  context: context,
  barrierDismissible: false,
  builder: (_) => ItemEditor(
    title: title,
    subtitle: subtitle,
    parentEnd: parentEnd,
    initial: initial,
    locked: locked,
    names: names,
    suggested: suggested,
  ),
);

class ItemEditor extends StatefulWidget {
  const ItemEditor({
    super.key,
    required this.title,
    required this.subtitle,
    this.initial,
    this.parentEnd,
    this.locked = false,
    this.names = const {},
    this.suggested = 'times',
  });
  final String title, subtitle, suggested;
  final ItemInput? initial;
  final DateTime? parentEnd;
  final bool locked;
  final Map<String, List<String>> names;
  @override
  State<ItemEditor> createState() => _EditorState();
}

class _EditorState extends State<ItemEditor> {
  final form = GlobalKey<FormState>();
  final name = TextEditingController(),
      current = TextEditingController(),
      base = TextEditingController(),
      bill = TextEditingController(),
      due = TextEditingController();
  late String type, unit, mode, cycle;
  DateTime? start, end;
  bool copy = false, auto = false;
  String? error;
  String get kind => canonicalItemType(type);
  bool get service => kind == 'service';
  bool get financial => kind == 'credit' || kind == 'debt';
  List<String> get names =>
      widget.names[kind] ??
      EquityCatalogService.defaultItemNames[kind] ??
      const [];
  @override
  void initState() {
    super.initState();
    reset(widget.initial ?? ItemInput(type: widget.suggested));
  }

  void reset(ItemInput v) {
    type = v.type;
    unit = v.unit.isNotEmpty || widget.locked
        ? v.unit
        : kind == 'usage_quota'
        ? ''
        : itemTypeUnit(type);
    name.text = v.name.isNotEmpty
        ? v.name
        : names.firstOrNull ?? itemTypeLabel(type) ?? type;
    current.text = v.current;
    base.text = v.baseline;
    bill.text = v.billingDay?.toString() ?? '';
    due.text = v.dueDay?.toString() ?? '';
    start = v.start;
    end = v.end;
    cycle = v.cycle ?? 'none';
    auto = v.autoRenew;
    copy = false;
    mode = v.inherit && kind != 'debt'
        ? 'parent'
        : end != null
        ? 'fixed'
        : v.state == 'permanent'
        ? 'forever'
        : 'unknown';
    error = null;
  }

  @override
  void dispose() {
    for (final c in [name, current, base, bill, due]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> choose(String id) async {
    if (id == kind || widget.locked) return;
    if (current.text.isNotEmpty ||
        base.text.isNotEmpty ||
        start != null ||
        end != null ||
        auto ||
        cycle != 'none' ||
        bill.text.isNotEmpty ||
        due.text.isNotEmpty ||
        !names.contains(name.text)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('切换条目类型？'),
          content: const Text('将重新填写名称、数量和期限。跨类型不会换算数量。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('重新填写'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() => reset(ItemInput(type: id)));
  }

  Future<void> pick(bool from) async {
    final d = await showDatePicker(
      context: context,
      initialDate: (from ? start : end) ?? DateTime.now(),
      firstDate: DateTime(1),
      lastDate: DateTime(9999, 12, 31),
    );
    if (mounted && d != null) {
      setState(() {
        if (from) {
          start = d;
        } else {
          end = d;
        }
        error = null;
      });
    }
  }

  Widget dateField(bool from) {
    final date = from ? start : end;
    return InkWell(
      onTap: () => pick(from),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: from
              ? '生效日期（选填）'
              : kind == 'debt'
              ? '还款期限'
              : '截止日期',
          suffixIcon: from && date != null
              ? IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => start = null),
                )
              : const Icon(Icons.calendar_today_outlined, size: 18),
        ),
        child: Text(
          date == null ? '选择日期' : DateFormat('yyyy-MM-dd').format(date),
        ),
      ),
    );
  }

  void submit() {
    setState(() => error = null);
    if (!form.currentState!.validate()) return;
    final expiry = mode == 'parent'
        ? widget.parentEnd
        : mode == 'fixed'
        ? end
        : null;
    if (mode == 'fixed' && end == null) {
      setState(() => error = '请选择截止日期');
      return;
    }
    if (mode == 'parent' && expiry == null && widget.initial?.inherit != true) {
      setState(() => error = '请先设置权益的截止日期');
      return;
    }
    if (start != null &&
        expiry != null &&
        DateUtils.dateOnly(expiry).isBefore(DateUtils.dateOnly(start!))) {
      setState(() => error = '截止日期不能早于生效日期');
      return;
    }
    if (kind == 'usage_quota' && unit.isEmpty) {
      setState(() => error = '请选择实际扣减单位');
      return;
    }
    if (kind == 'credit' &&
        base.text.isNotEmpty &&
        double.parse(base.text) < double.parse(current.text) &&
        (base.text != widget.initial?.baseline ||
            current.text != widget.initial?.current)) {
      setState(() => error = '当前可用额度不能超过总授信');
      return;
    }
    final old = type == widget.initial?.type ? widget.initial : null;
    final state = old?.state == 'permanent' ? null : old?.state;
    Navigator.pop(
      context,
      ItemInput(
        type: type,
        unit: unit,
        name: name.text.trim(),
        current: current.text.trim(),
        baseline: base.text.trim(),
        start: start,
        end: expiry,
        inherit: mode == 'parent',
        state: mode == 'forever' ? 'permanent' : state,
        billingDay: int.tryParse(bill.text),
        dueDay: int.tryParse(due.text),
        cycle: cycle == 'none' && old?.cycle != 'none' ? null : cycle,
        autoRenew: auto,
      ),
    );
  }

  Widget quantity(bool primary) {
    final labels = itemFields(type);
    return TextFormField(
      key: ValueKey(primary ? 'item-current' : 'item-baseline'),
      controller: primary ? current : base,
      readOnly: primary && copy,
      keyboardType: const TextInputType.numberWithOptions(
        decimal: true,
        signed: true,
      ),
      decoration: InputDecoration(
        labelText: primary ? labels.current : '${labels.reference}（选填）',
        suffixText: unit,
        errorMaxLines: 3,
      ),
      onChanged: primary
          ? null
          : (s) {
              if (copy) current.text = s;
            },
      validator: (s) {
        if (widget.locked &&
            !primary &&
            widget.initial?.baseline.isNotEmpty == true &&
            (s ?? '').trim().isEmpty) {
          return '原基准不可清空，请核实';
        }
        if (widget.locked &&
            s != null &&
            s.isNotEmpty &&
            s ==
                (primary
                    ? widget.initial?.current
                    : widget.initial?.baseline) &&
            double.tryParse(s)?.isFinite == true) {
          return null;
        }
        return itemQuantityError(type, s ?? '', current: primary);
      },
    );
  }

  Widget day(TextEditingController c, String label) => TextFormField(
    controller: c,
    keyboardType: TextInputType.number,
    decoration: InputDecoration(
      labelText: label,
      hintText: '1 – 31',
      suffixText: '日',
    ),
    validator: (s) =>
        s == null ||
            s.isEmpty ||
            RegExp(r'^(?:[1-9]|[12][0-9]|3[01])$').hasMatch(s)
        ? null
        : '请输入 1 到 31',
  );
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final heading = Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold);
    final types = widget.locked
        ? kItemTypes.where((t) => t.id == kind).toList()
        : kItemTypes;
    final title = itemTypeLabel(type) ?? type;
    const gap = SizedBox(height: 16);
    final oldState = widget.initial?.state;
    return EquitySheet(
      title: widget.initial == null ? '添加条目' : '编辑条目',
      action: widget.initial == null ? '添加条目' : '保存条目',
      save: submit,
      child: EquityColumns(
        preview: [
          ListenableBuilder(
            listenable: Listenable.merge([current, base, name]),
            builder: (context, _) {
              final deadline = mode == 'parent'
                  ? widget.parentEnd
                  : mode == 'fixed'
                  ? end
                  : null;
              return EquitySummary(
                caption: '${widget.title} · $title',
                title: name.text.trim().isEmpty ? title : name.text.trim(),
                note: service ? '服务期限' : itemFields(type).current,
                value: service
                    ? (deadline == null
                          ? (mode == 'forever' ? '永久有效' : '未设置')
                          : DateFormat('yyyy-MM-dd').format(deadline))
                    : current.text.trim().isEmpty
                    ? '待填写'
                    : '${current.text} $unit',
              );
            },
          ),
          ListenableBuilder(
            listenable: base,
            builder: (context, _) => EquityReview('录入核对', [
              if (!service) ('单位', unit.isEmpty ? '待选择' : unit),
              if (!service)
                (
                  itemFields(type).reference,
                  base.text.isEmpty ? '未填' : base.text,
                ),
              (
                '期限',
                switch (mode) {
                  'parent' => '跟随权益',
                  'fixed' => '独立截止',
                  'forever' => '永久有效',
                  _ => '未设置',
                },
              ),
              if (service) ('服务周期', itemRenewalCycles[cycle] ?? cycle),
            ]),
          ),
        ],
        right: const [],
        left: [
          EquityPanel([
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: ItemBadge(type),
              title: Text(widget.title),
              subtitle: Text(widget.subtitle),
            ),
          ]),
          EquityPanel([
            Text('条目类型', style: heading),
            gap,
            LayoutBuilder(
              builder: (ctx, c) {
                final columns = MediaQuery.textScalerOf(context).scale(16) > 19
                    ? 1
                    : c.maxWidth >= 480
                    ? 3
                    : c.maxWidth >= 250
                    ? 2
                    : 1;
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final t in types)
                      SizedBox(
                        width: (c.maxWidth - 8 * (columns - 1)) / columns,
                        child: OutlinedButton(
                          key: ValueKey('kind-${t.id}'),
                          onPressed: () => choose(t.id),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(11),
                            ),
                            side: BorderSide(
                              color: kind == t.id
                                  ? colors.primary
                                  : colors.outlineVariant,
                            ),
                            backgroundColor: kind == t.id
                                ? colors.primary.withValues(alpha: .08)
                                : null,
                            foregroundColor: kind == t.id
                                ? colors.primary
                                : colors.onSurface,
                          ),
                          child: Row(
                            children: [
                              Icon(itemIcon(t.id), size: 17),
                              const SizedBox(width: 6),
                              Expanded(child: Text(t.label)),
                              if (kind == t.id)
                                const Icon(Icons.check_circle, size: 16),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            if (widget.locked) ...[gap, const Text('已有条目保留原计量方式。改用其他单位请另加条目。')],
          ]),
          EquityPanel([
            Text('$title信息', style: heading),
            gap,
            Form(
              key: form,
              child: Column(
                key: ValueKey(kind),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextFormField(
                    controller: name,
                    decoration: InputDecoration(
                      labelText: '条目名称',
                      suffixIcon: names.isEmpty
                          ? null
                          : PopupMenuButton<String>(
                              tooltip: '常用名称',
                              onSelected: (s) => name.text = s,
                              itemBuilder: (_) => [
                                for (final s in names)
                                  PopupMenuItem(value: s, child: Text(s)),
                              ],
                              icon: const Icon(Icons.expand_more),
                            ),
                    ),
                    validator: (v) =>
                        v == null || v.trim().isEmpty ? '请输入名称' : null,
                  ),
                  if (kind == 'usage_quota') ...[
                    gap,
                    DropdownButtonFormField<String>(
                      initialValue: quotaUnits.contains(unit) ? unit : null,
                      decoration: const InputDecoration(labelText: '计量单位'),
                      items: [
                        for (final u in quotaUnits)
                          DropdownMenuItem(value: u, child: Text(u)),
                      ],
                      onChanged: widget.locked
                          ? null
                          : (s) => setState(() {
                              if (unit.isNotEmpty && unit != s) {
                                current.clear();
                                base.clear();
                                copy = false;
                              }
                              unit = s!;
                            }),
                      validator: (v) => v == null ? '请选择实际扣减单位' : null,
                    ),
                  ],
                  if (!service) ...[
                    gap,
                    FieldPair(quantity(true), quantity(false)),
                    if (!financial)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: copy,
                        title: const Text('尚未使用，当前值同起始值'),
                        onChanged: (v) => setState(() {
                          copy = v!;
                          if (copy) current.text = base.text;
                        }),
                      ),
                    if (financial) ...[
                      gap,
                      if (kind == 'credit')
                        FieldPair(day(bill, '每月账单日'), day(due, '每月还款日'))
                      else
                        day(due, '每月还款日'),
                    ],
                  ],
                  gap,
                  DropdownButtonFormField<String>(
                    initialValue: mode,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '期限方式'),
                    items: [
                      if (kind != 'debt' &&
                          (widget.parentEnd != null ||
                              (widget.initial?.inherit == true &&
                                  type == widget.initial?.type)))
                        const DropdownMenuItem(
                          value: 'parent',
                          child: Text('跟随权益有效期'),
                        ),
                      DropdownMenuItem(
                        value: 'fixed',
                        child: Text(kind == 'debt' ? '指定还款期限' : '独立截止日期'),
                      ),
                      if ((oldState == null && !financial) ||
                          oldState == 'permanent')
                        const DropdownMenuItem(
                          value: 'forever',
                          child: Text('永久有效'),
                        ),
                      const DropdownMenuItem(
                        value: 'unknown',
                        child: Text('暂不清楚'),
                      ),
                    ],
                    onChanged: (v) => setState(() => mode = v!),
                  ),
                  gap,
                  dateField(true),
                  if (mode == 'fixed') ...[gap, dateField(false)],
                  if (service) ...[
                    gap,
                    DropdownButtonFormField<String>(
                      initialValue: cycle,
                      decoration: const InputDecoration(labelText: '续费周期'),
                      items: [
                        if (!itemRenewalCycles.containsKey(cycle))
                          DropdownMenuItem(
                            value: cycle,
                            child: Text('原周期 · $cycle'),
                          ),
                        for (final e in itemRenewalCycles.entries)
                          DropdownMenuItem(value: e.key, child: Text(e.value)),
                      ],
                      onChanged: (v) => setState(() {
                        cycle = v!;
                        if (v == 'none') auto = false;
                      }),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('自动续费'),
                      value: auto,
                      onChanged: (v) => setState(() => auto = v),
                    ),
                  ],
                  gap,
                  Text(
                    service
                        ? '仅记录服务期限与续费安排。'
                        : kind == 'usage_quota'
                        ? '按实际可用量登记整数。独立到期的额度请分条记录。'
                        : '只知道${itemFields(type).current}时，${itemFields(type).reference}可留空。',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                  if (error != null)
                    Text(error!, style: TextStyle(color: colors.error)),
                ],
              ),
            ),
          ]),
        ],
      ),
    );
  }
}
