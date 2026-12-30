import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import '../../../services/asset_service.dart';
import '../../../services/session_notification_action.dart';
import '../../../database/app_database.dart';

/// Deliberately manual: a disagreement is evidence, never an inferred repair.
class PointsReconciliationPage extends StatefulWidget {
  final int assetId;
  final AssetService service;
  const PointsReconciliationPage({
    super.key,
    required this.assetId,
    required this.service,
  });
  @override
  State<PointsReconciliationPage> createState() =>
      _PointsReconciliationPageState();
}

class _PointsReconciliationPageState extends State<PointsReconciliationPage> {
  PointsReconciliationPreview? _preview;
  bool _loading = true, _saving = false;
  String? _message;
  final _current = <int, TextEditingController>{};
  final _baseline = <int, TextEditingController>{};
  final _confirmed = <int>{}, _baselineConfirmed = <int>{};
  String _operationId = const Uuid().v4();
  final _sessionChanges = SessionNotificationAction.generationChanges;
  late final int _generation;

  bool get _isCurrentSession =>
      SessionNotificationAction.commitEpoch.value == _generation;

  @override
  void initState() {
    super.initState();
    _generation = SessionNotificationAction.commitEpoch.value;
    _sessionChanges.addListener(_onSessionChanged);
    _load();
  }

  void _onSessionChanged() {
    setState(() {
      _preview = null;
      _message = null;
      _disposeDraft(afterFrame: true);
    });
  }

  void _disposeDraft({bool afterFrame = false}) {
    final controllers = [..._current.values, ..._baseline.values];
    _current.clear();
    _baseline.clear();
    _confirmed.clear();
    _baselineConfirmed.clear();
    void disposeControllers() {
      for (final controller in controllers) {
        controller.dispose();
      }
    }

    if (afterFrame && controllers.isNotEmpty) {
      // EditableText releases its listener when the old form leaves the tree.
      WidgetsBinding.instance.addPostFrameCallback((_) => disposeControllers());
    } else {
      disposeControllers();
    }
  }

  @override
  void dispose() {
    _sessionChanges.removeListener(_onSessionChanged);
    _disposeDraft();
    super.dispose();
  }

  Future<void> _load() async {
    if (!_isCurrentSession) return;
    setState(() {
      _loading = true;
      _message = null;
    });
    try {
      final p = await widget.service.previewPointsReconciliation(
        widget.assetId,
      );
      if (!mounted || !_isCurrentSession) return;
      _disposeDraft(afterFrame: true);
      _preview = p;
      _operationId = const Uuid().v4();
      for (final i in p?.items ?? <AssetItem>[]) {
        _current[i.id] = TextEditingController();
        _baseline[i.id] = TextEditingController();
      }
    } catch (_) {
      if (mounted && _isCurrentSession) _message = '读取失败，请重试；尚未写入';
    }
    if (mounted && _isCurrentSession) setState(() => _loading = false);
  }

