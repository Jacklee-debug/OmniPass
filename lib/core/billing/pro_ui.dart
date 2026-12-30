import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// Pro 功能的统一提示：所有置灰入口都用这一处文案与样式，
/// 避免每个页面各写一套、口径不一致。
Future<void> showProRequiredDialog(
  BuildContext context, {
  required String feature,
  required String description,
}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('$feature是 Pro 功能'),
      content: Text(description),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}

/// 免费版看到的锁定卡片：可见、可点、说明清楚，不做「藏起来让用户找不到」。
class ProLockedCard extends StatelessWidget {
  const ProLockedCard({
    super.key,
    required this.title,
    required this.description,
    this.icon = Icons.lock_outline,
  });

  final String title;
  final String description;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: ListTile(
        leading: Icon(icon, color: AppTheme.textTertiary),
        title: Text(title, style: const TextStyle(fontSize: 15)),
        subtitle: Text(
          description,
          style: const TextStyle(fontSize: 12, color: AppTheme.textSecondary),
        ),
        trailing: const Icon(Icons.chevron_right, color: AppTheme.textTertiary),
        onTap: () => showProRequiredDialog(
          context,
          feature: title,
          description: description,
        ),
      ),
    );
  }
}
