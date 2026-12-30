/// 主密码闸门：未设置时引导设置，已设置时要求解锁。
library;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../core/security/vault_service.dart';
import '../../../database/app_database.dart' show CommitAdmissionGuard;
import '../../../services/session_notification_action.dart';

/// Dialog routes may outlive the widget that opened them. Remove their
/// sensitive content as soon as that session is no longer current.
Future<T?> showVaultSessionDialog<T>(
  BuildContext context, {
  required int generation,
  required WidgetBuilder builder,
  VoidCallback? onExpired,
  ValueListenable<int>? lockChanges,
  int? lockGeneration,
}) {
  final changes = SessionNotificationAction.generationChanges;
  if (changes.value != generation ||
      (lockChanges != null && lockChanges.value != lockGeneration)) {
    return Future.value(null);
  }
  Widget expired(BuildContext ctx, String message) {
    onExpired?.call();
    return AlertDialog(
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  return showDialog<T>(
    context: context,
    builder: (ctx) => ValueListenableBuilder<int>(
      valueListenable: changes,
      builder: (ctx, current, _) {
        if (current != generation) return expired(ctx, '会话已失效，请重新操作');
        if (lockChanges == null) return builder(ctx);
        return ValueListenableBuilder<int>(
          valueListenable: lockChanges,
          builder: (ctx, lock, _) => lock == lockGeneration
              ? builder(ctx)
              : expired(ctx, '保险箱已锁定，请重新解锁'),
        );
      },
    ),
  );
}

/// 确保账号密码可用：默认用设备钥匙自动解锁，只有开了「每次查看都要密码」
/// 或设备钥匙不可用时才弹窗。用户取消或失败返回 false。
Future<bool> ensureVaultUnlocked(BuildContext context, WidgetRef ref) =>
    _unlockVault(context, ref.read(vaultServiceProvider));

Future<bool> _unlockVault(
  BuildContext context,
  VaultService vault, {
  bool requirePassword = false,
}) async {
  final epoch = SessionNotificationAction.commitEpoch;
  final generation = epoch.value;
  final lockGeneration = vault.lockGeneration;
  bool current() =>
      context.mounted &&
      epoch.value == generation &&
      vault.lockGeneration == lockGeneration;
  final configured = await vault.isConfigured();
  if (!current()) return false;
  if (!requirePassword && vault.isUnlocked && !vault.requirePassword) {
    return true;
  }
  if (!configured && !requirePassword) {
    // 首次使用：直接启用，不要求用户再想一个密码。
    try {
      await vault.setupWithDeviceKey();
      return current();
    } on Object catch (e) {
      if (context.mounted && current()) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('无法启用账号密码加密：$e')));
      }
      return false;
    }
  }
  if (!requirePassword && await vault.unlockWithDevice()) return current();
  if (!current() || !context.mounted) return false;

  var password = '';
  final entered = await showVaultSessionDialog<String>(
    context,
    generation: generation,
    lockChanges: vault.lockChanges,
    lockGeneration: lockGeneration,
    onExpired: () => password = '',
    builder: (ctx) => AlertDialog(
      title: const Text('解锁密码'),
      content: TextField(
        obscureText: true,
        autofocus: true,
        enableSuggestions: false,
        autocorrect: false,
        decoration: const InputDecoration(labelText: '主密码（至少 6 位）'),
        onChanged: (value) => password = value,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () {
            if (current()) Navigator.pop(ctx, password);
          },
          child: const Text('解锁'),
        ),
      ],
    ),
  );
  password = '';
  if (entered == null || !current()) return false;
  try {
    final ok = await vault.unlock(
      entered,
      sessionGuard: _vaultSettingsGuard(generation),
    );
    if (context.mounted && !ok && current()) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('主密码不对')));
    }
    return ok && current();
  } on Object catch (e) {
    if (context.mounted && current()) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    return false;
  }
}

CommitAdmissionGuard _vaultSettingsGuard(int generation) =>
    CommitAdmissionGuard(
      leases: [SessionNotificationAction.commitEpoch.capture(generation)],
      ranges: const [],
      invalidLease: const ExpiredBusinessIntent(),
      invalidTime: const ExpiredBusinessIntent(),
    );

/// 修改主密码：重新包裹数据密钥，凭据密文保持原样。
Future<void> showChangeMasterPasswordDialog(
  BuildContext context,
  WidgetRef ref,
) => _promptPasswordAction(context, ref, change: true);