  Future<void> _save() async {
    if (!_isCurrentSession) return;
    final p = _preview;
    if (p == null || _saving || _confirmed.isEmpty) {
      setState(() => _message = '请逐条输入并确认当前绝对值');
      return;
    }
    final changes = <PointsReconciliationChange>[];
    for (final id in _confirmed) {
      final current = double.tryParse(_current[id]!.text.trim());
      final confirmBaseline = _baselineConfirmed.contains(id);
      final text = _baseline[id]!.text.trim();
      final baseline = text.isEmpty ? null : double.tryParse(text);
      if (current == null ||
          !validReconciliationQuantity(current) ||
          (confirmBaseline &&
              (text.isNotEmpty &&
                  (baseline == null ||
                      !validReconciliationQuantity(baseline))))) {
        setState(
          () => _message = '请输入 0 到 $maxReconciliationQuantity 的数量。基准留空表示未记录',
        );
        return;
      }
      changes.add(
        PointsReconciliationChange(
          itemId: id,
          current: current,
          confirmBaseline: confirmBaseline,
          baseline: confirmBaseline ? baseline : null,
        ),
      );
    }
    final plan = PointsReconciliationPlan(
      operationId: _operationId,
      preview: p,
      changes: changes,
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => ValueListenableBuilder<int>(
        valueListenable: _sessionChanges,
        builder: (context, _, child) => _isCurrentSession
            ? child!
            : AlertDialog(
                content: const Text('会话已失效，请返回后重新打开对账'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('关闭'),
                  ),
                ],
              ),
        child: AlertDialog(
          title: const Text('确认采用绝对值'),
          content: Text(
            '不会自动恢复，也不是充值增量。仅修改已勾选条目的 current；baseline 仅在另行确认时修改。\n'
            '不修改日期、父余额、旧批次、扩展累计或旧流水。\n${changes.map((c) => '#${c.itemId}: current=${c.current}${c.confirmBaseline ? ', baseline=${c.baseline ?? "未记录"}' : ", baseline 保留"}').join('\n')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('明确确认保存'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || !_isCurrentSession || confirmed != true) return;
    setState(() => _saving = true);
    try {
      final status = await widget.service.applyPointsReconciliation(
        plan,
        confirmed: true,
      );
      if (!mounted || !_isCurrentSession) return;
      if (status == PointsReconciliationStatus.applied ||
          status == PointsReconciliationStatus.alreadyApplied) {
        Navigator.pop(context, true);
        return;
      }
      setState(
        () => _message = status == PointsReconciliationStatus.staleSnapshot
            ? '证据已变化（staleSnapshot），零写入；请重新读取后确认'
            : status == PointsReconciliationStatus.archiveTooLarge
            ? '历史档案超过迁移上限，本次对账未写入'
            : status == PointsReconciliationStatus.unsupportedTransaction
            ? '当前处于外层事务中，对账必须独立提交；已零写入，请退出事务后重试'
            : '请求已拒绝，零写入；会话或候选可能已变更，请重新读取',
      );
    } catch (_) {
      if (mounted && _isCurrentSession) {
        setState(() => _message = '保存失败，事务已回滚；可重试，不会重复消费操作');
      }
    } finally {
      if (mounted && _isCurrentSession) setState(() => _saving = false);
    }
  }

  List<Widget> _sourceComparison(PointsReconciliationPreview preview) {
    final evidence = jsonDecode(preview.evidenceJson) as Map<String, dynamic>;
    final parent = (evidence['parent'] as List).single as Map;
    final extensions = evidence['extensions'] as List;
    final batches = evidence['batches'] as List;
    final ledger = evidence['ledger'] as List;
    return [
      Text(
        '旧父余额：${parent['remaining_value']}；旧父总量：${parent['total_value']}（仅证据，不回填）',
      ),
      Text(
        '旧积分扩展累计：${extensions.isEmpty ? "无" : extensions.map((e) => "累计获得 ${e['total_earned']} / 消费 ${e['total_consumed']} / 过期 ${e['total_expired']}").join("；")}',
      ),
      Text(
        '旧批次：${batches.isEmpty ? "无" : batches.map((b) => "#${b['id']} 余额 ${b['remaining_amount']} / 原量 ${b['original_amount']} / 状态 ${b['status']} / 到期 ${b['expires_at'] ?? "无"}").join("；")}',
      ),
      Text(
        '历史流水：${ledger.isEmpty ? "无" : ledger.map((l) => "#${l['id']} 条目 ${l['item_id'] ?? "未挂接"} / ${l['tx_type']} / ${l['tx_direction']} ${l['tx_amount']} ${l['tx_unit']}").join("；")}',
      ),
      Text(
        '到期类别：${jsonEncode(evidence['expiry'])}（available=未过期，expired=已过期，undated=无期限；批次状态仍单独保留）',
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('历史积分显式对账')),
    body: !_isCurrentSession
        ? const Center(child: Text('会话已失效，请返回后重新打开对账'))
        : _loading
        ? const Center(child: CircularProgressIndicator())
        : ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                '历史来源无法确定；零值可能是主动清零。不会自动恢复，不推断历史版本或用户意图。无条目不会重建，最后条目已删不会复活父余额。',
              ),
              if (_message != null)
                Text(_message!, key: const ValueKey('reconciliation-message')),
              TextButton(
                onPressed: _saving ? null : _load,
                child: const Text('重新读取证据'),
              ),
              if (_preview == null)
                const Text('无可用证据或会话已失效')
              else ...[
                Text(
                  _preview!.isCandidate
                      ? '存在积分来源冲突，请自行核对'
                      : '不属于可确认候选；无条目或无来源冲突，不自动修复',
                ),
                ..._sourceComparison(_preview!),
                ExpansionTile(
                  title: const Text('完整来源快照（只读）'),
                  expandedAlignment: Alignment.centerLeft,
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(_preview!.evidenceJson),
                    Text('SHA-256: ${_preview!.digest}'),
                  ],
                ),
                for (final item in _preview!.items.where(
                  (i) => i.itemType == 'points',
                ))
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${item.name} #${item.id}: 当前 ${item.current} ${item.unit}；基准 ${item.baseline ?? "未记录"}；到期 ${item.expiresAt ?? "无"}',
                          ),
                          TextField(
                            key: ValueKey('current-${item.id}'),
                            controller: _current[item.id],
                            enabled: !_saving && _preview!.isCandidate,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: '拟采用 current 绝对值（必填）',
                            ),
                          ),
                          CheckboxListTile(
                            key: ValueKey('confirm-${item.id}'),
                            title: const Text('我确认此条 current 绝对值'),
                            value: _confirmed.contains(item.id),
                            onChanged: _saving || !_preview!.isCandidate
                                ? null
                                : (v) => setState(
                                    () => v == true
                                        ? _confirmed.add(item.id)
                                        : _confirmed.remove(item.id),
                                  ),
                          ),
                          CheckboxListTile(
                            key: ValueKey('baseline-confirm-${item.id}'),
                            title: const Text('另行明确确认 baseline（默认不改）'),
                            value: _baselineConfirmed.contains(item.id),
                            onChanged: _saving || !_preview!.isCandidate
                                ? null
                                : (v) => setState(
                                    () => v == true
                                        ? _baselineConfirmed.add(item.id)
                                        : _baselineConfirmed.remove(item.id),
                                  ),
                          ),
                          if (_baselineConfirmed.contains(item.id))
                            TextField(
                              key: ValueKey('baseline-${item.id}'),
                              controller: _baseline[item.id],
                              enabled: !_saving,
                              decoration: const InputDecoration(
                                labelText: 'baseline 绝对值（空表示未记录）',
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                FilledButton(
                  onPressed: _saving || !_preview!.isCandidate ? null : _save,
                  child: Text(_saving ? '保存中…' : '确认采用绝对值'),
                ),
                TextButton(
                  onPressed: _saving
                      ? null
                      : () => Navigator.pop(context, false),
                  child: const Text('取消'),
                ),
              ],
            ],
          ),
  );
}
