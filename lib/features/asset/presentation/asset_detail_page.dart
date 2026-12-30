import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:drift/drift.dart' hide Column;
import '../../../core/billing/pro_ui.dart';
import '../../../core/money/amount_format.dart';
import '../../../app/theme.dart';
import '../../../core/constants/asset_categories.dart';
import '../../../core/constants/asset_quantity.dart';
import '../../../core/constants/currency.dart';
import '../../../core/constants/subscription_billing_cycle.dart';
import '../../../core/money/currency_symbol.dart';
import '../../../core/lifecycle/asset_lifecycle.dart';
import '../../../core/money/amount_input.dart';
import '../../../core/utils/date_utils.dart';
import '../../../main.dart';
import '../../../services/asset_service.dart';
import '../../../services/notification_service.dart';
import '../../../services/session_notification_action.dart';
import '../../../core/widgets/notification_feedback.dart';
import '../../../database/app_database.dart';
import '../../../core/constants/item_types.dart';
import 'asset_credential_section.dart';
import 'add_asset_page.dart';
import '../../../core/constants/item_fields.dart';
import 'equity_layout.dart';
import '../../../core/constants/catalog_constants.dart'
    show merchantDisplayName;
import 'item_editor.dart';
import 'paid_fx_fields.dart';
import 'asset_ledger_section.dart';
import 'points_reconciliation_page.dart';

part 'asset_detail_items.dart';
part 'asset_detail_points.dart';
part 'asset_detail_actions.dart';
part 'item_change.dart';

class AssetDetailPage extends ConsumerStatefulWidget {
  final int assetId;
  const AssetDetailPage({super.key, required this.assetId});

  @override
  ConsumerState<AssetDetailPage> createState() => _AssetDetailPageState();
}

class _AssetDetailPageState extends ConsumerState<AssetDetailPage> {
  late final int _detailGeneration;
  bool get _isCurrentSession =>
      _detailGeneration == SessionNotificationAction.commitEpoch.value;

  AssetBaseData? _editableAsset;
  String? _subscriptionCurrency;
  Value<DateTime?> _contractEnd = const Value.absent();

  /// 删除的操作 ID：确认后生成，失败重试沿用，避免重复软删请求分叉。
  String? _pendingDeleteOperationId;
  bool _renewing = false;

  @override
  void initState() {
    super.initState();
    _detailGeneration = SessionNotificationAction.commitEpoch.value;
    SessionNotificationAction.generationChanges.addListener(_onSessionChanged);
  }

  void _onSessionChanged() {
    setState(() => _editableAsset = null);
  }

  @override
  void dispose() {
    SessionNotificationAction.generationChanges.removeListener(
      _onSessionChanged,
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_isCurrentSession) {
      return Scaffold(
        appBar: AppBar(title: const Text('权益详情')),
        body: const Center(child: Text('会话已变更，请重新打开权益详情')),
      );
    }
    final assetService = ref.watch(assetServiceProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('权益详情'),
        actions: [
          IconButton(
            tooltip: '编辑',
            icon: const Icon(Icons.edit_outlined),
            onPressed: _beginEdit,
          ),
          IconButton(
            tooltip: '删除权益',
            icon: const Icon(Icons.delete_outline, color: Colors.red),
            onPressed: () => _deleteAsset(context),
          ),
        ],
      ),
      body: FutureBuilder<AssetDetail?>(
        future: assetService.getAssetDetail(widget.assetId),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting &&
              snapshot.data?.asset.id != widget.assetId) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError || snapshot.data?.asset.id != widget.assetId) {
            _editableAsset = null;
            return const Center(child: Text('权益不存在'));
          }

          final detail = snapshot.data!;
          final asset = detail.asset;
          final platform = detail.merchant;
          final catInfo = _getCategoryInfo(asset.categoryId);
          final facts = AssetFactProjection(asset: asset, items: detail.items);
          final usesLegacyAmounts =
              detail.items.isEmpty && !asset.itemsAuthoritative;
          final hasLegacyPoints =
              asset.assetType == 'points' &&
              detail.extension is AssetPoint &&
              (detail.extension as AssetPoint).legacySource;
          final contract = detail.extension is AssetSubscriptionData
              ? detail.extension as AssetSubscriptionData
              : null;
          final effectiveUntil = contract == null
              ? facts.effectiveUntil
              : contract.currentPeriodEnd;
          final lifecycle = facts.lifecycleAt(AppDateUtils.now());

