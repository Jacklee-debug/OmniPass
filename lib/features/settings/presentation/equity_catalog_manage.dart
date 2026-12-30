import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../core/constants/catalog_constants.dart';
import '../../../services/equity_catalog_service.dart';

/// 权益类型清单（42 项，锁死，只读）。
///
/// 用户不可新建、不可删除；选不到时用「其他」，并通过邮件反馈缺项。
/// 场景不再单独维护——它是权益类型的属性，由清单决定。
class EquityVarietyPage extends StatelessWidget {
  const EquityVarietyPage({super.key});

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<CatalogVariety>>{
      '通用形态（跨场景，共 5 项）': [
        for (final v in catalogVarieties)
          if (v.isGeneric) v,
      ],
      for (final scene in catalogScenes)
        if (catalogVarieties.any((v) => v.sceneId == scene.id))
          '${scene.emoji} ${scene.name}': [
            for (final v in catalogVarieties)
              if (v.sceneId == scene.id) v,
          ],
    };
    return Scaffold(
      appBar: AppBar(title: const Text('权益类型')),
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
              '共 ${catalogVarieties.length} 项，随版本统一更新（清单版本 $catalogVersion）。\n'
              '通用形态不绑场景，按商户自动归类；专属形态自带场景。\n'
              '没有合适的就选「其他」，它会正常进入统计。',
              style: const TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
            ),
          ),
          const SizedBox(height: 12),
          for (final entry in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 2),
              child: Text(
                '${entry.key}（${entry.value.length}）',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
            for (final v in entry.value)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  v.isGeneric ? Icons.widgets_outlined : Icons.label_outline,
                  size: 18,
                  color: AppTheme.textSecondary,
                ),
                title: Text(v.name),
                subtitle: Text(v.isGeneric ? '通用形态' : '专属形态'),
              ),
          ],
        ],
      ),
    );
  }
}

/// 条目类型（10 种）：只读字段规则。
class EquityTypeDocPage extends StatelessWidget {
  const EquityTypeDocPage({super.key});

  static const _rows = <(String, String, String, String)>[
    ('余额', '初始储值金额', '当前余额', '储值消费、余额递减'),
    ('次数', '总次数', '剩余次数', '限次使用（如 肺部 12 次）'),
    ('时长', '总时长', '剩余时长', '按小时计（如网课时长、云资源时长）'),
    ('张数', '总张数', '剩余张数', '按张计（如优惠券、门票、洗车券）'),
    ('积分', '初始积分（可空）', '当前积分', '累积/兑换，可分批到期'),
    ('里程', '初始里程（可空）', '当前里程', '累积/兑换，可分批到期'),
    ('服务权益', '（无数量）', '（无数量）', '无数量，仅有效期（视频会员、会籍、软件订阅）'),
    ('信用额度', '总信用额度', '可用额度', '授信、账单结算'),
    ('使用额度', '初始额度', '当前可用量', '按 Credits 或 Token 独立计量'),
    ('欠款', '原始欠款金额', '当前欠款', '还款递减（如 信用欠款）'),
  ];

  static List<String> _presetNamesOf(String label) {
    const ids = {
      '余额': 'balance',
      '次数': 'times',
      '时长': 'duration',
      '张数': 'ticket',
      '积分': 'points',
      '里程': 'mileage',
      '服务权益': 'service',
      '信用额度': 'credit',
      '欠款': 'debt',
      '使用额度': 'usage_quota',
    };
    return EquityCatalogService.defaultItemNames[ids[label]] ?? const [];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('条目类型')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _card('基础模型', [
            const Text('每个权益条目 = 基准 + 当前 + 有效期：'),
            const SizedBox(height: 6),
            const Text('· 初始总量：基准（初始储值 / 总次数 / 总额度 / 原始欠款）'),
            const Text('· 当前剩余：现在还剩多少（余额 / 剩余 / 可用 / 当前欠款）'),
            const Text('· 小字提示：已用 X = 初始总量 - 当前剩余'),
          ]),
          _card('九种条目类型（用户看到的是名称）', [
            const Text(
              '添加权益时只选「条目名称」，类型由名称带出；类型决定单位与计量方式。',
              style: TextStyle(fontSize: 12, color: Color(0xFF6B7280)),
            ),
            const SizedBox(height: 10),
            for (final (type, base, cur, note) in _rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      type,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '初始总量：$base ｜ 当前剩余：$cur',
                      style: const TextStyle(fontSize: 12),
                    ),
                    Text(
                      note,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF6B7280),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '常见名称：${_presetNamesOf(type).take(5).join(' · ')}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF9CA3AF),
                      ),
                    ),
                  ],
                ),
              ),
          ]),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _card(String title, List<Widget> children) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFFE5E7EB)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      ),
    );
  }
}
