import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../services/session_notification_action.dart';

Future<bool?> showRecoveryCodeDialog(BuildContext context, String code) async {
  if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) {
    return null;
  }
  final generation = SessionNotificationAction.generationChanges.value;
  Route<dynamic>? dialogRoute;
  NavigatorState? navigator;
  void expire() {
    if (SessionNotificationAction.generationChanges.value != generation &&
        dialogRoute?.isActive == true) {
      navigator?.removeRoute(dialogRoute!);
    }
  }

  SessionNotificationAction.generationChanges.addListener(expire);
  try {
    return await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        dialogRoute = ModalRoute.of(ctx);
        navigator = Navigator.of(ctx);
        return PopScope(
          canPop: false,
          child: AlertDialog(
            title: const Text('请保存你的恢复码'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '忘记密码时需要用恢复码验证身份。此码只显示一次，请截图或抄写保存。',
                  style: TextStyle(fontSize: 13),
                ),
                const SizedBox(height: 16),
                Text(
                  code,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 3,
                  ),
                ),
                const SizedBox(height: 8),
                TextButton.icon(
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('复制恢复码'),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(
                        ctx,
                      ).showSnackBar(const SnackBar(content: Text('恢复码已复制')));
                    }
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () {
                  if (ctx.mounted &&
                      dialogRoute?.isActive == true &&
                      SessionNotificationAction.generationChanges.value ==
                          generation) {
                    Navigator.pop(ctx, true);
                  }
                },
                child: const Text('我已保存'),
              ),
            ],
          ),
        );
      },
    );
  } finally {
    SessionNotificationAction.generationChanges.removeListener(expire);
  }
}
