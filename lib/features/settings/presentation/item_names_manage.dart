import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/constants/item_types.dart';
import '../../../services/equity_catalog_service.dart';
import '../../../services/session_notification_action.dart';

/// 名称建议按账户隔离。更改建议不重命名已登记的实际条目。
class ItemNamesManagePage extends ConsumerStatefulWidget {
  const ItemNamesManagePage({super.key, this.embedded = false});
  final bool embedded;
  @override
  ConsumerState<ItemNamesManagePage> createState() =>
      _ItemNamesManagePageState();
}

class _ItemNamesManagePageState extends ConsumerState<ItemNamesManagePage> {
  Map<String, List<String>>? _custom;
  bool _failed = false;
  bool _saving = false;
  int _request = 0;
  final _changes = SessionNotificationAction.generationChanges;

  @override
  void initState() {
    super.initState();
    _load();
    _changes.addListener(_load);
  }

  @override
  void dispose() {
    _changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final token = ++_request;
    setState(() {
      _custom = null;
      _failed = false;
      _saving = false;
    });
    try {
      final values = await ref
          .read(catalogServiceProvider)
          .allCustomItemNames();
      if (mounted && _request == token) setState(() => _custom = values);
    } catch (_) {
      if (mounted && _request == token) setState(() => _failed = true);
    }
  }

  Future<void> _change(ItemTypeDef type, {String? remove}) async {
    if (_saving || _custom == null) return;
    final token = _request;
    final catalog = ref.read(catalogServiceProvider);
    setState(() => _saving = true);
    try {
      if (remove == null) {
        var draft = '';
        final name = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('新增条目名称（${type.label}）'),
            content: TextField(
              autofocus: true,
              decoration: const InputDecoration(labelText: '条目名称'),
              onChanged: (value) => draft = value,
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, draft.trim()),
                child: const Text('添加'),
              ),
            ],
          ),
        );
        if (!mounted || token != _request || name == null || name.isEmpty) {
          return;
        }
        if (EquityCatalogService.isBuiltInName(type.id, name) ||
            (_custom?[type.id]?.contains(name) ?? false)) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('此类型已有该名称')));
          return;
        }
        await catalog.addCustomItemName(type.id, name);
      } else {
        await catalog.removeCustomItemName(type.id, remove);
      }
      if (mounted && token == _request) await _load();
    } catch (_) {
      if (mounted && token == _request) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('条目名称未能保存，请重试')));
        await _load();
      }
    } finally {
      if (mounted && token == _request) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = Theme.of(context).colorScheme;
    final names = _custom;
    return Scaffold(
      appBar: AppBar(
        title: const Text('条目名称'),
        automaticallyImplyLeading: !widget.embedded,
      ),
      body: names == null
          ? Center(
              child: _failed
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('无法读取条目名称，已保留原有内容'),
                        TextButton(onPressed: _load, child: const Text('重新读取')),
                      ],
                    )
                  : const CircularProgressIndicator(),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('自定义名称仅供当前账户选用。移除建议不会更改已登记的权益。'),
                const SizedBox(height: 12),
                for (final type in kItemTypes)
                  Card(
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 4, 8, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  type.label,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleMedium,
                                ),
                              ),
                              IconButton(
                                onPressed: _saving ? null : () => _change(type),
                                icon: const Icon(Icons.add),
                                tooltip: '添加${type.label}名称',
                              ),
                            ],
                          ),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final label
                                  in EquityCatalogService.defaultItemNames[type
                                          .id] ??
                                      const <String>[])
                                if (!(names[type.id]?.contains(label) ?? false))
                                  Chip(
                                    label: Text(
                                      label,
                                      style: Theme.of(context)
                                          .textTheme
                                          .bodyMedium
                                          ?.copyWith(color: palette.onSurface),
                                    ),
                                    side: BorderSide.none,
                                    backgroundColor:
                                        palette.surfaceContainerHighest,
                                  ),
                              for (final label
                                  in names[type.id] ?? const <String>[])
                                InputChip(
                                  label: Text(
                                    label,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(color: palette.onSurface),
                                  ),
                                  backgroundColor: palette.primaryContainer,
                                  onDeleted: _saving
                                      ? null
                                      : () => _change(type, remove: label),
                                  deleteButtonTooltipMessage: '移除名称建议',
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
