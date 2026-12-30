import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/billing/pro_ui.dart';
import '../../../core/money/amount_format.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../app/theme.dart';
import '../../../core/money/currency_symbol.dart';
import '../../../core/constants/asset_categories.dart';
import '../../../core/constants/preferences_keys.dart';
import '../../../core/lifecycle/asset_lifecycle.dart';
import '../../../main.dart';
import '../../../services/asset_service.dart';
import '../../../services/session_notification_action.dart';

final chartTypeProvider = StateProvider<String>((ref) => 'bar');

String summaryKnownLabel(String known, int unconverted) {
  final parts = <String>[];
  if (known.isNotEmpty) parts.add('已知实付：$known');
  if (unconverted > 0) parts.add('另有 $unconverted 笔未折算');
  return parts.isEmpty ? '还没有记录过实付金额' : parts.join(' · ');
}

class StatisticsPage extends ConsumerStatefulWidget {
  const StatisticsPage({super.key});
  @override
  ConsumerState<StatisticsPage> createState() => _StatisticsPageState();
}

class _StatisticsPageState extends ConsumerState<StatisticsPage> {
  @override
  void initState() {
    super.initState();
    _loadChartType();
  }

  Future<void> _loadChartType() async {
    final prefs = await SharedPreferences.getInstance();
    final chartType =
        prefs.getString(PreferencesKeys.defaultChartType) ?? 'bar';
    if (mounted) ref.read(chartTypeProvider.notifier).state = chartType;
  }

  @override
  Widget build(BuildContext context) {
    final assetService = ref.watch(assetServiceProvider);
    // 免费版只给当月总览与分类分布；花销/浪费/剩余/时间线归 Pro。
    final isPro = ref.watch(isProProvider);
    return ValueListenableBuilder<int>(
      valueListenable: SessionNotificationAction.generationChanges,
      builder: (context, generation, _) => KeyedSubtree(
        key: ValueKey(generation),
        child: _buildPage(assetService, isPro: isPro),
      ),
    );
  }

