import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../app/theme.dart';
import '../../../core/constants/catalog_constants.dart'
    show merchantDisplayName;
import '../../../core/constants/asset_categories.dart';
import '../../../core/lifecycle/asset_lifecycle.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/money/amount_format.dart';
import '../../../core/widgets/list_search_bar.dart';
import '../../../core/widgets/monogram_avatar.dart';
import '../../../main.dart';
import '../../../services/asset_service.dart';
import '../../../services/session_notification_action.dart';
import '../../../services/session_manager.dart' show SessionManager;

class _AssetListEntry extends AssetWithPlatform {
  _AssetListEntry({required AssetWithPlatform row, required this.facts})
    : super(asset: facts.asset, merchant: row.merchant);

  final AssetFactProjection facts;

  Map<String, double> get valueByUnit {
    final result = <String, double>{};
    for (final type in facts.currentByTypeAndUnit.entries) {
      if (type.key == 'credit' || type.key == 'credits' || type.key == 'debt') {
        continue;
      }
      for (final unit in type.value.entries) {
        result[unit.key] = (result[unit.key] ?? 0) + unit.value;
      }
    }
    return result;
  }

  // Preserve the parent display unit as a sort key, never its stale quantity.
  double get sortValue => valueByUnit[asset.valueUnit] ?? 0;
}

final _assetsProvider = FutureProvider.autoDispose
    .family<List<_AssetListEntry>, int>((ref, generation) async {
      void checkSession() {
        if (SessionNotificationAction.commitEpoch.value != generation) {
          throw const ExpiredBusinessIntent();
        }
      }

      final service = ref.watch(assetServiceProvider);
      final database = ref.watch(appDatabaseProvider);
      // Subscribe before reading so a commit during loading also invalidates
      // the cached snapshot. Drift publishes changes after successful commits.
      final changes = database
          .tableUpdates(
            TableUpdateQuery.onAllTables([
              database.assetBase,
              database.assetItems,
              database.merchants,
            ]),
          )
          .listen((_) => ref.invalidateSelf());
      ref.onDispose(changes.cancel);
      checkSession();
      final rows = await service.getAllAssetsWithPlatform();
      final entries = <_AssetListEntry>[];
      for (final row in rows) {
        checkSession();
        entries.add(
          _AssetListEntry(
            row: row,
            facts: await service.getFactProjection(row.asset),
          ),
        );
      }
      checkSession();
      return entries;
    });

class AssetListPage extends ConsumerStatefulWidget {
  const AssetListPage({super.key, this.openAccount});
  final VoidCallback? openAccount;
  @override
  ConsumerState<AssetListPage> createState() => _AssetListPageState();
}

class _AssetListPageState extends ConsumerState<AssetListPage> {
  // 输入框和查询条件同生共灭，退出、重登和换账户均回到全部权益。
  String? _selectedType;
  String _sort = 'date_desc';
  AssetLifecycleFilter _lifecycleFilter = AssetLifecycleFilter.all;
  final _searchController = TextEditingController();
  final _sessionChanges = SessionNotificationAction.generationChanges;

