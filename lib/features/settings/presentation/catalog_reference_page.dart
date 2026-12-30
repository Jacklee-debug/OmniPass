/// 分类清单（只读参考）。
///
/// 商户类型 / 权益类型 / 条目类型都是随版本发布的锁定清单，用户不能增删；
/// 所以它不属于「设置」——放在账户页与设置中心同级的入口，点进来只是查阅。
library;

import 'package:flutter/material.dart';

import '../../../core/constants/catalog_constants.dart';
import '../../../core/constants/item_types.dart';
import '../../../core/feedback/catalog_feedback_ui.dart';

class CatalogReferencePage extends StatelessWidget {
  final bool embedded;
  const CatalogReferencePage({this.embedded = false, super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: !embedded,
          title: const Text('分类清单'),
          bottom: TabBar(
            isScrollable:
                MediaQuery.textScalerOf(context).scale(16) > 17 ||
                MediaQuery.sizeOf(context).width < 380,
            tabs: const [
              Tab(text: '商户类型'),
              Tab(text: '权益类型'),
              Tab(text: '条目类型'),
            ],
          ),
        ),
        body: const TabBarView(
          children: [_MerchantTypeTab(), _VarietyTab(), _ItemTypeTab()],
        ),
      ),
    );
  }
}

const _sectionTitleStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);

class _MerchantTypeTab extends StatelessWidget {
  const _MerchantTypeTab();

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<CatalogMerchantType>>{};
    for (final type in catalogMerchantTypes) {
      groups.putIfAbsent(type.group, () => []).add(type);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _VersionNote(
          text:
              '共 ${catalogMerchantTypes.length} 项 · 清单版本 $catalogVersion\n'
              '商户类型只描述「对方是什么机构」，与场景无关。',
        ),
        for (final entry in groups.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 4),
            child: Text(
              '${entry.key}（${entry.value.length}）',
              style: _sectionTitleStyle,
            ),
          ),
          for (final type in entry.value)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(type.name, style: const TextStyle(fontSize: 14)),
            ),
        ],
        const SizedBox(height: 12),
        _FeedbackButton(layer: '商户类型'),
      ],
    );
  }
}

class _VarietyTab extends StatelessWidget {
  const _VarietyTab();

  @override
  Widget build(BuildContext context) {
    final byScene = <String, List<String>>{};
    for (final variety in catalogVarieties) {
      final key = variety.sceneId == null
          ? '通用（跨场景）'
          : sceneNameById(variety.sceneId!);
      byScene.putIfAbsent(key, () => []).add(variety.name);
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _VersionNote(
          text:
              '共 ${catalogVarieties.length} 项 · 清单版本 $catalogVersion\n'
              '权益类型决定这条权益「是什么」，条目决定它「怎么计量」。',
        ),
        for (final entry in byScene.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 4),
            child: Text(
              '${entry.key}（${entry.value.length}）',
              style: _sectionTitleStyle,
            ),
          ),
          for (final name in entry.value)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Text(name, style: const TextStyle(fontSize: 14)),
            ),
        ],
        const SizedBox(height: 12),
        _FeedbackButton(layer: '权益类型'),
      ],
    );
  }
}

class _ItemTypeTab extends StatelessWidget {
  const _ItemTypeTab();

  static const _hint = {
    'balance': '初始储值 → 当前余额',
    'times': '总次数 → 剩余次数',
    'duration': '总时长 → 剩余时长',
    'ticket': '总张数 → 剩余张数',
    'points': '初始积分 → 当前积分',
    'mileage': '初始里程 → 当前里程',
    'service': '无数量，只看有效期',
    'credit': '总额度 → 可用额度',
    'debt': '原始欠款 → 当前欠款',
    'usage_quota': '初始额度 → 当前可用量',
  };

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        _VersionNote(
          text:
              '共 ${kItemTypes.length} 种 · 清单版本 $catalogVersion\n'
              '条目名称可以自定义；计量单位由类型固定，避免同一权益混用单位。',
        ),
        for (final type in kItemTypes)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 76,
                  child: Text(
                    type.label,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                SizedBox(
                  width: 46,
                  child: Text(type.unit, style: const TextStyle(fontSize: 13)),
                ),
                Expanded(
                  child: Text(
                    _hint[type.id] ?? '',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        _FeedbackButton(layer: '条目类型'),
      ],
    );
  }
}

class _VersionNote extends StatelessWidget {
  const _VersionNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(text, style: Theme.of(context).textTheme.bodySmall),
    );
  }
}

class _FeedbackButton extends StatelessWidget {
  const _FeedbackButton({required this.layer});

  final String layer;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: TextButton(
        onPressed: () => showCatalogFeedbackDialog(context, layer: layer),
        child: const Text('清单里没有合适的？告诉我们'),
      ),
    );
  }
}
