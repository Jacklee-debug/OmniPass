import '../../../services/notification_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:go_router/go_router.dart';
import '../../../app/theme.dart';
import '../../../core/constants/asset_categories.dart';
import '../../../services/asset_service.dart';
import '../../../main.dart';

/// 按提醒设置加载提醒中心数据（天数来自 ReminderService，不再硬编码）。
Future<List<dynamic>> _loadReminderData(WidgetRef ref) async {
  final days = await ref.read(reminderServiceProvider).getReminderDays();
  final assetService = ref.read(assetServiceProvider);
  return Future.wait([
    assetService.getExpiringAssets(days: days),
    assetService.getExpiredAssets(),
    assetService.getAllAssetsWithPlatform(),
  ]);
}

class NotificationPage extends ConsumerWidget {
  const NotificationPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(title: const Text('提醒中心')),
      body: FutureBuilder<List<dynamic>>(
        future: _loadReminderData(ref),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return const Center(child: Text('提醒读取失败，请返回后重试'));
          }
          if (!snapshot.hasData) {
            return const Center(child: Text('暂无提醒'));
          }

          final expiring = (snapshot.data![0] as List<AssetWithPlatform>);
          final expired = (snapshot.data![1] as List<AssetWithPlatform>);
          final allAssets = (snapshot.data![2] as List<AssetWithPlatform>);

          final now = DateTime.now();
          final sevenDaysAgo = now.subtract(const Duration(days: 7));
          final recentAdded = allAssets
              .where((a) => a.asset.createdAt.isAfter(sevenDaysAgo))
              .toList();
          final totalAlerts = expired.length + expiring.length;

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              // 摘要卡片
              _buildSummaryCard(totalAlerts, expired.length, expiring.length),
              const SizedBox(height: 20),

              // 已过期
              if (expired.isNotEmpty) ...[
                _sectionHeader('已过期', Icons.error_outline, Colors.red),
                const SizedBox(height: 8),
                ...expired.map(
                  (item) => _buildAlertItem(
                    context,
                    item,
                    AlertType.expired,
                    item.asset.effectiveUntil == null
                        ? '已手动标记过期'
                        : '已过期 ${_daysAgo(item.asset.effectiveUntil!)}天',
                  ),
                ),
                const SizedBox(height: 16),
              ],

              // 即将到期
              if (expiring.isNotEmpty) ...[
                _sectionHeader('即将到期', Icons.warning_amber, Colors.orange),
                const SizedBox(height: 8),
                ...expiring.map(
                  (item) => _buildAlertItem(
                    context,
                    item,
                    AlertType.expiring,
                    '还有 ${_daysUntil(item.asset.effectiveUntil!)}天到期',
                  ),
                ),
                const SizedBox(height: 16),
              ],

              // 最近新增
              if (recentAdded.isNotEmpty) ...[
                _sectionHeader('最近新增', Icons.fiber_new, Colors.green),
                const SizedBox(height: 8),
                ...recentAdded
                    .take(5)
                    .map(
                      (item) => _buildAlertItem(
                        context,
                        item,
                        AlertType.newAsset,
                        '${DateFormat('MM-dd').format(item.asset.createdAt)}添加',
                      ),
                    ),
                const SizedBox(height: 16),
              ],

              if (totalAlerts == 0) _buildEmptyState(),
              ValueListenableBuilder<int>(
                valueListenable: NotificationService.uncoveredReminderCount,
                builder: (_, count, _) => count == 0
                    ? const SizedBox.shrink()
                    : Text('系统提醒容量不足，另有 $count 项的部分提醒尚未排程，请在应用内查看。'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSummaryCard(int total, int expired, int expiring) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: total > 0
                ? [const Color(0xFFEF4444), const Color(0xFFF97316)]
                : [const Color(0xFF22C55E), const Color(0xFF10B981)],
          ),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          children: [
            Icon(
              total > 0
                  ? Icons.notifications_active
                  : Icons.check_circle_outline,
              color: Colors.white,
              size: 48,
            ),
            const SizedBox(height: 12),
            Text(
              total > 0 ? '有 $total 项需要关注' : '一切正常',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            if (total > 0) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (expired > 0) ...[
                    _summaryItem('$expired 已过期', Icons.error_outline),
                    const SizedBox(width: 16),
                  ],
                  if (expiring > 0)
                    _summaryItem('$expiring 即将到期', Icons.warning_amber),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _summaryItem(String text, IconData icon) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, color: Colors.white.withValues(alpha: 0.9), size: 16),
        const SizedBox(width: 4),
        Text(
          text,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.9),
            fontSize: 14,
          ),
        ),
      ],
    );
  }

  Widget _sectionHeader(String title, IconData icon, Color color) {
    return Row(
      children: [
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Text(
          title,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: color,
          ),
        ),
      ],
    );
  }

  Widget _buildAlertItem(
    BuildContext context,
    AssetWithPlatform item,
    AlertType type,
    String timeInfo,
  ) {
    final platform = item.merchant;
    final catInfo = _getCategoryInfo(item.asset.categoryId);

    Color bgColor;
    Color borderColor;
    IconData icon;

    switch (type) {
      case AlertType.expired:
        bgColor = Colors.red.withValues(alpha: 0.05);
        borderColor = Colors.red.withValues(alpha: 0.2);
        icon = Icons.error_outline;
        break;
      case AlertType.expiring:
        bgColor = Colors.orange.withValues(alpha: 0.05);
        borderColor = Colors.orange.withValues(alpha: 0.2);
        icon = Icons.warning_amber;
        break;
      case AlertType.newAsset:
        bgColor = Colors.green.withValues(alpha: 0.05);
        borderColor = Colors.green.withValues(alpha: 0.2);
        icon = Icons.fiber_new;
        break;
      case AlertType.updated:
        bgColor = Colors.blue.withValues(alpha: 0.05);
        borderColor = Colors.blue.withValues(alpha: 0.2);
        icon = Icons.update;
        break;
    }

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: borderColor),
      ),
      child: InkWell(
        onTap: () => context.push('/asset/${item.asset.id}'),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: bgColor,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Center(
                  child: Text(catInfo.$1, style: const TextStyle(fontSize: 20)),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      platform?.name ?? '未知平台',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      catInfo.$2,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Icon(
                    icon,
                    color: type == AlertType.expired
                        ? Colors.red
                        : type == AlertType.expiring
                        ? Colors.orange
                        : type == AlertType.newAsset
                        ? Colors.green
                        : Colors.blue,
                    size: 20,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    timeInfo,
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.textTertiary,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          children: [
            Icon(
              Icons.check_circle_outline,
              size: 64,
              color: Colors.green.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 16),
            const Text(
              '暂无需要关注的权益',
              style: TextStyle(fontSize: 16, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            Text(
              '所有权益状态正常',
              style: TextStyle(fontSize: 14, color: AppTheme.textTertiary),
            ),
          ],
        ),
      ),
    );
  }

  (String, String) _getCategoryInfo(String categoryId) {
    final canonicalId = canonicalAssetCategoryId(categoryId);
    final category = assetCategories.firstWhere(
      (item) => item.id == canonicalId,
      orElse: () => assetCategories.last,
    );
    return (category.icon, category.name);
  }

  int _daysUntil(DateTime date) {
    return date.difference(DateTime.now()).inDays;
  }

  int _daysAgo(DateTime date) {
    return DateTime.now().difference(date).inDays;
  }
}

enum AlertType { expired, expiring, newAsset, updated }