  @override
  void initState() {
    super.initState();
    _sessionChanges.addListener(_onSessionChanged);
    SessionManager.profileChanges.addListener(_onProfileChanged);
    // 页面初始化时刷新数据
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshAssets();
    });
  }

  void _onProfileChanged() => setState(() {});

  void _onSessionChanged() {
    _searchController.clear();
    setState(() {
      _selectedType = null;
      _sort = 'date_desc';
      _lifecycleFilter = AssetLifecycleFilter.all;
    });
  }

  void _refreshAssets() {
    ref.invalidate(_assetsProvider(_sessionChanges.value));
  }

  Future<void> _addAsset() async {
    await context.push('/add-asset');
    if (mounted) _refreshAssets();
  }

  @override
  void dispose() {
    _sessionChanges.removeListener(_onSessionChanged);
    SessionManager.profileChanges.removeListener(_onProfileChanged);
    _searchController.dispose();
    super.dispose();
  }

  static const _filterTextStyle = TextStyle(
    fontSize: 14,
    color: AppTheme.textPrimary,
  );

  InputDecoration _filterDecoration({
    required String hint,
    required IconData icon,
    Widget? trailing,
  }) => InputDecoration(
    hintText: hint,
    hintStyle: const TextStyle(fontSize: 14, color: AppTheme.textTertiary),
    prefixIcon: Icon(icon, size: 20, color: AppTheme.textSecondary),
    prefixIconConstraints: const BoxConstraints(minWidth: 40, minHeight: 40),
    suffixIcon: trailing,
    suffixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
    filled: true,
    fillColor: AppTheme.surface,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: BorderSide.none,
    ),
  );

  @override
  Widget build(BuildContext context) {
    // 只用只读快照：不读库、不碰信任租约，避免在途请求被判「会话已失效」。
    final session = ref.watch(sessionManagerProvider);
    final assetsAsync = ref.watch(_assetsProvider(_sessionChanges.value));
    final selectedType = _selectedType;
    final displayName = session.cachedDisplayName;
    final userId = session.cachedUserId;

    return Scaffold(
      appBar: AppBar(
        leading: displayName == null || userId == null
            ? null
            : Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Tooltip(
                  message: displayName,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: widget.openAccount ?? () => context.go('/settings'),
                    child: MonogramAvatar(
                      seed: userId,
                      label: displayName,
                      size: 34,
                    ),
                  ),
                ),
              ),
        title: const Text('权益'),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.sort),
            onSelected: (v) => setState(() => _sort = v),
            itemBuilder: (context) => const [
              PopupMenuItem(value: 'date_desc', child: Text('按日期（最新）')),
              PopupMenuItem(value: 'date_asc', child: Text('按日期（最早）')),
              PopupMenuItem(value: 'value_desc', child: Text('按价值（高→低）')),
              PopupMenuItem(value: 'value_asc', child: Text('按价值（低→高）')),
              PopupMenuItem(value: 'name_asc', child: Text('按名称（A→Z）')),
            ],
          ),
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: _refreshAssets,
          ),
        ],
      ),
      body: Column(
        children: [
          ListSearchBar(
            addLabel: '添加权益',
            onAdd: _addAsset,
            search: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: TextField(
                controller: _searchController,
                style: _filterTextStyle,
                decoration: _filterDecoration(
                  hint: '搜索权益...',
                  icon: Icons.search,
                  trailing: _searchController.text.isNotEmpty
                      ? IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.clear, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {});
                          },
                        )
                      : null,
                ),
                onChanged: (v) => setState(() {}),
              ),
            ),
            filter: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: DropdownButtonFormField<String?>(
                // 用哨兵值代替 null：DropdownButton 对 null 值不显示文本。
                initialValue: selectedType ?? '__all__',
                isExpanded: true,
                isDense: true,
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.merge(_filterTextStyle),
                hint: const Text(
                  '场景筛选',
                  style: TextStyle(fontSize: 14, color: AppTheme.textTertiary),
                ),
                decoration: _filterDecoration(
                  hint: '场景筛选',
                  icon: Icons.filter_alt_outlined,
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: '__all__',
                    child: Text('全部场景', style: _filterTextStyle),
                  ),
                  for (final category in assetCategories)
                    DropdownMenuItem<String?>(
                      value: category.id,
                      child: Text(
                        '${category.icon} ${category.name}',
                        style: _filterTextStyle,
                      ),
                    ),
                ],
                onChanged: (v) =>
                    setState(() => _selectedType = v == '__all__' ? null : v),
              ),
            ),
          ),

          // ===== 生命周期筛选（现存 / 已过期 / 全部）=====
          assetsAsync.when(
            data: (assets) {
              final now = AppDateUtils.now();
              final selected = _lifecycleFilter;
              var presentCount = 0;
              var expiredCount = 0;
              for (final entry in assets) {
                final lifecycle = _lifecycleOf(entry, now);
                if (matchesLifecycleFilter(
                  lifecycle,
                  AssetLifecycleFilter.present,
                )) {
                  presentCount++;
                }
                if (matchesLifecycleFilter(
                  lifecycle,
                  AssetLifecycleFilter.expired,
                )) {
                  expiredCount++;
                }
              }
              // 没有已过期权益时「现存 = 全部」，三个 chip 纯属噪音，直接不显示。
              if (expiredCount == 0 && selected == AssetLifecycleFilter.all) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Wrap(
                  runSpacing: 6,
                  children: [
                    _lifecycleChip(
                      AssetLifecycleFilter.present,
                      '现存 $presentCount',
                      selected,
                    ),
                    _lifecycleChip(
                      AssetLifecycleFilter.expired,
                      '已过期 $expiredCount',
                      selected,
                    ),
                    _lifecycleChip(
                      AssetLifecycleFilter.all,
                      '全部 ${assets.length}',
                      selected,
                    ),
                  ],
                ),
              );
            },
            loading: () => const SizedBox.shrink(),
            error: (_, __) => const SizedBox.shrink(),
          ),

          // ===== 统计条 =====
          assetsAsync.when(
            data: (assets) {
              final query = _searchController.text;
              final type = _selectedType;
              final lifecycleFilter = _lifecycleFilter;
              final now = AppDateUtils.now();
              var filtered = _filterAssets(
                assets,
                query,
                type,
                lifecycleFilter,
                now,
              );
              final valueByUnit = <String, double>{};
              for (final a in filtered) {
                for (final unit in a.valueByUnit.entries) {
                  valueByUnit[unit.key] =
                      (valueByUnit[unit.key] ?? 0) + unit.value;
                }
              }
              return _buildStatsBar(filtered.length, valueByUnit);
            },
            loading: () => const SizedBox.shrink(),
            error: (_, __) => const SizedBox.shrink(),
          ),

          // ===== 权益列表 =====
          Expanded(
            child: assetsAsync.when(
              data: (assets) {
                final query = _searchController.text;
                final type = _selectedType;
                final sort = _sort;
                final lifecycleFilter = _lifecycleFilter;
                final now = AppDateUtils.now();

                var filtered = _filterAssets(
                  assets,
                  query,
                  type,
                  lifecycleFilter,
                  now,
                );
                filtered = _sortAssets(filtered, sort);

                if (filtered.isEmpty && assets.isNotEmpty) {
                  return Center(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text('没有符合筛选条件的权益'),
                          TextButton(
                            onPressed: () {
                              _searchController.clear();
                              setState(() {
                                _selectedType = null;
                                _lifecycleFilter = AssetLifecycleFilter.all;
                              });
                            },
                            child: const Text('清除筛选'),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                if (filtered.isEmpty) return _buildEmptyState();

                // 横屏 / 平板：两列并排；竖屏手机保持单列。
                return LayoutBuilder(
                  builder: (context, constraints) {
                    final twoColumns = constraints.maxWidth >= 700;
                    Widget cardAt(int index) => _buildAssetCard(
                      context,
                      filtered[index],
                      _lifecycleOf(filtered[index], now),
                    );
                    // 按行惰性构建，让字号和内容决定行高，避免固定网格裁掉状态和日期。
                    return ListView.builder(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      itemCount: twoColumns
                          ? (filtered.length + 1) ~/ 2
                          : filtered.length,
                      itemBuilder: (context, row) {
                        if (!twoColumns) return cardAt(row);
                        final index = row * 2;
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: cardAt(index)),
                            const SizedBox(width: 8),
                            if (index + 1 < filtered.length)
                              Expanded(child: cardAt(index + 1))
                            else
                              const Spacer(),
                          ],
                        );
                      },
                    );
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('加载失败: $e')),
            ),
          ),
        ],
      ),
    );
  }

  // ===== 生命周期 =====
  AssetLifecycle _lifecycleOf(_AssetListEntry entry, DateTime now) {
    return entry.facts.lifecycleAt(now);
  }

  Widget _lifecycleChip(
    AssetLifecycleFilter filter,
    String label,
    AssetLifecycleFilter selected,
  ) {
    final isSelected = filter == selected;
    final color = filter == AssetLifecycleFilter.expired
        ? AppTheme.error
        : AppTheme.primaryBlue;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: GestureDetector(
        onTap: () => setState(() => _lifecycleFilter = filter),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: isSelected
                ? color.withValues(alpha: 0.1)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: isSelected ? color : AppTheme.divider),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
              color: isSelected ? color : AppTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  // ===== 统计条 =====
  Widget _buildStatsBar(int count, Map<String, double> valueByUnit) {
    final valueText = valueByUnit.entries
        .map((e) => '${_formatAmount(e.value)}${e.key}')
        .join(' · ');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      color: AppTheme.surface,
      child: Row(
        children: [
          Text(
            '共 $count 项',
            style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              valueText,
              style: TextStyle(
                fontSize: 12,
                color: AppTheme.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ===== 空状态 =====
  Widget _buildEmptyState() {
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_open_outlined,
              size: 56,
              color: AppTheme.textTertiary,
            ),
            const SizedBox(height: 12),
            Text(
              '暂无权益',
              style: TextStyle(
                color: AppTheme.textSecondary,
                fontSize: 16,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '把第一张卡、第一个会员记进来',
              style: TextStyle(color: AppTheme.textTertiary, fontSize: 13),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _addAsset,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('添加第一条权益'),
            ),
          ],
        ),
      ),
    );
  }

  // ===== 筛选逻辑 =====
  List<_AssetListEntry> _filterAssets(
    List<_AssetListEntry> assets,
    String query,
    String? type,
    AssetLifecycleFilter lifecycleFilter,
    DateTime now,
  ) {
    var filtered = assets;
    if (query.isNotEmpty) {
      final q = query.toLowerCase();
      filtered = filtered
          .where(
            (a) =>
                (a.merchant?.name.toLowerCase().contains(q) ?? false) ||
                (a.asset.cardNumber?.toLowerCase().contains(q) ?? false) ||
                (a.asset.name?.toLowerCase().contains(q) ?? false) ||
                a.facts.items.any(
                  (item) => item.name.toLowerCase().contains(q),
                ),
          )
          .toList();
    }
    if (type != null) {
      filtered = filtered
          .where(
            (asset) => canonicalAssetCategoryId(asset.asset.categoryId) == type,
          )
          .toList();
    }
    if (lifecycleFilter != AssetLifecycleFilter.all) {
      filtered = filtered
          .where(
            (a) =>
                matchesLifecycleFilter(_lifecycleOf(a, now), lifecycleFilter),
          )
          .toList();
    }
    return filtered;
  }

  // ===== 排序逻辑 =====
  List<_AssetListEntry> _sortAssets(List<_AssetListEntry> assets, String sort) {
    switch (sort) {
      case 'date_desc':
        assets.sort((a, b) => b.asset.updatedAt.compareTo(a.asset.updatedAt));
        break;
      case 'date_asc':
        assets.sort((a, b) => a.asset.updatedAt.compareTo(b.asset.updatedAt));
        break;
      case 'value_desc':
        assets.sort((a, b) => b.sortValue.compareTo(a.sortValue));
        break;
      case 'value_asc':
        assets.sort((a, b) => a.sortValue.compareTo(b.sortValue));
        break;
      case 'name_asc':
        assets.sort((a, b) {
          final aName = a.asset.name?.trim().isNotEmpty == true
              ? a.asset.name!
              : a.merchant?.name ?? '';
          final bName = b.asset.name?.trim().isNotEmpty == true
              ? b.asset.name!
              : b.merchant?.name ?? '';
          return aName.compareTo(bName);
        });
        break;
    }
    return assets;
  }

  // ===== 权益卡片 =====
  Widget _buildAssetCard(
    BuildContext context,
    _AssetListEntry item,
    AssetLifecycle lifecycle,
  ) {
    final asset = item.asset;
    final effectiveUntil = item.facts.effectiveUntil;
    final platform = item.merchant;
    final displayName = asset.name?.trim().isNotEmpty == true
        ? asset.name!
        : platform?.name ?? '未知';
    final catInfo = _getCategoryInfo(asset.categoryId);

    final statusColor = AppTheme.lifecycleColor(lifecycle);
    final statusText = lifecycleLabel(lifecycle);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: InkWell(
        onTap: () => context.push('/asset/${asset.id}'),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              // 图标
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppTheme.primaryBlue.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Center(
                  child: Text(catInfo.$1, style: const TextStyle(fontSize: 22)),
                ),
              ),
              const SizedBox(width: 12),

              // 名称 + 平台 + 到期日
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            displayName,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            _currentSummary(item.facts),
                            textAlign: TextAlign.end,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              color: AppTheme.primaryBlue,
                              fontSize: 14,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${platform == null ? '未知' : merchantDisplayName(platform.name, system: platform.userId == null)} · ${item.facts.varietyLabel}'
                      '${_cycleSuffix(item.facts)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppTheme.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            statusText,
                            style: TextStyle(
                              color: statusColor,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (effectiveUntil != null) ...[
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '到期: ${DateFormat('yyyy/MM/dd').format(effectiveUntil)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: AppDateUtils.isExpired(effectiveUntil)
                                    ? AppTheme.error
                                    : AppTheme.textTertiary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 卡片副标题的周期补充（条目带周期时显示「· 按月」）。
  String _cycleSuffix(AssetFactProjection facts) {
    const labels = {'monthly': '按月', 'quarterly': '按季', 'yearly': '按年'};
    for (final entry in facts.items) {
      final label = labels[entry.renewCycle];
      if (label != null) return ' · $label';
    }
    return '';
  }

  (String, String) _getCategoryInfo(String categoryId) {
    final canonicalId = canonicalAssetCategoryId(categoryId);
    final category = assetCategories.firstWhere(
      (item) => item.id == canonicalId,
      orElse: () => assetCategories.last,
    );
    return (category.icon, category.name);
  }

  String _currentSummary(AssetFactProjection facts) {
    if (facts.items.isEmpty) {
      if (facts.asset.itemsAuthoritative) return '暂无条目';
      if (facts.asset.assetType == 'subscription' &&
          facts.asset.effectiveUntil == null) {
        return '期限未设置';
      }
      return '${_formatAmount(facts.asset.remainingValue)} ${facts.asset.valueUnit}';
    }
    final labels = <String>[...facts.quotaLabels];
    for (final type in facts.currentByTypeAndUnit.entries) {
      final name = switch (type.key) {
        'balance' => '余额',
        'times' => '次数',
        'ticket' => '张数',
        'duration' => '时长',
        'points' => '积分',
        'mileage' || 'miles' => '里程',
        'credit' || 'credits' => '信用额度',
        'debt' => '欠款',
        _ => type.key,
      };
      for (final unit in type.value.entries) {
        labels.add('$name: ${_formatAmount(unit.value)} ${unit.key}');
      }
    }
    return labels.isEmpty ? '条目权益' : labels.join(' · ');
  }

  String _formatAmount(double amount) {
    return formatCompactAmount(amount);
  }
}