          _editableAsset = asset;
          _contractEnd = contract == null
              ? const Value.absent()
              : Value(contract.currentPeriodEnd);
          _subscriptionCurrency = detail.extension is AssetSubscriptionData
              ? (detail.extension as AssetSubscriptionData).agreedCurrency
              : null;

          return RefreshIndicator(
            onRefresh: () async => setState(() {}),
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              child: EquityColumns(
                left: [
                  _buildHeader(facts, platform, effectiveUntil, lifecycle),
                  const SizedBox(height: 16),

                  // 余额卡片：服务型权益没有余额概念时不要硬显示「0.00 元」
                  if (_showBalanceCard(facts)) ...[
                    _buildBalanceCard(facts),
                    const SizedBox(height: 16),
                  ],
                  if (hasLegacyPoints)
                    TextButton(
                      key: const ValueKey('points-reconcile-entry'),
                      onPressed: !ref.watch(isProProvider)
                          ? () => showProRequiredDialog(
                              this.context,
                              feature: '积分对账',
                              description:
                                  'Pro 一次性买断后可记录历史积分批次并做显式对账，'
                                  '看清哪一笔积分先到期、什么时候被消耗。',
                            )
                          : () async {
                              final service = ref.read(assetServiceProvider);
                              final notificationLease =
                                  await SessionNotificationAction.capture(
                                    operation: (_) =>
                                        NotificationService.syncFor(service),
                                  );
                              if (!mounted || !_isCurrentSession) return;
                              final saved = await Navigator.of(this.context)
                                  .push<bool>(
                                    MaterialPageRoute(
                                      builder: (_) => PointsReconciliationPage(
                                        assetId: asset.id,
                                        service: service,
                                      ),
                                    ),
                                  );
                              if (!mounted ||
                                  !_isCurrentSession ||
                                  saved != true) {
                                return;
                              }
                              setState(() {});
                              final synced = await attemptNotificationSync(
                                notificationLease.run,
                              );
                              if (!mounted) return;
                              showNotificationFeedback(
                                ScaffoldMessenger.of(this.context),
                                savedMessage: '对账已保存',
                                synced: synced,
                                action: notificationLease,
                              );
                            },
                      child: Text(
                        ref.watch(isProProvider) ? '历史积分显式对账' : '历史积分显式对账（Pro）',
                      ),
                    ),
                  _buildItemsSection(detail),
                  const SizedBox(height: 16),
                  AssetLedgerSection(
                    key: ValueKey((
                      'ledger',
                      asset.id,
                      detail.transactions.firstOrNull?.id,
                      detail.transactions.length,
                    )),
                    assetId: asset.id,
                  ),
                  const SizedBox(height: 16),
                  if (detail.transactions.isNotEmpty)
                    _buildTransactionList(detail.transactions),
                ],
                right: [
                  // 订阅信息（资产级，仅订阅类）
                  if (contract != null ||
                      asset.assetType == 'subscription') ...[
                    _buildSubscriptionCard(
                      detail.extension,
                      platform?.currencyUnit,
                      autoRenew:
                          detail.items.any(
                            (item) =>
                                isSubscriptionServiceItemType(item.itemType),
                          )
                          ? detail.items.any(
                              (item) =>
                                  isSubscriptionServiceItemType(
                                    item.itemType,
                                  ) &&
                                  item.autoRenew,
                            )
                          : null,
                    ),
                    _buildPaidLine(asset),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        key: ValueKey('renew-asset-${asset.id}'),
                        onPressed: () => _showRenewAssetDialog(asset),
                        icon: const Icon(Icons.autorenew),
                        label: const Text('续费'),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if ([
                    asset.cardNumber,
                    asset.bindingPhone,
                    asset.bindingEmail,
                    platform?.contactName,
                    platform?.contactPhone,
                    platform?.contactEmail,
                    platform?.address,
                    platform?.serviceHours,
                  ].any((s) => s?.trim().isNotEmpty == true)) ...[
                    _buildInfoCard('账号与联系信息', [
                      if (asset.cardNumber != null)
                        _infoRow('登录账号 / 卡号', asset.cardNumber!),
                      if (asset.bindingPhone != null)
                        _infoRow('绑定手机', asset.bindingPhone!),
                      if (asset.bindingEmail != null)
                        _infoRow('绑定邮箱', asset.bindingEmail!),
                      // v19：商户联系与位置（同一商户共用）
                      if (platform?.contactName?.isNotEmpty == true)
                        _infoRow('联系人', platform!.contactName!),
                      if (platform?.contactPhone?.isNotEmpty == true)
                        _infoRow('客服电话', platform!.contactPhone!),
                      if (platform?.contactEmail?.isNotEmpty == true)
                        _infoRow('客服邮箱', platform!.contactEmail!),
                      if (platform?.address?.isNotEmpty == true)
                        _infoRow('地址', platform!.address!),
                      if (platform?.serviceHours?.isNotEmpty == true)
                        _infoRow('客服时间', platform!.serviceHours!),
                    ]),
                    const SizedBox(height: 16),
                  ],
                  _buildInfoCard('其他资料', [
                    _infoRow('使用场景', catInfo.$2),
                    _infoRow(
                      '状态',
                      lifecycleLabel(lifecycle),
                      valueColor: AppTheme.lifecycleColor(lifecycle),
                    ),
                    if (usesLegacyAmounts) ...[
                      _infoRow('总额度', '${asset.totalValue} ${asset.valueUnit}'),
                      _infoRow('已使用', '${asset.usedValue} ${asset.valueUnit}'),
                      _infoRow('冻结', '${asset.frozenValue} ${asset.valueUnit}'),
                    ],
                    if (effectiveUntil != null)
                      _infoRow(
                        '到期日期',
                        DateFormat('yyyy-MM-dd').format(effectiveUntil),
                        valueColor: AppDateUtils.isExpired(effectiveUntil)
                            ? Colors.red
                            : null,
                      ),
                    _infoRow(
                      '创建时间',
                      DateFormat('yyyy-MM-dd HH:mm').format(asset.createdAt),
                    ),
                    if (asset.remark != null) _infoRow('备注', asset.remark!),
                  ]),
                  const SizedBox(height: 16),

                  // 低频信息靠后：账号与访问、流水
                  AssetCredentialSection(
                    key: ValueKey('credentials-${asset.id}'),
                    assetId: asset.id,
                  ),
                  const SizedBox(height: 16),
                  // 积分批次
                  if (hasLegacyPoints) ...[
                    _buildBatchSection(asset),
                    const SizedBox(height: 16),
                  ],

                  // 操作按钮
                  if (asset.assetType == 'points' ||
                      asset.assetType == 'stored_value') ...[
                    _buildActionButtons(
                      asset,
                      legacyAmounts: usesLegacyAmounts,
                    ),
                    const SizedBox(height: 16),
                  ],

                  // 状态管理
                  _buildStatusManagement(asset),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildHeader(
    AssetFactProjection facts,
    Merchant? platform,
    DateTime? until,
    AssetLifecycle lifecycle,
  ) {
    final asset = facts.asset;
    final primary = facts.items
        .where((e) => isSubscriptionServiceItemType(e.itemType))
        .firstOrNull;
    final date = _contractEnd.present || asset.assetType == 'subscription'
        ? until
        : primary?.expiresAt ?? until;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          colors: [Color(0xff1946c3), Color(0xff3978f6)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: CustomPaint(
          painter: const _EquityWaves(),
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: DefaultTextStyle(
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                color: Colors.white,
                fontSize: 14,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          platform == null
                              ? '未知商户'
                              : merchantDisplayName(
                                  platform.name,
                                  system: platform.userId == null,
                                ),
                        ),
                      ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: .18),
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          child: Text(lifecycleLabel(lifecycle)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  Text(
                    asset.name?.trim().isNotEmpty == true
                        ? asset.name!
                        : platform?.name ?? '权益',
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      const Text('类型'),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          facts.varietyLabel,
                          key: const ValueKey('asset-variety-label'),
                        ),
                      ),
                    ],
                  ),
                  if (date != null) ...[
                    const SizedBox(height: 24),
                    Text(primary == null ? '权益截止日' : '服务截止日'),
                    Text(
                      DateFormat('yyyy-MM-dd').format(date),
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool _showBalanceCard(AssetFactProjection facts) {
    final asset = facts.asset;
    if (facts.items.isNotEmpty || asset.itemsAuthoritative) {
      return facts.currentByTypeAndUnit.isNotEmpty;
    }
    const monetary = {'stored_value', 'points', 'mileage', 'debt', 'credit'};
    if (monetary.contains(asset.assetType)) return true;
    return asset.remainingValue != 0;
  }

  Widget _buildBalanceCard(AssetFactProjection facts) {
    final asset = facts.asset;
    final values = facts.currentByTypeAndUnit;
    final text = facts.items.isEmpty && !asset.itemsAuthoritative
        ? '${asset.remainingValue.toStringAsFixed(asset.remainingValue == asset.remainingValue.roundToDouble() ? 0 : 2)} ${asset.valueUnit}'
        : values.isEmpty
        ? '暂无条目余额'
        : [
            for (final type in values.entries)
              for (final value in type.value.entries)
                '${values.length > 1 ? '${itemTypeLabel(type.key) ?? type.key} ' : ''}'
                    '${_fmtNum(value.value)} ${value.key}',
          ].join(' / ');
    return Card(
      key: const ValueKey('asset-quantity-card'),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppTheme.divider),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Text(
              facts.quantityTitle,
              style: TextStyle(color: AppTheme.textSecondary, fontSize: 14),
            ),
            const SizedBox(height: 8),
            Text(
              text,
              style: TextStyle(
                fontSize: 36,
                fontWeight: FontWeight.bold,
                color: AppTheme.primaryBlue,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 订阅约定与历史参考价格分别展示。
  Widget _buildSubscriptionCard(
    dynamic ext,
    String? merchantCurrency, {
    bool? autoRenew,
  }) {
    final sub = ext is AssetSubscriptionData ? ext : null;
    final cycleLabel = SubscriptionBillingCycle.fromId(
      sub?.billingCycle,
    )?.label;
    final priceCurrency = sub?.agreedCurrency ?? '币种待确认';
    String money(double v) => '$priceCurrency ${formatAmount(v)}';
    String day(DateTime? d) => d == null
        ? '未设置'
        : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final agreed = sub?.agreedPriceCents;
    final history = sub?.actualPrice;
    final renew = sub?.renewPrice;
    final original = sub?.originalPrice;
    return _buildInfoCard('订阅信息', [
      _infoRow(
        '每期约定价',
        agreed == null || cycleLabel == null
            ? '未确认'
            : '${formatCents(agreed, currency: priceCurrency)} / $cycleLabel',
        valueColor: AppTheme.primaryBlue,
      ),
      _infoRow('约定币种', priceCurrency),
      if (history != null) _infoRow('历史订阅价', money(history)),
      if (renew != null && renew != history) _infoRow('续费参考价', money(renew)),
      if (original != null) _infoRow('原价', money(original)),
      _infoRow('自动续费', (autoRenew ?? sub?.autoRenew ?? false) ? '已开启' : '已关闭'),
      _infoRow('本期到期', day(sub?.currentPeriodEnd)),
      if (sub?.nextRenewDate != null) _infoRow('下次续费', day(sub!.nextRenewDate)),
      if (sub != null)
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: () => _editSubscriptionAgreement(sub, priceCurrency),
            child: Text(agreed == null ? '确认约定价' : '修改约定价'),
          ),
        ),
    ]);
  }

  Future<void> _editSubscriptionAgreement(
    AssetSubscriptionData sub,
    String priceCurrency,
  ) async {
    final lease = SessionNotificationAction.captureBusinessLease();
    final service = ref.read(assetServiceProvider);
    final form = GlobalKey<FormState>();
    final initialPrice = sub.agreedPriceCents;
    var text = initialPrice == null ? '' : formatCents(initialPrice);
    var cycle = SubscriptionBillingCycle.fromId(sub.billingCycle);
    String? currency = sub.agreedCurrency;
    var saving = false;
    String? error;
    String? operationId;
    (int?, String, String)? submitted;
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (dialog, updateDialog) => PopScope(
          canPop: !saving,
          child: AlertDialog(
            title: const Text('确认订阅约定'),
            content: Form(
              key: form,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    initialValue: text,
                    enabled: !saving,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: '每期约定价（${currency ?? "币种待确认"}）',
                      helperText: '留空表示未知，0 表示每期免费',
                    ),
                    onChanged: (value) => text = value,
                    validator: (value) => AmountInput.parse(value ?? '').error,
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: currency,
                    decoration: const InputDecoration(labelText: '约定币种'),
                    items: [
                      for (final code in PaidCurrency.all)
                        DropdownMenuItem(value: code, child: Text(code)),
                    ],
                    onChanged: saving
                        ? null
                        : (value) => updateDialog(() => currency = value),
                    validator: (value) => value == null ? '请确认约定币种' : null,
                  ),
                  DropdownButtonFormField<SubscriptionBillingCycle>(
                    initialValue: cycle,
                    decoration: const InputDecoration(labelText: '付费周期'),
                    items: [
                      for (final value in SubscriptionBillingCycle.values)
                        DropdownMenuItem(
                          value: value,
                          child: Text(value.label),
                        ),
                    ],
                    onChanged: saving ? null : (value) => cycle = value,
                    validator: (value) => value == null ? '请选择付费周期' : null,
                  ),
                  if (error != null)
                    Text(error!, style: const TextStyle(color: AppTheme.error)),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(dialog),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        if (!form.currentState!.validate()) return;
                        final draft = (
                          AmountInput.parse(text).cents,
                          cycle!.name,
                          currency!,
                        );
                        if (submitted != draft) {
                          submitted = draft;
                          operationId = const Uuid().v4();
                        }
                        updateDialog(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          await service.updateSubscriptionAgreement(
                            sub.assetId,
                            agreedPriceCents: draft.$1,
                            billingCycle: draft.$2,
                            agreedCurrency: draft.$3,
                            expectedAgreedCurrency: sub.agreedCurrency,
                            expectedAgreedPriceCents: initialPrice,
                            expectedBillingCycle: sub.billingCycle,
                            operationId: operationId,
                            admissionLease: lease,
                          );
                          if (dialog.mounted) Navigator.pop(dialog, true);
                        } catch (failure) {
                          if (!dialog.mounted) return;
                          updateDialog(() {
                            saving = false;
                            error = switch (failure) {
                              StateError(:final message) => message,
                              ExpiredBusinessIntent() => '会话已变更，请重新打开后确认',
                              _ => '保存失败，请重试',
                            };
                          });
                        }
                      },
                child: const Text('保存约定'),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && saved == true) setState(() {});
  }

  // ===== 标签 =====
  /// part extension 用的状态刷新桥（extension 不能直接调 setState）
  void refresh(VoidCallback fn) => setState(fn);

  /// 权益级一键续费（更新到期日并重排提醒）。
  Future<void> _showRenewAssetDialog(AssetBaseData asset) async {
    if (_renewing) return;
    final lease = SessionNotificationAction.captureBusinessLease();
    final AssetDetail? detail;
    try {
      detail = await ref.read(assetServiceProvider).getAssetDetail(asset.id);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('读取续期信息失败：$error')));
      }
      return;
    }
    if (!mounted || detail == null) return;
    final items = detail.items
        .where((it) => !const {'usage_quota', 'debt'}.contains(it.itemType))
        .toList();
    final currentAsset = detail.asset;
    if (items.isNotEmpty) {
      final item = items.length == 1
          ? items.single
          : await showDialog<AssetItem>(
              context: context,
              builder: (ctx) => SimpleDialog(
                title: const Text('选择要续期的条目'),
                children: [
                  for (final item in items)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, item),
                      child: Text(
                        '${item.name} · ${item.expiresAt == null ? "未设置期限" : DateFormat('yyyy-MM-dd').format(item.expiresAt!)}',
                      ),
                    ),
                ],
              ),
            );
      if (mounted && item != null) {
        await _showRenewItemDialog(
          item,
          fromContract: true,
          admissionLease: lease,
        );
      }
      return;
    }
    if (currentAsset.itemsAuthoritative) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('暂无可续期条目，请先添加条目')));
      return;
    }
    asset = currentAsset;
    final base = AppDateUtils.renewalBase(asset.effectiveUntil, DateTime.now());
    final paidController = TextEditingController();
    final fxRateController = TextEditingController();
    final fxBaseController = TextEditingController();
    String? cashDirection = 'out';
    String? paidError;
    String paidCurrency = PaidCurrency.cny;
    // 命令构造层生成一次；同一次弹窗内的重试沿用同一个 ID。
    final operationId = const Uuid().v4();
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('续费「${asset.name ?? '权益'}」'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // A1-3：两步采集——先选性质，再填金额（可留空=未知）。
                DropdownButtonFormField<String>(
                  initialValue: cashDirection ?? 'unknown',
                  decoration: const InputDecoration(labelText: '本次是否花钱'),
                  items: const [
                    DropdownMenuItem(value: 'out', child: Text('花钱续费')),
                    DropdownMenuItem(value: 'none', child: Text('免费 / 赠送')),
                    DropdownMenuItem(value: 'unknown', child: Text('稍后确认')),
                  ],
                  onChanged: (value) => setDialogState(() {
                    cashDirection = value == 'unknown' ? null : value;
                    paidError = null;
                  }),
                ),
                if (cashDirection == 'out') ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    // 金额与币种同排，避免弹窗变高把「顺延」选项挤出可视区。
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: TextField(
                            controller: paidController,
                            onChanged: (_) {
                              if (paidError != null) {
                                setDialogState(() => paidError = null);
                              }
                            },
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: '实付金额（可留空）',
                              errorText: paidError,
                              helperText: '留空表示未知',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField<String>(
                            initialValue: paidCurrency,
                            decoration: const InputDecoration(labelText: '币种'),
                            isExpanded: true,
                            items: [
                              for (final code in PaidCurrency.all)
                                DropdownMenuItem(
                                  value: code,
                                  child: Text(
                                    code,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                            ],
                            onChanged: (value) => setDialogState(
                              () => paidCurrency = changePaymentFxCurrency(
                                paidCurrency,
                                value,
                                rate: fxRateController,
                                base: fxBaseController,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (paidCurrency != PaidCurrency.cny)
                    PaidFxFields(
                      currency: paidCurrency,
                      amountCents: () =>
                          AmountInput.parse(paidController.text).cents,
                      amountChanges: paidController,
                      rateController: fxRateController,
                      baseController: fxBaseController,
                      compact: true,
                    ),
                ],
                const SizedBox(height: 8),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.add_circle_outline),
                  title: const Text('顺延 1 个月'),
                  onTap: () => _renewAsset(
                    asset,
                    AppDateUtils.addCalendarMonths(base, 1),
                    ctx,
                    lease,
                    cashDirection: cashDirection,
                    paidText: paidController.text,
                    showPaidError: (message) =>
                        setDialogState(() => paidError = message),
                    paidCurrency: paidCurrency,
                    fxRateText: fxRateController.text,
                    fxBaseText: fxBaseController.text,
                    operationId: operationId,
                  ),
                ),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.add_circle_outline),
                  title: const Text('顺延 1 年'),
                  onTap: () => _renewAsset(
                    asset,
                    AppDateUtils.addCalendarMonths(base, 12),
                    ctx,
                    lease,
                    cashDirection: cashDirection,
                    paidText: paidController.text,
                    showPaidError: (message) =>
                        setDialogState(() => paidError = message),
                    paidCurrency: paidCurrency,
                    fxRateText: fxRateController.text,
                    fxBaseText: fxBaseController.text,
                    operationId: operationId,
                  ),
                ),
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.calendar_month_outlined),
                  title: const Text('自选日期…'),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: ctx,
                      initialDate: base,
                      firstDate: AppDateUtils.renewalBase(null, DateTime.now()),
                      lastDate: DateTime(
                        base.year >= 2100 ? base.year + 1 : 2100,
                        12,
                        31,
                      ),
                    );
                    if (picked != null && ctx.mounted) {
                      _renewAsset(
                        asset,
                        picked,
                        ctx,
                        lease,
                        cashDirection: cashDirection,
                        paidText: paidController.text,
                        showPaidError: (message) =>
                            setDialogState(() => paidError = message),
                        paidCurrency: paidCurrency,
                        fxRateText: fxRateController.text,
                        fxBaseText: fxBaseController.text,
                        operationId: operationId,
                      );
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _renewAsset(
    AssetBaseData asset,
    DateTime newExpires,
    BuildContext dialogContext,
    CommitAdmissionLease lease, {
    required String? cashDirection,
    required String paidText,
    required ValueChanged<String> showPaidError,
    required String operationId,
    String paidCurrency = PaidCurrency.cny,
    required String fxRateText,
    required String fxBaseText,
  }) async {
    if (_renewing) return;
    final int? paidAmountCents;
    final currency = cashDirection == 'out' ? paidCurrency : PaidCurrency.cny;
    final ({int? baseCents, int? rateMicros}) fx;
    try {
      paidAmountCents = _renewalPaidCents(cashDirection, paidText);
      fx = parsePaymentFx(
        amountCents: paidAmountCents,
        currency: currency,
        rateText: fxRateText,
        baseText: fxBaseText,
      );
    } on ArgumentError catch (error) {
      showPaidError(error.message.toString());
      return;
    }
    _renewing = true;
    final service = ref.read(assetServiceProvider);
    try {
      final notificationAction = await NotificationService.captureActionFor(
        service,
      );
      await service.renewAssetExpiry(
        asset.id,
        newExpires,
        expectedExpiresAt: asset.effectiveUntil,
        cashDirection: cashDirection,
        paidAmountCents: paidAmountCents,
        paidCurrency: paidAmountCents == null ? null : currency,
        paidBaseCents: fx.baseCents,
        fxRateMicros: fx.rateMicros,
        operationId: operationId,
        admissionLease: lease,
      );
      final synced = await attemptNotificationSync(notificationAction.run);
      if (!mounted) return;
      if (dialogContext.mounted) Navigator.of(dialogContext).pop();
      showNotificationFeedback(
        ScaffoldMessenger.of(context),
        savedMessage: '已续至 ${DateFormat('yyyy-MM-dd').format(newExpires)}',
        synced: synced,
        successSuffix: '，提醒已更新',
        action: notificationAction,
      );
      refresh(() {});
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('续期失败：$error')));
      }
    } finally {
      _renewing = false;
    }
  }

  Future<void> _beginEdit() async {
    if (!_isCurrentSession || _editableAsset?.id != widget.assetId) return;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AddAssetPage(
          assetId: widget.assetId,
          sessionGeneration: _detailGeneration,
        ),
      ),
    );
    if (saved == true && mounted && _isCurrentSession) setState(() {});
  }

  Future<void> _updateStatus(String status) async {
    final assetService = ref.read(assetServiceProvider);
    final lease = SessionNotificationAction.captureBusinessLease();
    final epoch = SessionNotificationAction.commitEpoch;
    final generation = epoch.value;
    final notificationAction = await NotificationService.captureActionFor(
      assetService,
    );
    try {
      await assetService.updateAsset(
        AssetBaseCompanion(id: Value(widget.assetId), status: Value(status)),
        operationId: const Uuid().v4(),
        admissionLease: lease,
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('状态更新失败：$error')));
      return;
    }
    final synced = await attemptNotificationSync(notificationAction.run);
    if (!mounted || epoch.value != generation) return;
    setState(() {});
    showNotificationFeedback(
      ScaffoldMessenger.of(context),
      savedMessage: '状态已更新为${_getStatusText(status)}',
      synced: synced,
      action: notificationAction,
    );
  }

  Future<void> _deleteAsset(BuildContext context) async {
    final assetService = ref.read(assetServiceProvider);
    final businessLease = SessionNotificationAction.captureBusinessLease();
    // Bind the notification retry to the intent that opens this confirmation.
    // The business write still owns its own session admission below: a failed
    // notification capture must not block a successful deletion.
    final notificationAction = await NotificationService.captureActionFor(
      assetService,
    );
    if (!mounted || !context.mounted) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除权益'),
        content: const Text('确定要移除这个权益吗？已发生的交易记录仍会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirm != true) return;
    try {
      final deleteOperationId = _pendingDeleteOperationId ??= const Uuid().v4();
      await assetService.deleteAsset(
        widget.assetId,
        operationId: deleteOperationId,
        admissionLease: businessLease,
      );
      _pendingDeleteOperationId = null;
    } on ExpiredBusinessIntent {
      if (!mounted || !context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('会话已变更，此删除操作已失效；请重新打开并确认')));
      return;
    }
    final synced = await attemptNotificationSync(notificationAction.run);
    if (!mounted || !context.mounted) return;
    showNotificationFeedback(
      ScaffoldMessenger.of(context),
      savedMessage: '权益已删除',
      synced: synced,
      action: notificationAction,
    );
    context.pop();
  }
}

class _EquityWaves extends CustomPainter {
  const _EquityWaves();
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = Colors.white.withValues(alpha: .12)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final w = size.width, h = size.height;
    for (var i = 0; i < 11; i++) {
      final top = h * .42 + i * 6;
      canvas.drawPath(
        Path()
          ..moveTo(.3 * w, h + 5)
          ..cubicTo(w * .66, h * 1.1, w * .7, top, w * 1.04, top),
        pen,
      );
    }
  }

  @override
  bool shouldRepaint(_EquityWaves oldDelegate) => false;
}
