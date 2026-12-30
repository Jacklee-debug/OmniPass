import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../app/providers.dart';
import '../../../database/app_database.dart' show User;
import '../../../services/session_notification_action.dart';

import '../../../services/account_identity.dart';
export '../../../services/account_identity.dart';

extension MaskedContact on User {
  String get maskedEmail {
    final parts = email.split('@');
    if (email.isEmpty) return '未填写';
    if (parts.length != 2 || parts.first.isEmpty) return '已隐藏';
    final name = parts.first.characters;
    return '${name.first}***${name.length > 2 ? name.last : ''}@${parts.last}';
  }
}

class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key, this.embedded = false});
  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(currentUserProvider);
    Widget field(IconData icon, String name, String value) =>
        ListTile(leading: Icon(icon), title: Text(name), subtitle: Text(value));
    return Scaffold(
      appBar: AppBar(
        title: const Text('个人资料'),
        automaticallyImplyLeading: false,
        leading: embedded
            ? null
            : BackButton(
                onPressed: () {
                  if (Navigator.of(context).canPop()) {
                    Navigator.of(context).pop();
                  } else {
                    context.go('/settings');
                  }
                },
              ),
      ),
      body: current.when(
        skipLoadingOnRefresh: false,
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: TextButton(
            onPressed: () => ref.invalidate(currentUserProvider),
            child: const Text('资料读取失败，点此重试'),
          ),
        ),
        data: (user) {
          if (user == null) return const Center(child: Text('未登录'));
          final wide =
              MediaQuery.textScalerOf(context).scale(16) < 20 && embedded;
          Widget info(IconData icon, String label, String value) {
            if (!wide) return field(icon, label, value);
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
              child: Row(
                children: [
                  Icon(icon),
                  const SizedBox(width: 12),
                  Text(label),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      value,
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text('个人资料仅保存在本机，不会自动同步到其他设备。'),
              const SizedBox(height: 14),
              Card(
                child: Column(
                  children: [
                    info(Icons.person_outline, '显示名称', user.accountLabel),
                    const Divider(height: 1),
                    info(Icons.alternate_email, '用户名', user.username),
                    const Divider(height: 1),
                    info(Icons.email_outlined, '联系邮箱', user.maskedEmail),
                    const Divider(height: 1),
                    info(
                      Icons.schedule,
                      '注册日期',
                      DateFormat('yyyy 年 M 月 d 日').format(user.createdAt),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.edit_outlined),
                      title: const Text('编辑个人资料'),
                      subtitle: const Text('显示名称、联系邮箱'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _openEditor(context, user),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.lock_outline),
                      title: const Text('修改登录密码'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => showPasswordEditor(context),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// 两个改密入口复用同一个受会话约束的表单。
Future<void> showPasswordEditor(BuildContext context) =>
    _openEditor(context, null);

Future<void> _openEditor(BuildContext context, User? user) async {
  final generation = SessionNotificationAction.commitEpoch.value;
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _AccountEditor(user: user, generation: generation),
  );
  if (saved == true && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(user == null ? '密码已修改' : '资料已更新')));
  }
}

class _AccountEditor extends ConsumerStatefulWidget {
  const _AccountEditor({required this.user, required this.generation});
  final User? user;
  final int generation;
  @override
  ConsumerState<_AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends ConsumerState<_AccountEditor> {
  final _form = GlobalKey<FormState>();
  late final _fields = List.generate(
    3,
    (i) =>
        TextEditingController(text: i == 0 ? widget.user?.displayName : null),
  );
  final _hidden = [true, true, true];
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    for (final controller in _fields) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final session = ref.read(sessionManagerProvider);
    final editing = widget.user;
    try {
      if (widget.generation != SessionNotificationAction.commitEpoch.value) {
        throw const ExpiredBusinessIntent();
      }
      if (editing == null) {
        await session.changePassword(
          currentPassword: _fields[0].text,
          newPassword: _fields[1].text,
        );
      } else {
        final mail = _fields[1].text.trim();
        await session.updateProfile(
          displayName: _fields[0].text.trim(),
          email: mail.isEmpty ? null : mail,
        );
        if (mounted) ref.invalidate(currentUserProvider);
      }
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is ExpiredBusinessIntent
              ? '登录状态已变更，请重新打开'
              : e.toString().contains('当前密码错误')
              ? '当前密码错误'
              : '保存失败，请检查输入后重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final password = widget.user == null;
    final labels = password ? ['当前密码', '新密码', '确认新密码'] : ['显示名称', '新邮箱（选填）'];
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(password ? '修改登录密码' : '编辑个人资料'),
        content: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < labels.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: TextFormField(
                    enabled: !_busy,
                    controller: _fields[i],
                    obscureText: password && _hidden[i],
                    autocorrect: !password,
                    enableSuggestions: !password,
                    keyboardType: !password && i == 1
                        ? TextInputType.emailAddress
                        : null,
                    textInputAction: i == labels.length - 1
                        ? TextInputAction.done
                        : TextInputAction.next,
                    onFieldSubmitted: i == labels.length - 1
                        ? (_) => _save()
                        : null,
                    decoration: InputDecoration(
                      labelText: labels[i],
                      helperText: !password && i == 1 ? '留空则保留当前邮箱' : null,
                      suffixIcon: password
                          ? IconButton(
                              tooltip: _hidden[i] ? '显示密码' : '隐藏密码',
                              onPressed: () =>
                                  setState(() => _hidden[i] = !_hidden[i]),
                              icon: Icon(
                                _hidden[i]
                                    ? Icons.visibility_off_outlined
                                    : Icons.visibility_outlined,
                              ),
                            )
                          : null,
                    ),
                    validator: (input) {
                      final v = input ?? '';
                      if (password) {
                        if (v.isEmpty) return '请填写${labels[i]}';
                        if (i == 1 && v.length < 6) return '新密码至少 6 个字符';
                        if (i == 2 && v != _fields[1].text) return '两次输入的密码不一致';
                      } else if (i == 0 && v.trim().isEmpty) {
                        return '请输入显示名称';
                      } else if (i == 1 &&
                          v.trim().isNotEmpty &&
                          !v.contains('@')) {
                        return '请输入有效邮箱';
                      }
                      return null;
                    },
                  ),
                ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: _busy ? null : _save,
            child: Text(_busy ? '保存中…' : '保存'),
          ),
        ],
      ),
    );
  }
}
