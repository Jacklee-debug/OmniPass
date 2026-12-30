import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../core/constants/catalog_constants.dart';
import '../../../core/feedback/catalog_feedback_ui.dart';

/// 商户类型清单（54 项，锁死，只读）。
///
/// 用户不可新建、不可删除；选不到时选「其他」，并通过邮件反馈缺项。
/// 清单随版本发布，默认场景只用于把通用形态的权益归到某个场景。
class MerchantCategoryManagePage extends StatelessWidget {
  const MerchantCategoryManagePage({super.key});

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<CatalogMerchantType>>{};
    for (final type in catalogMerchantTypes) {
      groups.putIfAbsent(type.group, () => []).add(type);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('商户类型')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFF3F4F6),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '共 ${catalogMerchantTypes.length} 项，随版本统一更新（清单版本 $catalogVersion）。\n'
              '商户类型只描述「对方是什么机构」，与场景无关；'
              '同一个商户（如携程）的出差与家庭旅游权益各自带场景。',
              style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
            ),
          ),
          const SizedBox(height: 12),
          for (final entry in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 2),
              child: Text(
                '${entry.key}（${entry.value.length}）',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
            for (final type in entry.value)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(type.name),
                subtitle: Text(
                  '默认场景：${sceneNameById(type.defaultSceneId)}',
                ),
              ),
          ],
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => showCatalogFeedbackDialog(
                context,
                layer: '商户类型',
              ),
              child: const Text('没有合适的？告诉我们'),
            ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