Future<void> showVaultSettingsDialog(
  BuildContext context,
  WidgetRef ref,
) async {
  final epoch = SessionNotificationAction.commitEpoch;
  final generation = epoch.value;
  final vault = ref.read(vaultServiceProvider);
  final lockGeneration = vault.lockGeneration;
  final guard = _vaultSettingsGuard(generation);
  bool current() =>
      epoch.value == generation && vault.lockGeneration == lockGeneration;
  if (!await _unlockVault(context, vault) || !context.mounted || !current()) {
    return;
  }
  var hasPassword = await vault.hasPassword();
  if (!context.mounted || !current()) return;
  var busy = false;

  await showVaultSessionDialog<void>(
    context,
    generation: generation,
    lockChanges: vault.lockChanges,
    lockGeneration: lockGeneration,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: const Text('账号密码加密'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '密码和 API Key 由保险箱保护。默认使用本机设备钥匙解锁。',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: vault.requirePassword,
              title: const Text('每次查看都要密码', style: TextStyle(fontSize: 14)),
              subtitle: Text(
                hasPassword ? '打开后自动解锁失效' : '需要先设置加密密码',
                style: const TextStyle(fontSize: 12),
              ),
              onChanged: busy
                  ? null
                  : (value) async {
                      if (!current() || busy) return;
                      update(() => busy = true);
                      try {
                        if (value) {
                          if (hasPassword) {
                            if (!await _unlockVault(
                              ctx,
                              vault,
                              requirePassword: true,
                            )) {
                              return;
                            }
                          } else {
                            if (!await _promptPasswordAction(
                              ctx,
                              ref,
                              change: false,
                            )) {
                              return;
                            }
                            hasPassword = true;
                          }
                        }
                        if (!ctx.mounted || !current()) return;
                        await vault.setRequirePassword(
                          value,
                          sessionGuard: guard,
                        );
                      } on Object {
                        if (ctx.mounted && current()) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(content: Text('无法切换保险箱模式，请重新验证密码')),
                          );
                        }
                      } finally {
                        if (ctx.mounted && current()) {
                          update(() => busy = false);
                        }
                      }
                    },
            ),
            TextButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (!current()) return;
                      Navigator.pop(ctx);
                      await _promptPasswordAction(
                        context,
                        ref,
                        change: hasPassword,
                      );
                    },
              child: Text(hasPassword ? '修改加密密码' : '设置加密密码'),
            ),
          ],
        ),
        actions: [
          if (vault.isUnlocked)
            TextButton(
              onPressed: busy
                  ? null
                  : () {
                      if (!current()) return;
                      vault.lock();
                      Navigator.pop(ctx);
                    },
              child: const Text('立即锁定'),
            ),
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(ctx),
            child: const Text('完成'),
          ),
        ],
      ),
    ),
  );
}

Future<bool> _promptPasswordAction(
  BuildContext context,
  WidgetRef ref, {
  required bool change,
}) async {
  if (!context.mounted) return false;
  final epoch = SessionNotificationAction.commitEpoch;
  final generation = epoch.value;
  final lease = SessionNotificationAction.captureBusinessLease();
  final guard = _vaultSettingsGuard(generation);
  final vault = ref.read(vaultServiceProvider);
  final lockGeneration = vault.lockGeneration;
  final credentials = change ? ref.read(assetCredentialServiceProvider) : null;
  final messenger = ScaffoldMessenger.of(context);
  bool current() =>
      epoch.value == generation && vault.lockGeneration == lockGeneration;
  var oldPass = '', newPass = '', confirm = '';
  void clearDraft() {
    oldPass = '';
    newPass = '';
    confirm = '';
  }

  Widget input(
    String label,
    ValueChanged<String> update, {
    bool autofocus = false,
  }) => TextField(
    obscureText: true,
    autofocus: autofocus,
    autocorrect: false,
    enableSuggestions: false,
    decoration: InputDecoration(labelText: label),
    onChanged: update,
  );

  final confirmed = await showVaultSessionDialog<bool>(
    context,
    generation: generation,
    lockChanges: vault.lockChanges,
    lockGeneration: lockGeneration,
    onExpired: clearDraft,
    builder: (ctx) => AlertDialog(
      title: Text(change ? '修改主密码' : '设置加密密码'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (change)
              input('原主密码', (value) => oldPass = value, autofocus: true),
            input(
              change ? '新主密码（至少 6 位）' : '加密密码（至少 6 位）',
              (value) => newPass = value,
              autofocus: !change,
            ),
            input('再输一次', (value) => confirm = value),
            const SizedBox(height: 8),
            const Text('已保存的凭据继续使用原数据密钥。'),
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
          child: const Text('确定'),
        ),
      ],
    ),
  );
  if (!context.mounted || confirmed != true || !current()) {
    clearDraft();
    return false;
  }
  if (newPass.length < 6) {
    clearDraft();
    messenger.showSnackBar(const SnackBar(content: Text('加密密码至少 6 位')));
    return false;
  }
  if (newPass != confirm) {
    clearDraft();
    messenger.showSnackBar(const SnackBar(content: Text('两次输入不一致')));
    return false;
  }
  try {
    if (!change) {
      await vault.setPasswordForExisting(newPass, sessionGuard: guard);
      if (current() && messenger.mounted) {
        messenger.showSnackBar(const SnackBar(content: Text('加密密码已设置')));
      }
      return current();
    }
    final done = await credentials!.rotateMasterPassword(
      oldPass,
      newPass,
      sessionLease: lease,
    );
    if (current() && messenger.mounted) {
      messenger.showSnackBar(
        SnackBar(content: Text(done ? '主密码已修改' : '原主密码不对')),
      );
    }
    return done && current();
  } on Object {
    if (current() && messenger.mounted) {
      messenger.showSnackBar(const SnackBar(content: Text('无法保存加密密码，请重试')));
    }
    return false;
  } finally {
    clearDraft();
  }
}
