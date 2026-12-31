import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../app_info.dart';
import 'catalog_feedback.dart';

/// 分类缺项反馈：给出反馈方式与可复制的正文，不联网、不发邮件。
Future<void> showCatalogFeedbackDialog(
  BuildContext context, {
  required String layer,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final text = buildCatalogFeedbackText(
    layer: layer,
    appVersion: kAppVersionWithBuild,
  );
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('分类建议'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              projectFeedbackEmail.isEmpty
                  ? '请先核对下方正文，复制后可到 $feedbackIssues 提交分类建议。'
                  : '请先核对下方正文，复制后可发至 $projectFeedbackEmail。',
              style: const TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFF3F4F6),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(
                text,
                style: const TextStyle(fontSize: 12, height: 1.5),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              '正文仅含分类层级和版本信息。请勿补充真实商户名、账号或凭据。\n'
              '$privateFeedbackNotice',
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: text));
            messenger.showSnackBar(
              const SnackBar(content: Text('正文已复制，请只使用虚构示例')),
            );
          },
          child: const Text('复制正文'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}