  Widget _buildPage(AssetService assetService, {required bool isPro}) {
    return Scaffold(
      appBar: AppBar(title: const Text('数据统计')),
      body: FutureBuilder<Map<String, dynamic>>(
        future: assetService.getStatistics(),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return Center(child: Text('加载失败: ${snapshot.error}'));
          }

          final stats = snapshot.data ?? {};

          return RefreshIndicator(
            onRefresh: () async => setState(() {}),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                _buildOverview(stats),
                const SizedBox(height: 16),
                if (isPro) ...[
                  _buildPaidSummary(assetService),
                  const SizedBox(height: 16),
                  if ((stats['subscriptionList'] as List?)?.isNotEmpty ==
                      true) ...[
                    _buildSubscriptionEstimate(stats),
                    const SizedBox(height: 16),
                  ],
                  _buildWasteSummary(assetService),
                  const SizedBox(height: 16),
                  _buildRemainingRights(assetService),
                  const SizedBox(height: 16),
                  const SizedBox(height: 16),
                  _buildCategoryPieChart(stats),
                  const SizedBox(height: 16),
                  const SizedBox(height: 16),
                  _buildExpiryTimeline(stats),
                ] else ...[
                  _buildCategoryPieChart(stats),
                  const SizedBox(height: 16),
                  const ProLockedCard(
                    title: '更多统计',
                    description: 'Pro 解锁花销统计、浪费分析、剩余权益清单和到期时间线。',
                    icon: Icons.insights_outlined,
                  ),
                ],
                const SizedBox(height: 32),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSubscriptionEstimate(Map<String, dynamic> stats) {
    final unknown = stats['unknownSubscriptionAgreementCount'] as int;

    final byCurrency =
        stats['yearlyAgreementByCurrency'] as Map<String, BigInt>;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('订阅约定价估算', style: _statCardTitle),
            const SizedBox(height: 8),
            for (final entry in byCurrency.entries)
              Text(
                '${entry.key} 月均 ${formatAmount(entry.value.toDouble() / 1200)} · 年化 ${formatAmount(entry.value.toDouble() / 100)}',
                style: _statCaption,
              ),
            if (unknown > 0)
              Text('另有 $unknown 项订阅约定价或币种未确认', style: _statCaption),
          ],
        ),
      ),
    );
  }

  /// 契约九：实付与减值分开展示；金额未知与性质待确认各自计数，不并入合计。
  Widget _buildPaidSummary(AssetService assetService) {
    return FutureBuilder<PaidSummary>(
      future: assetService.getPaidSummary(),
      builder: (context, snapshot) {
        final summary = snapshot.data;
        if (summary == null) return const SizedBox.shrink();
        final total = summary.exactBaseTotalCents;
        final hasTotal = total > BigInt.zero;

        final known = summary.exactKnownByCurrency.entries
            .map((e) => '${e.key} ${formatBigCents(e.value, currency: e.key)}')
            .join(' · ');
        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppTheme.divider),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.payments_outlined,
                      size: 18,
                      color: AppTheme.primaryBlue,
                    ),
                    const SizedBox(width: 6),
                    const Text('花了多少钱', style: _statCardTitle),
                  ],
                ),
                const SizedBox(height: 10),
                // 主数字：折合人民币；币种明细降为次要信息。
                if (hasTotal)
                  Text(
                    formatBigCents(total, currency: 'CNY'),
                    style: _statBigValue.copyWith(
                      color: AppTheme.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                if (hasTotal || known.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  // 契约 9.8：只要有已知实付，就必须出现「已知实付：…」这条
                  Text(
                    summaryKnownLabel(known, summary.unconvertedCount),
                    style: _statCaption,
                  ),
                ] else
                  const Text('还没有记录过实付金额', style: _statCaption),
                if (summary.unknownCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '另有 ${summary.unknownCount} 笔确定支出金额未知',
                      style: _statCaption,
                    ),
                  ),
                if (summary.pendingCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '历史性质待确认 ${summary.pendingCount} 条',
                      style: _statCaption,
                    ),
                  ),
                if (summary.depletionYuan > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '权益减值（已用掉，不是花钱）：¥${formatAmount(summary.depletionYuan)}',
                      style: _statCaption,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// A-4：浪费分析——过期未用完的权益按实付/参考成本折算，按月聚合。
  /// 金额三态与实付口径一致：已知实付 / 参考估算（必须标注）/ 未知。
  Widget _buildWasteSummary(AssetService assetService) {
    return FutureBuilder<WasteSummary>(
      future: assetService.getWasteAnalysis(),
      builder: (context, snapshot) {
        final summary = snapshot.data;
        if (summary == null) return const SizedBox.shrink();

        String money(BigInt cents) => formatBigCents(cents, currency: 'CNY');

        final months = summary.monthsByDescending.take(3).toList();
        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppTheme.divider),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.hourglass_disabled_outlined,
                      size: 18,
                      color: AppTheme.primaryBlue,
                    ),
                    const SizedBox(width: 6),
                    const Text('浪费（过期未用完）', style: _statCardTitle),
                  ],
                ),
                const SizedBox(height: 10),
                if (summary.isEmpty)
                  const Text('暂无过期未用完的权益', style: _statCaption)
                else ...[
                  Text(
                    summary.knownCount > 0
                        ? '已知浪费：${money(summary.exactKnownCents)}'
                        : '已知浪费：暂无（缺支付证据）',
                    style: _statValue,
                  ),
                  if (summary.exactEstimatedCents > BigInt.zero)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '另有参考估算 ${money(summary.exactEstimatedCents)}（按参考成本折算，不是实付）',
                        style: _statCaption,
                      ),
                    ),
                  if (summary.unknownCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '另有 ${summary.unknownCount} 项金额未知',
                        style: _statCaption,
                      ),
                    ),
                  if (months.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    ...months.map(
                      (bucket) => Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '${bucket.month}  '
                          '${bucket.knownCount > 0 ? money(bucket.exactKnownCents) : '金额未知'}'
                          '${bucket.exactEstimatedCents > BigInt.zero ? ' + 估算 ${money(bucket.exactEstimatedCents)}' : ''}',
                          style: _statCaption,
                        ),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// A-5：剩余权益——按资产展开「还剩什么」，只列仍然可用的部分。
  Widget _buildRemainingRights(AssetService assetService) {
    return FutureBuilder<List<AssetRemainingRights>>(
      future: assetService.getRemainingRights(),
      builder: (context, snapshot) {
        final rights = snapshot.data;
        if (rights == null) return const SizedBox.shrink();

        String amount(double value) => formatAmount(value);
        String date(DateTime value) =>
            '${value.year}-${value.month.toString().padLeft(2, '0')}-'
            '${value.day.toString().padLeft(2, '0')}';

        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppTheme.divider),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Icon(
                        Icons.inventory_2_outlined,
                        size: 18,
                        color: AppTheme.primaryBlue,
                      ),
                      const SizedBox(width: 6),
                      const Text('剩余权益', style: _statCardTitle),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                if (rights.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text('暂无可展出的剩余权益', style: _statCaption),
                  )
                else
                  ...rights.map(
                    (right) => ExpansionTile(
                      tilePadding: const EdgeInsets.symmetric(horizontal: 16),
                      childrenPadding: const EdgeInsets.only(
                        left: 16,
                        right: 16,
                        bottom: 8,
                      ),
                      title: Text(
                        right.name,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      subtitle: Text(
                        '${right.lines.length} 项 · '
                        '${lifecycleLabel(right.lifecycle)}',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.lifecycleColor(right.lifecycle),
                        ),
                      ),
                      children: right.lines
                          .map(
                            (line) => Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      line.name,
                                      style: const TextStyle(fontSize: 14),
                                    ),
                                  ),
                                  Text(
                                    '剩余 ${amount(line.remaining)} ${line.unit}'
                                    '${line.expiresAt != null ? ' · 到期 ${date(line.expiresAt!)}' : ''}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: AppTheme.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ===== 总览卡片 =====
  Widget _buildOverview(Map<String, dynamic> stats) {
    final current =
        stats['currentByTypeAndUnit'] as Map<String, Map<String, double>>? ??
        {};
    final excluded = stats['excludedQuantityCount'] as int? ?? 0;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF6366F1), Color(0xFF8B5CF6)],
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _overviewItem('权益', '${stats['totalCount'] ?? 0}', '个'),
              _divider(),
              _overviewItem('即将到期', '${stats['expiringCount'] ?? 0}', '个'),
            ],
          ),
          if (excluded > 0)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '另有 $excluded 项历史数量超出范围，未计入汇总',
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          // 类型与单位均保留；信用可用额度、欠款不当作资产价值相加。
          if (current.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Wrap(
                spacing: 16,
                runSpacing: 4,
                children: [
                  for (final type in current.entries)
                    for (final unit in type.value.entries)
                      Text(
                        // 单位放后面：900.00 元，不要「元: 900.00」
                        '${_quantityTypeLabel(type.key)} · ${_formatAmount(unit.value)} ${unit.key}',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.9),
                          fontSize: 14,
                        ),
                      ),
                ],
              ),
            ),
          ],
          if (stats['expiredLossByUnit'] != null &&
              (stats['expiredLossByUnit'] as Map).isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '过期损失（未使用）: ${(stats['expiredLossByUnit'] as Map<String, double>).entries.map((e) => '${_formatAmount(e.value)} ${e.key}').join('、')}',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.9),
                  fontSize: 14,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _overviewItem(String label, String value, String unit) {
    return Column(
      children: [
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 26,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '$label($unit)',
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.8),
            fontSize: 12,
          ),
        ),
      ],
    );
  }

  Widget _divider() => Container(
    width: 1,
    height: 30,
    color: Colors.white.withValues(alpha: 0.3),
  );

  // ===== 订阅分析 =====
  // ===== 分类分布（饼图/条形图） =====
  Widget _buildCategoryPieChart(Map<String, dynamic> stats) {
    final catCount = stats['categoryCount'] as Map<String, int>? ?? {};
    final chartType = ref.watch(chartTypeProvider);

    const categoryColors = <String, Color>{
      'daily': Color(0xFFF59E0B),
      'travel': Color(0xFF3B82F6),
      'commute': Color(0xFF10B981),
      'telecom': Color(0xFF8B5CF6),
      'housing': Color(0xFFF97316),
      'media': Color(0xFFEC4899),
      'finance': Color(0xFFEF4444),
      'tools': Color(0xFF64748B),
      'gaming': Color(0xFF6366F1),
      'digital': Color(0xFF14B8A6),
      'benefits': Color(0xFFF59E0B),
      'other': Color(0xFF9CA3AF),
    };
    final categories = assetCategories
        .map(
          (category) => {
            'key': category.id,
            'name': '${category.icon}${category.name}',
            'color': categoryColors[category.id] ?? const Color(0xFF9CA3AF),
          },
        )
        .toList();

    final activeCategories = categories
        .where((c) => (catCount[c['key']] ?? 0) > 0)
        .toList();
    final total = catCount.values.fold<int>(0, (sum, c) => sum + c);

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Icon(
                  Icons.pie_chart_outline,
                  size: 18,
                  color: AppTheme.primaryBlue,
                ),
                const SizedBox(width: 6),
                const Text('分类分布', style: _statCardTitle),
                const Spacer(),
                Row(
                  children: [
                    _chartTypeButton('bar', '条形', chartType),
                    const SizedBox(width: 4),
                    _chartTypeButton('pie', '饼图', chartType),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (total == 0)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('暂无数据', style: _statCaption),
              )
            else if (chartType == 'pie')
              SizedBox(
                height: 200,
                child: PieChart(
                  PieChartData(
                    sections: activeCategories.map((c) {
                      final count = catCount[c['key']] ?? 0;
                      final percent = (count / total * 100);
                      return PieChartSectionData(
                        value: count.toDouble(),
                        title: '${percent.toStringAsFixed(0)}%',
                        color: c['color'] as Color,
                        radius: 60,
                        titleStyle: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      );
                    }).toList(),
                    sectionsSpace: 2,
                    centerSpaceRadius: 40,
                  ),
                ),
              )
            else
              ...activeCategories.map((c) {
                final count = catCount[c['key']] ?? 0;
                final percent = total > 0 ? count / total : 0.0;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 68,
                        child: Text(
                          c['name'] as String,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: percent,
                            backgroundColor: (c['color'] as Color).withValues(
                              alpha: 0.1,
                            ),
                            valueColor: AlwaysStoppedAnimation(
                              c['color'] as Color,
                            ),
                            minHeight: 16,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 30,
                        child: Text(
                          '$count',
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
            if (chartType == 'pie') ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 4,
                children: activeCategories
                    .map(
                      (c) => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: c['color'] as Color,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            c['name'] as String,
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    )
                    .toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _chartTypeButton(String type, String label, String current) {
    final isSelected = type == current;
    return GestureDetector(
      onTap: () => ref.read(chartTypeProvider.notifier).state = type,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected
              ? AppTheme.primaryBlue.withValues(alpha: 0.1)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isSelected ? AppTheme.primaryBlue : AppTheme.divider,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: isSelected ? AppTheme.primaryBlue : AppTheme.textSecondary,
          ),
        ),
      ),
    );
  }

  // ===== 平台TOP5 =====
  // ===== 到期时间线 =====
  Widget _buildExpiryTimeline(Map<String, dynamic> stats) {
    final expiryTimeline =
        stats['expiryTimeline'] as Map<String, dynamic>? ?? {};

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.timeline,
                  size: 18,
                  color: AppTheme.primaryBlue,
                ),
                const SizedBox(width: 6),
                const Text('到期时间线', style: _statCardTitle),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '未来各月到期权益数量',
              style: TextStyle(fontSize: 12, color: AppTheme.textTertiary),
            ),
            const SizedBox(height: 16),
            if (expiryTimeline.isEmpty)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('暂无到期数据', style: _statCaption),
                ),
              )
            else
              ...expiryTimeline.entries.map((entry) {
                final month = entry.key;
                final count = entry.value as int;
                final parts = month.split('-');
                final monthName = '${parts[0]}年${int.parse(parts[1])}月';

                // 根据数量确定颜色
                Color color;
                String urgency;
                if (count >= 5) {
                  color = Colors.red;
                  urgency = '集中到期';
                } else if (count >= 3) {
                  color = Colors.orange;
                  urgency = '较多到期';
                } else if (count >= 1) {
                  color = Colors.blue;
                  urgency = '正常';
                } else {
                  color = Colors.grey;
                  urgency = '';
                }

                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      // 左侧月份
                      SizedBox(
                        width: 90,
                        child: Text(
                          monthName,
                          style: const TextStyle(
                            fontWeight: FontWeight.w500,
                            fontSize: 14,
                          ),
                        ),
                      ),
                      // 中间进度条
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: count / 10, // 假设最多10个
                            backgroundColor: color.withValues(alpha: 0.1),
                            valueColor: AlwaysStoppedAnimation<Color>(color),
                            minHeight: 20,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      // 右侧数量和标签
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '$count个',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: color,
                              fontSize: 14,
                            ),
                          ),
                          if (urgency.isNotEmpty)
                            Text(
                              urgency,
                              style: TextStyle(
                                fontSize: 12,
                                color: color.withValues(alpha: 0.7),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }

  String _quantityTypeLabel(String type) => switch (type) {
    'balance' => '余额',
    'points' => '积分',
    'times' => '次数',
    'duration' => '时长',
    'ticket' => '张数',
    'credits' || 'credit' => '信用额度',
    'debt' => '欠款',
    _ => type,
  };

  // ===== 状态分布 =====
  String _formatAmount(double amount) {
    return formatCompactAmount(amount);
  }
}

// ===== 统计页排版 token（五个卡片共用，避免各写一套字号字号/字重）=====
// 卡片标题 15/w600；主数字 26/w700；次级数值 16/w600；
// 正文 13；说明 12（次要色）；极小标注 11（第三级色）。
const _statCardTitle = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
const _statBigValue = TextStyle(fontSize: 26, fontWeight: FontWeight.w700);
const _statValue = TextStyle(fontSize: 16, fontWeight: FontWeight.w600);
const _statCaption = TextStyle(fontSize: 12, color: AppTheme.textSecondary);
