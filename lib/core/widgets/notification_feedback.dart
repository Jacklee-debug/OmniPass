import 'package:flutter/material.dart';
import '../../app/theme.dart';
import '../../services/notification_service.dart';
import '../../services/session_notification_action.dart';

/// Business writes have already succeeded; retry only notification work.
void showNotificationFeedback(
  ScaffoldMessengerState messenger, {
  required String savedMessage,
  required bool synced,
  required SessionNotificationAction action,
  bool clearing = false,
  String successSuffix = '',
  Color successColor = Colors.green,
}) {
  if (!messenger.mounted) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(
        synced
            ? '$savedMessage$successSuffix'
            : _failureMessage(savedMessage, clearing),
        style: synced
            ? null
            : const TextStyle(
                color: AppTheme.textPrimary,
                fontWeight: FontWeight.w500,
              ),
      ),
      backgroundColor: synced ? successColor : AppTheme.warningLight,
      duration: Duration(seconds: synced ? 4 : 10),
      action: synced || !action.canRetry
          ? null
          : SnackBarAction(
              label: clearing ? '重试清理' : '重试提醒',
              textColor: AppTheme.primaryDark,
              onPressed: () async {
                bool retried;
                try {
                  retried = await action.run();
                } on ExpiredNotificationAction {
                  if (!messenger.mounted) return;
                  messenger.hideCurrentSnackBar();
                  messenger.showSnackBar(
                    const SnackBar(content: Text('会话已变更，此重试已失效；请在当前账户重新操作')),
                  );
                  return;
                } catch (_) {
                  retried = false;
                }
                if (!messenger.mounted) return;
                showNotificationFeedback(
                  messenger,
                  savedMessage: retried
                      ? (clearing ? '通知已清理' : '提醒已更新')
                      : savedMessage,
                  synced: retried,
                  action: action,
                  clearing: clearing,
                );
              },
            ),
    ),
  );
}

/// 权限没开时说人话：这不是「提醒更新失败」，而是提醒根本发不出去。
void showNotificationPermissionHint(ScaffoldMessengerState messenger) {
  if (!messenger.mounted) return;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: const Text(
        '通知权限未开启，到期提醒不会响',
        style: TextStyle(
          color: AppTheme.textPrimary,
          fontWeight: FontWeight.w500,
        ),
      ),
      backgroundColor: AppTheme.warningLight,
      duration: const Duration(seconds: 10),
      action: SnackBarAction(
        label: '去开启',
        textColor: AppTheme.primaryDark,
        onPressed: () => NotificationService.requestPermissions(),
      ),
    ),
  );
}

/// Collection may fail too; notification failures must not undo saved business data.
Future<bool> attemptNotificationSync(Future<bool> Function() sync) async {
  try {
    return await sync();
  } catch (_) {
    return false;
  }
}

/// 失败文案：业务成功与通知失败不再拼成一句。savedMessage 为空时（如自动同步）
/// 只显示失败；非空时（用户操作）用「，但」明确「业务已成功，通知失败」。
String _failureMessage(String savedMessage, bool clearing) {
  final failure = clearing
      ? '通知清理失败，旧提醒可能仍在排程'
      : '提醒更新失败，旧提醒可能仍在排程或新提醒未完整设置';
  return savedMessage.isEmpty ? failure : '$savedMessage，但$failure';
}
