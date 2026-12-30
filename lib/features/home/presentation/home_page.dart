import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../app/theme.dart';
import '../../../app/providers.dart';
import '../../../core/lifecycle/asset_lifecycle.dart';
import '../../../core/constants/asset_types.dart';
import '../../../core/constants/item_types.dart';
import '../../../core/utils/date_utils.dart';
import '../../../main.dart';
import '../../../services/asset_service.dart';
import '../../../database/app_database.dart';
import '../../../services/notification_service.dart';
import '../../../core/widgets/notification_feedback.dart';
import '../../../services/session_notification_action.dart';

typedef _AttentionData = ({
  List<AssetWithPlatform> expiring,
  List<AssetWithPlatform> expired,
  List<AssetWithPlatform> renewals,
  List<AssetWithPlatform> dormant,
  Map<int, AssetFactProjection> facts,
  List<({int assetId, String assetName, AssetItem item})> itemExpired,
  List<({int assetId, String assetName, AssetItem item})> itemExpiring,
});

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key, this.openAccount});
  final VoidCallback? openAccount;
  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  String? _statsCache;

  @override
  void initState() {
    super.initState();
    _checkAuth();
    _reclassifyLegacyAssetTypes();
    // 到期提醒：每次进入首页按当前设置重排（每日重排策略）。
    // 放到首帧之后再跑：initState 里会话/租约还在建立，过早同步会被判成
    // 「请求已过期」，于是每次冷启动都白弹一次「提醒更新失败」。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncReminders();
    });
    // 自动备份沿用首页进入时机。商户的一次性修正在数据库装配时执行。
    unawaited(ref.read(backupServiceProvider).maybeAutoBackup());
  }

  Future<void> _syncReminders() async {
    final service = ref.read(assetServiceProvider);
    final action = await NotificationService.captureActionFor(
      service,
      firstRetryDelay: const Duration(milliseconds: 800),
    );
    if (action.userId == null || !await action.isCurrent()) return;
    bool synced;
    try {
      synced = await action.run();
    } on ExpiredNotificationAction {
      return;
    }
    if (synced || !await action.isCurrent() || !mounted) return;
    unawaited(
      NotificationService.logSyncFailure(
        NotificationSyncFailure.homeAutoSyncFailed,
      ),
    );
    // 权限没开时，别再报「提醒更新失败」——用户要做的是去开权限。
    final allowed = await NotificationService.areNotificationsAllowed();
    if (!await action.isCurrent() || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (allowed == false) {
      showNotificationPermissionHint(messenger);
      return;
    }
    showNotificationFeedback(
      messenger,
      savedMessage: '',
      synced: false,
      action: action,
    );
  }

  Future<List<AssetWithPlatform>> _expiringWithinReminderDays() async {
    final days = await ref.read(reminderServiceProvider).getReminderDays();
    return ref.read(assetServiceProvider).getExpiringAssets(days: days);
  }

  /// Recheck the active account on entry, including after restoring an old DB.
  Future<void> _reclassifyLegacyAssetTypes() async {
    try {
      final changed = await ref
          .read(assetServiceProvider)
          .reclassifyLegacyAssetTypes();
      if (changed.isNotEmpty && mounted) setState(() {});
    } catch (_) {
      // Retry on a later entry if the account or database changed.
    }
  }

  Future<void> _checkAuth() async {
    final session = ref.read(sessionManagerProvider);
    final isLoggedIn = await session.isLoggedIn();
    if (!isLoggedIn && mounted) context.go('/login');
  }

  @override
  Widget build(BuildContext context) {
    final assetService = ref.watch(assetServiceProvider);
    return ValueListenableBuilder<int>(
      valueListenable: SessionNotificationAction.generationChanges,
      builder: (context, generation, _) => KeyedSubtree(
        key: ValueKey(generation),
        child: _buildPage(assetService),
      ),
    );
  }

  Widget _buildPage(AssetService assetService) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("OmniPass"),
        actions: [
          // 通知铃铛
          FutureBuilder<List<AssetWithPlatform>>(
            future: _expiringWithinReminderDays(),
            builder: (context, snapshot) {
              final count = snapshot.data?.length ?? 0;
              return Stack(
                children: [
                  IconButton(
                    tooltip: '通知',
                    icon: const Icon(Icons.notifications_outlined),
                    onPressed: () => context.push("/notifications"),
                  ),
                  if (count > 0)
                    Positioned(
                      right: 8,
                      top: 8,
                      // 角标只负责显示，点击数字也应落到下层的通知按钮。
                      child: IgnorePointer(
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: Colors.red,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 18,
                            minHeight: 18,
                          ),
                          child: Text(
                            "$count",
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.account_circle_outlined),
            tooltip: '我的账户',
            onPressed: widget.openAccount ?? () => context.go('/settings'),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => setState(() {}),
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // ===== 顶部：4个小统计卡片 =====
            _buildStatCards(assetService),
            const SizedBox(height: 20),

            // ===== 需关注 + 最近操作（横屏并排，竖屏上下） =====
            LayoutBuilder(
              builder: (context, constraints) {
                // 只有「手机横屏」这种矮而宽的窗口才并排；桌面窗口高，
                // 两列会让左右各空一大片，仍保持上下结构。
                final wide =
                    constraints.maxWidth >= 700 &&
                    MediaQuery.sizeOf(context).height < 560;
                final attention = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionHeader("需关注"),
                    const SizedBox(height: 10),
                    _buildAttentionSection(assetService),
                  ],
                );
                final recent = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionHeader("最近操作"),
                    const SizedBox(height: 10),
                    _buildRecentActivity(assetService),
                  ],
                );
                if (!wide) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [attention, const SizedBox(height: 20), recent],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: attention),
                    const SizedBox(width: 16),
                    Expanded(child: recent),
                  ],
                );
              },
            ),
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  /// 30.0 → 30；30.5 → 30.5（首页剩余量不显示无意义的小数点）。
  String _fmtNum(double value) =>
      value == value.roundToDouble() ? value.toStringAsFixed(0) : '$value';

  Widget _statCard(String label, String value, IconData icon, Color color) {
    // 横屏高度只有 ~360dp，卡片改横向（图标 | 数字+标签）能省一半高度，
    // 让「需关注 / 最近操作」不用滚动就能看到。
    final compact = MediaQuery.sizeOf(context).height < 520;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: color.withValues(alpha: 0.2)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: compact ? 10 : 16,
          horizontal: 12,
        ),
        child: compact
            ? Row(
                children: [
                  Icon(icon, color: color, size: 20),
                  const SizedBox(width: 10),
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        label,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ],
              )
            : Column(
                children: [
                  Icon(icon, color: color, size: 24),
                  const SizedBox(height: 8),
                  Text(
                    value,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.bold,
                      color: color,
                    ),
                  ),
                  const SizedBox(height: 4),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  // ===== 顶部统计卡片 =====
  Widget _buildStatCards(AssetService assetService) {
    return FutureBuilder<Map<String, dynamic>>(
      future: assetService.getStatistics().then((s) {
        if (_statsCache == null || _statsCache != s.toString()) {
          _statsCache = s.toString();
        }
        return s;
      }),
      builder: (context, snapshot) {
        final stats = snapshot.data ?? {};
        final totalCount = stats["totalCount"] ?? 0;
        final valueByUnit = stats["valueByUnit"] as Map<String, double>? ?? {};

        // 状态统计
        final expiredCount = stats["expiredCount"] ?? 0;
        final expiringCount = stats["expiringCount"] ?? 0;
        final normalCount =
            (totalCount as int) -
            (expiredCount as int) -
            (expiringCount as int);

        final cards = <Widget>[
          _statCard(
            '总数',
            '$totalCount',
            Icons.inventory_2_outlined,
            AppTheme.primaryBlue,
          ),
          _statCard('已过期', '$expiredCount', Icons.error_outline, Colors.red),
          _statCard(
            '即将到期',
            '$expiringCount',
            Icons.warning_amber,
            Colors.orange,
          ),
          _statCard(
            '正常',
            '$normalCount',
            Icons.check_circle_outline,
            Colors.green,
          ),
        ];

        return Column(
          children: [
            LayoutBuilder(
              builder: (context, constraints) {
                // 窄屏两行两列，宽屏一行四列：4 张卡挤在一行会把标签压断。
                if (constraints.maxWidth < 480) {
                  return Column(
                    children: [
                      Row(
                        children: [
                          Expanded(child: cards[0]),
                          const SizedBox(width: 8),
                          Expanded(child: cards[1]),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(child: cards[2]),
                          const SizedBox(width: 8),
                          Expanded(child: cards[3]),
                        ],
                      ),
                    ],
                  );
                }
                return Row(
                  children: [
                    for (var i = 0; i < cards.length; i++) ...[
                      if (i > 0) const SizedBox(width: 8),
                      Expanded(child: cards[i]),
                    ],
                  ],
                );
              },
            ),
            if (valueByUnit.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 12,
                children: valueByUnit.entries
                    .map(
                      (e) => Text(
                        '${e.value.toStringAsFixed(e.value == e.value.roundToDouble() ? 0 : 2)} ${e.key}',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppTheme.textSecondary,
                        ),
                      ),
                    )
                    .toList(),
              ),
            ],
          ],
        );
      },
    );
  }

  Future<List<AssetWithPlatform>> _dormantAssets(AssetService service) =>
      service.getDormantAssets();

  String _currentSummary(
    AssetFactProjection facts, {
    bool balanceOnly = false,
  }) {
    if (facts.items.isEmpty) {
      if (facts.asset.itemsAuthoritative) return '暂无条目';
      if (facts.asset.assetType == 'subscription' &&
          facts.asset.effectiveUntil == null) {
        return '期限未设置';
      }
      return '${_fmtNum(facts.asset.remainingValue)} ${facts.asset.valueUnit}';
    }
    final labels = <String>[if (!balanceOnly) ...facts.quotaLabels];
    for (final type in facts.currentByTypeAndUnit.entries) {
      if (balanceOnly && type.key != 'balance') continue;
      final name = switch (type.key) {
        'balance' => '余额',
        'times' => '次数',
        'duration' => '时长',
        'ticket' => '张数',
        'points' => '积分',
        'mileage' || 'miles' => '里程',
        'credit' || 'credits' => '信用额度',
        'debt' => '欠款',
        _ => type.key,
      };
      for (final unit in type.value.entries) {
        final value = unit.value;
        final amount = value == value.roundToDouble()
            ? value.toInt().toString()
            : value.toString();
        labels.add('${balanceOnly ? '' : '$name: '}$amount ${unit.key}');
      }
    }
    return labels.isEmpty ? '条目权益' : labels.join(' · ');
  }

  Widget _buildDormantBalanceCard(
    List<AssetWithPlatform> rows,
    Map<int, AssetFactProjection> facts,
  ) {
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.blue.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.blue.withValues(alpha: 0.25)),
      ),
      child: Material(
        color: Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Text(
                '💤 沉睡余额（60 天未消费）',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
            for (final a in rows.take(5))
              ListTile(
                dense: true,
                leading: const Icon(Icons.savings_outlined, size: 18),
                title: Text(a.asset.name ?? '未命名权益'),
                trailing: Text(
                  _currentSummary(facts[a.asset.id]!, balanceOnly: true),
                  style: const TextStyle(
                    color: Colors.blue,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () => context.push('/asset/${a.asset.id}'),
              ),
          ],
        ),
      ),
    );
  }

  /// 条目级到期事项（v9）：保险/年审/会员期等——核心防遗忘面。
  List<({int assetId, String assetName, AssetItem item})> _itemExpirations(
    Iterable<AssetFactProjection> facts, {
    required bool expired,
  }) {
    final now = AppDateUtils.now();
    final rows = <({int assetId, String assetName, AssetItem item})>[];
    for (final row in facts) {
      final asset = row.asset;
      if (!tracksExpiryDates(
        status: asset.status,
        isDeleted: asset.isDeleted,
      )) {
        continue;
      }
      for (final it in row.items) {
        final e = it.expiresAt;
        if (e == null) continue;
        final hit = expired
            ? AppDateUtils.isExpiredAtDayEnd(e, now)
            : (!AppDateUtils.isExpiredAtDayEnd(e, now) &&
                  AppDateUtils.calendarDaysUntil(e, now) <= 30);
        if (hit) {
          rows.add((
            assetId: asset.id,
            assetName: asset.name ?? '未命名权益',
            item: it,
          ));
        }
      }
    }
    rows.sort((x, y) => x.item.expiresAt!.compareTo(y.item.expiresAt!));
    return rows;
  }

  Widget _buildItemExpiryCard(
    List<({int assetId, String assetName, AssetItem item})> rows, {
    required bool expired,
  }) {
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: (expired ? Colors.red : Colors.orange).withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: (expired ? Colors.red : Colors.orange).withValues(alpha: 0.25),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
              child: Text(
                expired ? '❌ 已过期事项' : '⚠️ 到期事项（30 天内）',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final r in rows.take(5))
              ListTile(
                dense: true,
                leading: const Icon(Icons.event_busy, size: 18),
                title: Text('${r.assetName}·${r.item.name}'),
                trailing: Text(
                  DateFormat('MM/dd').format(r.item.expiresAt!),
                  style: TextStyle(
                    color: expired ? Colors.red : Colors.orange,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () => context.push('/asset/${r.item.assetId}'),
              ),
          ],
        ),
      ),
    );
  }

  // ===== 需关注区域 =====
  Future<_AttentionData> _loadAttention(AssetService service) async {
    // 刚注册/恢复后，维护屏障可能还没完全释放；这一小段是瞬态，重试而不是
    // 直接把「数据库维护中」当作首页错误抛给用户（真机首启曾出现）。
    var attempt = 0;
    while (true) {
      try {
        return await _loadAttentionOnce(service);
      } on StateError catch (error) {
        if (!error.message.contains('维护') || attempt >= 3) rethrow;
        attempt++;
        await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
      }
    }
  }

  Future<_AttentionData> _loadAttentionOnce(AssetService service) async {
    final days = await ref.read(reminderServiceProvider).getReminderDays();
    final expiring = await service.getExpiringAssets(days: days);
    final expired = await service.getExpiredAssets();
    final allAssets = await service.getAllAssetsWithPlatform();
    final dormant = await _dormantAssets(service);
    final renewals = await service.getRenewalAssets(
      days: days,
      autoRenewOnly: false,
    );
    final facts = <int, AssetFactProjection>{};
    for (final row in allAssets) {
      facts[row.asset.id] = await service.getFactProjection(row.asset);
    }
    return (
      expiring: expiring
          .where((row) => facts.containsKey(row.asset.id))
          .toList(),
      expired: expired.where((row) => facts.containsKey(row.asset.id)).toList(),
      renewals: renewals
          .where((row) => facts.containsKey(row.asset.id))
          .toList(),
      facts: facts,
      dormant: dormant.where((row) => facts.containsKey(row.asset.id)).toList(),
      itemExpired: _itemExpirations(facts.values, expired: true),
      itemExpiring: _itemExpirations(facts.values, expired: false),
    );
  }

  Widget _buildAttentionSection(AssetService assetService) {
    return FutureBuilder<_AttentionData>(
      future: _loadAttention(assetService),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Text('关注事项加载失败: ${snapshot.error}');
        if (!snapshot.hasData) {
          return const Center(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: CircularProgressIndicator(),
            ),
          );
        }
        final expiring = snapshot.data!.expiring;
        final expired = snapshot.data!.expired;
        final dormant = snapshot.data!.dormant;
        final itemExpired = snapshot.data!.itemExpired;
        final itemExpiring = snapshot.data!.itemExpiring;
        final facts = snapshot.data!.facts;

        final pendingRenewal = snapshot.data!.renewals;
        final renewalDates = {
          for (final row in pendingRenewal)
            row.asset.id: row.asset.effectiveUntil,
        };
        final expiringRest = expiring.where((row) {
          final asset = row.asset;
          // Subscriptions with terms show the specific item that expires.
          return !renewalDates.containsKey(asset.id) &&
              (asset.assetType != AssetTypes.subscription ||
                  facts[asset.id]!.items.isEmpty);
        }).toList();

        final expiredIds = expired.map((a) => a.asset.id).toSet();
        final expiringIds = expiringRest.map((a) => a.asset.id).toSet();
        final itemExpiredOnly = itemExpired
            .where((r) => !expiredIds.contains(r.assetId))
            .toList();
        final itemExpiringOnly = itemExpiring.where((r) {
          if (expiringIds.contains(r.assetId)) return false;
          // An ancillary item still needs its own deadline even when the
          // subscription also has a service renewal coming up.
          return !isSubscriptionServiceItemType(r.item.itemType) ||
              renewalDates[r.assetId] != r.item.expiresAt;
        }).toList();

        final hasAnyAttention =
            expired.isNotEmpty ||
            expiringRest.isNotEmpty ||
            pendingRenewal.isNotEmpty ||
            dormant.isNotEmpty ||
            itemExpiredOnly.isNotEmpty ||
            itemExpiringOnly.isNotEmpty;

        if (!hasAnyAttention) {
          return Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.green.withValues(alpha: 0.2)),
            ),
            child: const Padding(
              padding: EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.check_circle, color: Colors.green, size: 18),
                  SizedBox(width: 8),
                  Text(
                    '一切正常，暂无需要关注的权益',
                    style: TextStyle(color: Colors.green, fontSize: 13),
                  ),
                ],
              ),
            ),
          );
        }

        return Column(
          children: [
            if (expired.isNotEmpty) ...[
              _buildAttentionCard(
                title: '已过期',
                icon: Icons.error_outline,
                color: Colors.red,
                items: expired.take(3),
                facts: facts,
              ),
              const SizedBox(height: 8),
            ],
            if (pendingRenewal.isNotEmpty) ...[
              _buildAttentionCard(
                title: '待续费',
                icon: Icons.autorenew,
                color: Colors.blue,
                items: pendingRenewal.take(3),
                facts: facts,
              ),
              const SizedBox(height: 8),
            ],
            if (expiringRest.isNotEmpty) ...[
              _buildAttentionCard(
                title: '即将到期（30天内）',
                icon: Icons.warning_amber,
                color: Colors.orange,
                items: expiringRest.take(3),
                facts: facts,
              ),
              const SizedBox(height: 8),
            ],
            _buildDormantBalanceCard(dormant, facts),
            _buildItemExpiryCard(itemExpiredOnly, expired: true),
            _buildItemExpiryCard(itemExpiringOnly, expired: false),
          ],
        );
      },
    );
  }

  Widget _buildAttentionCard({
    required String title,
    required IconData icon,
    required Color color,
    required Iterable<AssetWithPlatform> items,
    required Map<int, AssetFactProjection> facts,
  }) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: color.withValues(alpha: 0.2)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: color, size: 18),
                const SizedBox(width: 6),
                Text(
                  title,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: color,
                    fontSize: 14,
                  ),
                ),
                const Spacer(),
                Text(
                  '${items.length}项',
                  style: TextStyle(color: AppTheme.textTertiary, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ...items.map(
              (item) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.merchant?.name ?? '未知',
                            style: const TextStyle(
                              fontWeight: FontWeight.w500,
                              fontSize: 13,
                            ),
                          ),
                          Text(
                            _currentSummary(facts[item.asset.id]!),
                            style: TextStyle(
                              color: AppTheme.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (item.asset.effectiveUntil != null)
                      Text(
                        DateFormat('MM/dd').format(item.asset.effectiveUntil!),
                        style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ===== 最近操作 =====
  Widget _buildRecentActivity(AssetService assetService) {
    return FutureBuilder<
      List<({AssetWithPlatform row, AssetFactProjection facts})>
    >(
      future: assetService.getAllAssetsWithPlatform().then(
        (rows) async => [
          for (final row in rows)
            (row: row, facts: await assetService.getFactProjection(row.asset)),
        ],
      ),
      builder: (context, snapshot) {
        if (!snapshot.hasData || snapshot.data!.isEmpty) {
          return Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: AppTheme.divider),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: Text(
                  '暂无权益记录',
                  style: TextStyle(color: AppTheme.textTertiary, fontSize: 13),
                ),
              ),
            ),
          );
        }

        final assets = snapshot.data!;
        assets.sort(
          (a, b) => b.row.asset.updatedAt.compareTo(a.row.asset.updatedAt),
        );
        final recent = assets.take(5);

        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: AppTheme.divider),
          ),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              children: recent.map((entry) {
                final item = entry.row;
                final typeEmoji =
                    {
                      'points': '⭐',
                      'stored_value': '💳',
                      'subscription': '🔄',
                      'credit': '🏦',
                      'mileage': '✈️',
                      'debt': '🧾',
                    }[item.asset.assetType] ??
                    '📦';

                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: InkWell(
                    onTap: () => context.push('/asset/${item.asset.id}'),
                    borderRadius: BorderRadius.circular(8),
                    child: Row(
                      children: [
                        Text(typeEmoji, style: const TextStyle(fontSize: 20)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.merchant?.name ?? '未知',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w500,
                                  fontSize: 14,
                                ),
                              ),
                              Text(
                                _currentSummary(entry.facts),
                                style: TextStyle(
                                  color: AppTheme.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          DateFormat('MM/dd').format(item.asset.updatedAt),
                          style: TextStyle(
                            color: AppTheme.textTertiary,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: AppTheme.textTertiary,
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        );
      },
    );
  }

  Widget _sectionHeader(String title) {
    return Text(
      title,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w600,
        color: AppTheme.textPrimary,
      ),
    );
  }
}
