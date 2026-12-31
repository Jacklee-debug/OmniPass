/// 分类建议只生成预览，不读取商户或权益资料。
library;

import '../constants/catalog_constants.dart';

/// 仅为维护者明确指定的公开联系方式。缺省时不显示邮箱入口。
const String projectFeedbackEmail = String.fromEnvironment(
  'OMNIPASS_CONTACT_EMAIL',
);

const feedbackIssues = 'GitHub 上 Jacklee-debug/OmniPass 仓库的 Issues';
const privateFeedbackNotice = '安全、隐私或数据丢失问题请按仓库 SECURITY.md 私下报告。';

String buildCatalogFeedbackText({
  required String layer,
  required String appVersion,
}) {
  return [
    '分类建议（OmniPass）',
    '',
    '层级：$layer',
    '清单版本：$catalogVersion',
    'App 版本：$appVersion',
    '',
    '建议添加的分类及用途（请使用虚构示例）：',
    '',
  ].join('\n');
}
