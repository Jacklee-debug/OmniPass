/// 权益详情「账号与访问」区块：账号、网址、IP、密码等。
///
/// 密码与 API Key 默认遮挡，由保险箱控制查看。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/billing/pro_ui.dart';
import '../../../app/providers.dart';
import '../../../app/theme.dart';
import '../../../database/app_database.dart';
import '../../../services/asset_credential_service.dart';
import '../../../services/session_notification_action.dart';
import 'vault_gate.dart';

class AssetCredentialSection extends ConsumerStatefulWidget {
  const AssetCredentialSection({super.key, required this.assetId});

  final int assetId;

  @override
  ConsumerState<AssetCredentialSection> createState() =>
      _AssetCredentialSectionState();
}

class _AssetCredentialSectionState
    extends ConsumerState<AssetCredentialSection> {
  List<AssetCredentialData> _rows = const [];
  bool _loading = false;
  bool _loaded = false;
  bool _loadFailed = false;
  final _sessionChanges = SessionNotificationAction.generationChanges;
  late final int _generation;
  bool get _current => mounted && _sessionChanges.value == _generation;

  @override
  void initState() {
    super.initState();
    _generation = _sessionChanges.value;
    _sessionChanges.addListener(_onSessionChanged);
  }

  void _onSessionChanged() => setState(() => _rows = const []);

  @override
  void dispose() {
    _sessionChanges.removeListener(_onSessionChanged);
    super.dispose();
  }

  /// 折叠时不查询数据库：详情页首屏不额外开查询，也避免会话切换时误触发。
  Future<void> _ensureLoaded() async {
    if (!_loaded) await _load();
  }

  Future<void> _load() async {
    if (!_current || _loading) return;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    try {
      final list = await ref
          .read(assetCredentialServiceProvider)
          .listFor(widget.assetId);
      if (_current) {
        setState(() {
          _rows = list;
          _loaded = true;
        });
      }
    } on Object {
      if (_current) {
        setState(() {
          _loadFailed = true;
          _loaded = false;
          _rows = const [];
        });
      }
    } finally {
      if (_current) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_current) return const SizedBox.shrink();
    // 免费版：入口可见但锁住，说明 Pro 能带来什么。
    if (!ref.watch(isProProvider)) {
      return const ProLockedCard(
        title: '账号密码',
        description:
            'Pro 一次性买断后可把账号、网址和密码存在本机加密库，'
            '和其它权益放在一起。',
      );
    }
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
            '账号与访问',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          subtitle: const Text(
            '账号、网址、IP、密码（加密保存）',
            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
          ),
          onExpansionChanged: (open) {
            if (open) _ensureLoaded();
          },
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          children: [
            Row(
              children: [
                const Spacer(),
                TextButton.icon(
                  onPressed: _loading ? null : _addDialog,
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('添加'),
                ),
              ],
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: LinearProgressIndicator(),
              )
            else if (_loadFailed)
              TextButton(onPressed: _load, child: const Text('凭据加载失败，点击重试'))
            else if (_loaded && _rows.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 6),
                child: Text(
                  '还没有记录。可添加登录账号、网址、IP 或密码，忘的时候在这里找。',
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              )
            else
              for (final row in _rows) _rowTile(row),
            const SizedBox(height: 4),
            const Text(
              '本机完整加密备份包含凭据；JSON 和 CSV 导出不包含凭据。',
              style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rowTile(AssetCredentialData row) {
    final secret = ref.read(assetCredentialServiceProvider).isProtected(row);
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      onTap: () => _editDialog(row),
      title: Text(
        row.label?.isNotEmpty == true
            ? '${credentialKindLabels[row.kind] ?? row.kind} · ${row.label}'
            : (credentialKindLabels[row.kind] ?? row.kind),
      ),
      subtitle: Text(
        secret ? '••••••••' : row.value,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (secret)
            IconButton(
              tooltip: '显示',
              icon: const Icon(Icons.visibility_outlined, size: 18),
              onPressed: () => _reveal(row),
            )
          else
            IconButton(
              tooltip: '复制',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () async {
                if (!_current) return;
                await Clipboard.setData(ClipboardData(text: row.value));
                _showMessage('已复制；用完请手动清空剪贴板');
              },
            ),
          IconButton(
            tooltip: '删除',
            icon: const Icon(Icons.delete_outline, size: 18),
            onPressed: () => _delete(row),
          ),
        ],
      ),
    );
  }

  Future<void> _delete(AssetCredentialData row) async {
    if (!_current) return;
    final lease = SessionNotificationAction.captureBusinessLease();
    try {
      await ref
          .read(assetCredentialServiceProvider)
          .delete(row.id, sessionLease: lease);
      await _load();
    } on Object {
      _showMessage('删除凭据失败，请重试');
    }
  }

  Future<void> _reveal(AssetCredentialData row) async {
    if (!_current) return;
    final lease = SessionNotificationAction.captureBusinessLease();
    try {
      if (!await ensureVaultUnlocked(context, ref) || !_current) return;
      final vault = ref.read(vaultServiceProvider);
      final lockGeneration = vault.lockGeneration;
      bool canShow() =>
          _current &&
          vault.lockGeneration == lockGeneration &&
          vault.isUnlocked;
      var value = await ref
          .read(assetCredentialServiceProvider)
          .reveal(row, sessionLease: lease);
      if (!mounted || !canShow()) return;
      await showVaultSessionDialog<void>(
        context,
        generation: _generation,
        lockChanges: vault.lockChanges,
        lockGeneration: lockGeneration,
        onExpired: () => value = '',
        builder: (ctx) => AlertDialog(
          title: Text(credentialKindLabels[row.kind] ?? row.kind),
          content: Text(value, style: const TextStyle(fontSize: 16)),
          actions: [
            TextButton(
              onPressed: () async {
                if (!canShow()) return;
                await Clipboard.setData(ClipboardData(text: value));
                if (!canShow() || !ctx.mounted) return;
                Navigator.pop(ctx);
                _showMessage('已复制；用完请手动清空剪贴板');
              },
              child: const Text('复制'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        ),
      );
    } on Object {
      _showMessage('无法查看凭据，请重新解锁后重试');
    }
  }

  Future<void> _editDialog(AssetCredentialData row) => _editCredential(row);
  Future<void> _addDialog() => _editCredential();

  Future<void> _editCredential([AssetCredentialData? row]) async {
    if (!_current) return;
    final lease = SessionNotificationAction.captureBusinessLease();
    final service = ref.read(assetCredentialServiceProvider);
    final vault = ref.read(vaultServiceProvider);
    final lockGeneration = vault.lockGeneration;
    bool current() => _current && vault.lockGeneration == lockGeneration;
    var kind = row?.kind ?? 'account';
    var label = row?.label ?? '';
    var value = '';
    final saved = await showVaultSessionDialog<bool>(
      context,
      generation: _generation,
      lockChanges: vault.lockChanges,
      lockGeneration: lockGeneration,
      onExpired: () {
        label = '';
        value = '';
      },
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final secret = row == null
              ? credentialKindRequiresVault(kind)
              : service.isProtected(row);
          return AlertDialog(
            title: Text(
              row == null
                  ? '添加账号信息'
                  : '编辑：${credentialKindLabels[row.kind] ?? row.kind}',
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (row == null) ...[
                    DropdownButtonFormField<String>(
                      initialValue: kind,
                      decoration: const InputDecoration(labelText: '类型'),
                      items: [
                        for (final k in credentialKinds)
                          DropdownMenuItem(
                            value: k,
                            child: Text(credentialKindLabels[k] ?? k),
                          ),
                      ],
                      onChanged: (next) {
                        if (next == null || next == kind) return;
                        update(() {
                          kind = next;
                          value = '';
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                  ],
                  TextFormField(
                    initialValue: label,
                    decoration: const InputDecoration(labelText: '说明（可选）'),
                    onChanged: (text) => label = text,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    key: ValueKey(kind),
                    obscureText: secret,
                    autocorrect: !secret,
                    enableSuggestions: !secret,
                    decoration: InputDecoration(
                      labelText: '内容',
                      hintText: row == null ? null : '留空则保持原内容',
                    ),
                    onChanged: (text) => value = text,
                  ),
                  if (row == null)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('密码和 API Key 由保险箱保护。'),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () {
                  if (current()) Navigator.pop(ctx, true);
                },
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (saved != true || !mounted || !current()) return;
    try {
      final secret = row == null
          ? credentialKindRequiresVault(kind)
          : service.isProtected(row);
      if (secret && value.trim().isNotEmpty) {
        if (!await ensureVaultUnlocked(context, ref) || !current()) return;
      }
      if (row == null) {
        await service.add(
          assetId: widget.assetId,
          kind: kind,
          label: label,
          value: value,
          sessionLease: lease,
        );
      } else if (value.trim().isEmpty) {
        await service.updateLabel(row.id, label, sessionLease: lease);
      } else {
        await service.updateValue(
          row.id,
          value: value,
          label: label,
          sessionLease: lease,
        );
      }
      await _load();
    } on Object {
      _showMessage('保存凭据失败，请核对内容或重新解锁');
    }
  }

  void _showMessage(String message) {
    if (!_current) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }
}
