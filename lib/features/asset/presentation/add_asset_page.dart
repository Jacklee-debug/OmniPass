import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../app/theme.dart';
import '../../../core/constants/asset_types.dart';
import '../../../core/constants/catalog_constants.dart';
import '../../../core/constants/item_types.dart';
import '../../../core/constants/currency.dart';
import '../../../core/widgets/app_dropdown.dart';
import '../../../core/constants/subscription_billing_cycle.dart';
import '../../../services/equity_catalog_service.dart';
import '../../../app/providers.dart';
import '../../../core/feedback/catalog_feedback_ui.dart';
import '../../../core/money/amount_input.dart';
import '../../../core/utils/date_utils.dart';
import '../../../services/notification_service.dart';
import '../../../services/session_notification_action.dart';
import '../../../core/widgets/notification_feedback.dart';
import '../../../database/app_database.dart';
import '../../../services/asset_service.dart';
import 'paid_fx_fields.dart';
import '../../../core/constants/item_fields.dart';
import 'equity_layout.dart';
import 'item_editor.dart';

part 'add_asset_edit.dart';

class AddAssetPage extends ConsumerStatefulWidget {
  const AddAssetPage({super.key, this.assetId, this.sessionGeneration});

  final int? assetId;
  final int? sessionGeneration;
  @override
  ConsumerState<AddAssetPage> createState() => _AddAssetPageState();
}

class _AddAssetPageState extends ConsumerState<AddAssetPage> {
  final _formKey = GlobalKey<FormState>();
  AssetDetail? _editingDetail;
  bool _loadingEdit = false;
  bool? _contactExpanded;
  String? _editLoadError;
  late final CommitAdmissionLease _editLease;
  late final int _editGeneration;
  String? _initialTypeSignature;
  final _accountController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();

  void _refreshEdit(VoidCallback change) => setState(change);

  String get _typeSignature => jsonEncode([
    _currentCategory,
    _subCategory,
    _items.map((item) => [item.type, item.renewCycle]).toList(),
  ]);

  String? _selectedPlatformId;
  String _customPlatformName = '';
  int? _customMerchantTypeId;
  List<PlatformCategoryData> _merchantTypes = const [];
  String _categoryId = 'other';

  /// A1-2：一次保存一个 operationId；重试（页面不重建）沿用同一个，
  /// 成功后再换新的，避免把下一次「再买一张」误判成重放。
  String _saveOperationId = const Uuid().v4();
  String? _subCategory;
  final List<_ItemDraft> _items = [];

  final _scrollController = ScrollController();
  final _assetNameController = TextEditingController();
  final _remarkController = TextEditingController();
  DateTime _openDate = AppDateUtils.now();
  DateTime? _expireDate;
  bool _isPermanent = true;
  bool _recordInitialPurchase = false;
  DateTime? _initialExpiry;
  DateTime? _initialOpenDate;
  String _initialItemsSignature = '';
  // 订阅契约由明确的权益语义和服务条目的续费设置决定。
  final _agreedPriceController = TextEditingController();
  final _renewPriceController = TextEditingController();
  final _originalPriceController = TextEditingController();
  // 实付与每期约定价独立保存金额和币种。
  final _paidNowController = TextEditingController();
  final _fxRateController = TextEditingController();
  final _fxBaseController = TextEditingController();
  String? _cashDirection = 'out';
  String _paidCurrency = PaidCurrency.cny;
  String _billingCycle = 'monthly';

  /// 订阅定价币种：跟随商户（ChatGPT=USD 等），可在页面上改。
  /// 只影响约定价/续费价/原价的显示与记录口径，不参与人民币合计。
  String _priceCurrency = PaidCurrency.cny;
  bool _priceCurrencyTouched = false;

  /// 权益类型默认按商户类型收窄；用户可临时展开全部 42 种。
  bool _showAllVarieties = false;
  bool _autoRenew = false;
  bool _renewalChanged = false;
  bool _isLoading = false;
  bool _nameTouched = false;
  String? _merchantCategoryName;
  List<String> _varietyOptions = const [];
  List<Merchant> _merchants = [];
  final Map<String, List<String>> _itemNameOptions = {};
  int _merchantRequest = 0;
  int _varietiesRequest = 0;
  late String _pristineItemsSignature;
  int _templateRequest = 0;
  bool _selectingVariety = false;

  @override
  void initState() {
    super.initState();
    // 懒加载会话管理器会推进会话代次。先装配依赖再为本次新建捕获租约，
    // 外部编辑入口传来的旧代次仍须按原值核验。
    ref.read(assetServiceProvider);
    _editGeneration =
        widget.sessionGeneration ?? SessionNotificationAction.commitEpoch.value;
    _editLease = SessionNotificationAction.commitEpoch.capture(_editGeneration);
    SessionNotificationAction.generationChanges.addListener(
      _onEditSessionChanged,
    );
    _pristineItemsSignature = _itemsSignature;
    if (widget.assetId != null &&
        _editGeneration != SessionNotificationAction.commitEpoch.value) {
      _editLoadError = '会话已变更，请重新打开编辑';
      return;
    }
    _loadItemNames();
    _loadMerchantTypes();
    if (widget.assetId != null) {
      _loadingEdit = true;
      _loadEditingAsset();
    }
  }

  void _onEditSessionChanged() {
    if (mounted &&
        _editGeneration != SessionNotificationAction.commitEpoch.value) {
      setState(() {
        _itemNameOptions.clear();
        // 新建草稿仍可查看，提交始终复核原租约；编辑已有权益时隐藏旧账户资料。
        if (widget.assetId != null) {
          _editLoadError = '会话已变更，请重新打开编辑';
        }
      });
    }
  }

  /// 旧场景 key（shopping/entertainment/service…）→ 当前主分类 key。
  /// `varietySceneKeys` 与 `categorySceneKeys` 仍使用旧 key，
  /// 创建分支必须归一化，否则音视频会员等会被误建成积分资产。
  static const Map<String, String> _legacySceneToCategory = {
    'shopping': 'daily',
    'food': 'daily',
    'entertainment': 'media',
    'service': 'tools',
    'life': 'housing',
    'health': 'benefits',
    'education': 'digital',
    'pet': 'other',
  };

  bool get _effectiveAutoRenew {
    final services = _items.where(
      (item) => isSubscriptionServiceItemType(item.type),
    );
    return services.isEmpty
        ? _autoRenew
        : services.any((item) => item.autoRenew);
  }

  String get _currentCategory =>
      _legacySceneToCategory[_categoryId] ?? _categoryId;

  String _assetTypeFor() {
    final old = _editingDetail;
    // A supplementary counter or a bill never cancels an existing contract.
    if (old != null &&
        old.asset.subCategory == _subCategory &&
        old.extension is AssetSubscriptionData) {
      return AssetTypes.subscription;
    }
    if (_editingDetail != null && _typeSignature == _initialTypeSignature) {
      return _editingDetail!.asset.assetType;
    }
    return assetTypeForItemProfile(
      _items.map((item) => canonicalItemType(item.type)),
      variety: _subCategory,
      hasRecurringService: _items.any(
        (item) =>
            isSubscriptionServiceItemType(item.type) &&
            item.renewCycle != 'none',
      ),
    );
  }

  String get _itemsSignature => jsonEncode(
    _items
        .map(
          (item) => [
            item.type,
            item.name.text,
            item.total.text,
            item.current.text,
            item.expiresAt?.toIso8601String(),
            item.startAt?.toIso8601String(),
            item.termInherited,
            item.state,
            item.billingDay,
            item.dueDay,
            item.unit,
            item.renewCycle,
            item.autoRenew,
          ],
        )
        .toList(),
  );

  /// 商户类型只在建档时用一次，缓存起来避免 build 里反复查库
  /// （查询次数被真机与测试共同依赖，不能每次重建都打一次）。
  Future<void> _loadMerchantTypes() async {
    final cats = await ref
        .read(assetServiceProvider)
        .getAllPlatformCategories();
    if (!mounted) return;
    setState(() {
      _merchantTypes = cats;
      if (_customMerchantTypeId == null && cats.isNotEmpty) {
        final fallback = cats.firstWhere(
          (c) => c.name == '其他',
          orElse: () => cats.first,
        );
        _customMerchantTypeId = fallback.id;
        if (_selectedPlatformId == 'custom') {
          _merchantCategoryName = fallback.name;
        }
      }
    });
  }

  /// 商户没配模板时用分类清单里的默认模板（软件订阅→服务期按月等）。
  List<_ItemDraft> _defaultDraftsFor(String variety) {
    final defaults = catalogDefaultTemplatesFor(
      variety,
      merchantName: _merchantNameFor(),
    );
    if (defaults.isEmpty) return [];
    return [
      for (final tpl in defaults)
        _ItemDraft(type: tpl.type, name: tpl.name)
          ..unit = tpl.unit
          ..renewCycle = tpl.renewCycle
          ..autoRenew = tpl.autoRenew,
    ];
  }

  Future<void> _selectVariety(String variety) async {
    if (_isLoading || _selectingVariety || variety == _subCategory) return;
    final request = ++_templateRequest;
    setState(() => _selectingVariety = true);
    try {
      await _applyVariety(variety, request);
    } catch (error) {
      if (mounted && request == _templateRequest) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('切换类型失败：$error')));
      }
    } finally {
      if (mounted) {
        setState(() => _selectingVariety = false);
      }
    }
  }

  Future<void> _applyVariety(String variety, int request) async {
    final merchantName = _merchantNameFor();
    final id = _merchantIdFor();
    final catalog = id == null
        ? const MerchantEquityCatalog({})
        : await ref
              .read(catalogServiceProvider)
              .merchantCatalogFor(
                id,
                merchantName,
                knownMerchants: {for (final m in _merchants) m.id: m.name},
              );
    final templates = catalog.needsLegacyConfirmation
        ? const <String, List<EquityItemTemplate>>{}
        : catalog.templates;
    if (!mounted ||
        request != _templateRequest ||
        merchantName != _merchantNameFor()) {
      return;
    }
    // 商户显式给过该类型的模板（哪怕是空列表）就尊重商户：空列表 = 用户
    // 明确清空过，不能拿清单默认模板顶回去。
    final hasMerchantTemplate = templates.containsKey(variety);
    final list = templates[variety] ?? const <EquityItemTemplate>[];
    var replace = true;
    if (_itemsSignature != _pristineItemsSignature) {
      final incoming = hasMerchantTemplate
          ? list.map((e) => e.name)
          : catalogDefaultTemplatesFor(
              variety,
              merchantName: merchantName,
            ).map((e) => e.name);
      final decision = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('切换权益类型'),
          content: SingleChildScrollView(
            child: Text(
              '${_subCategory ?? '未标注'} → $variety\n\n现有条目  ${_items.map((e) => e.name.text).join('、')}\n模板条目  ${incoming.isEmpty ? '无' : incoming.join('、')}\n\n保留可沿用原数量、单位和期限。替换会移除现有条目，历史流水保留。',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('替换条目'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('保留现有条目'),
            ),
          ],
        ),
      );
      if (decision == null) return;
      replace = decision;
    }
    if (!mounted ||
        request != _templateRequest ||
        merchantName != _merchantNameFor()) {
      return;
    }
    final oldItems = replace ? List<_ItemDraft>.of(_items) : <_ItemDraft>[];
    // 场景由权益类型决定；通用形态（会员卡/储值/次卡/券包/积分）按
    // 「该商户历史 → 商户类型默认场景 → 其他」解析，用户不选。
    final learnedScene = await ref
        .read(catalogServiceProvider)
        .learnedSceneOf(merchantName);
    if (!mounted ||
        request != _templateRequest ||
        merchantName != _merchantNameFor()) {
      return;
    }
    final scene = EquityCatalogService.resolveSceneFor(
      variety: variety,
      merchantTypeName: _merchantCategoryName,
      learnedSceneId: learnedScene,
      merchantName: merchantName,
    );
    setState(() {
      _subCategory = variety;
      _categoryId = scene;
      if (replace) {
        _items
          ..clear()
          ..addAll(
            list.isEmpty
                ? (hasMerchantTemplate ? [] : _defaultDraftsFor(variety))
                : list.map(
                    (tpl) => _ItemDraft(type: tpl.type, name: tpl.name)
                      ..unit = tpl.unit
                      ..renewCycle = tpl.cycleFor(variety)
                      ..total.text = tpl.baseline,
                  ),
          );
        if (widget.assetId == null) {
          final services = _items
              .where((d) => isSubscriptionServiceItemType(d.type))
              .toList();
          _billingCycle =
              services.length == 1 && services.single.renewCycle != 'none'
              ? services.single.renewCycle
              : 'monthly';
          _autoRenew = false;
        }
        _pristineItemsSignature = _itemsSignature;
        // 商户模板里的条目名也要出现在「条目名称」下拉里，
        // 否则切完权益类型，下拉里找不到刚带出来的名字。
        for (final tpl in list) {
          final names = _itemNameOptions[tpl.type] ?? <String>[];
          if (!names.contains(tpl.name)) names.add(tpl.name);
          _itemNameOptions[tpl.type] = names;
        }
      }
    });
    _autoNameFrom(merchantName);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final item in oldItems) {
        item.dispose();
      }
    });
  }

  @override
  void dispose() {
    SessionNotificationAction.generationChanges.removeListener(
      _onEditSessionChanged,
    );
    for (final item in _items) {
      item.dispose();
    }
    _scrollController.dispose();
    _assetNameController.dispose();
    _remarkController.dispose();
    _accountController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _fxRateController.dispose();
    _fxBaseController.dispose();
    _agreedPriceController.dispose();
    _renewPriceController.dispose();
    _originalPriceController.dispose();
    _paidNowController.dispose();
    super.dispose();
  }

  /// 本次实付（分）：留空=未知，免费=0，其余走 AmountInput（契约 4.x）。
  int? _paidNowCents() {
    if (_cashDirection == 'none') return 0;
    if (_cashDirection != 'out') return null;
    final parsed = AmountInput.parse(_paidNowController.text);
    return parsed.isValid ? parsed.cents : null;
  }

  Future<void> _inferCategory(
    Merchant merchant,
    int request, {
    bool updateScene = true,
  }) async {
    final pcId = merchant.platformCategoryId;
    // 分类恒存（品种查询依赖）
    final allCats = await ref
        .read(assetServiceProvider)
        .getAllPlatformCategories();
    if (!mounted ||
        request != _merchantRequest ||
        _merchantIdFor() != merchant.id) {
      return;
    }
    final matched = pcId == null
        ? <PlatformCategoryData>[]
        : allCats.where((c) => c.id == pcId).toList();
    // 系统预置商户（userId 为空）以清单为准：老库里 ChatGPT/阿里云服务器
    // 被记成出行类的，按下标清单纠正，避免下拉列出里程、机场贵宾这类无关项。
    final seedType = merchant.userId == null
        ? catalogMerchantTypeForName(merchant.name)
        : null;
    _merchantCategoryName =
        seedType ?? (matched.isEmpty ? null : matched.first.name);
    // 自定义名称匹配只复用行业推荐，不覆盖用户已选择的场景。
    if (!updateScene) return;
    // 0) 学习库：该商户用过的场景优先
    final learned = await ref
        .read(catalogServiceProvider)
        .learnedSceneOf(merchant.name);
    if (!mounted ||
        request != _merchantRequest ||
        _merchantIdFor() != merchant.id) {
      return;
    }
    if (learned != null) {
      if (mounted) {
        setState(() => _categoryId = learned);
      }
      return;
    }
    if (pcId == null) return;
    // 1) 自定义行业「默认场景」优先
    final defaultCat = matched.isEmpty
        ? null
        : matched.first.defaultAssetCategory;
    if (defaultCat != null) {
      if (mounted) setState(() => _categoryId = defaultCat);
      return;
    }
    // 2) 知识库：商户类型名 → 常见场景（取第一个，可手动改）
    if (matched.isNotEmpty) {
      final sceneKeys = EquityCatalogService.sceneKeysForCategory(
        matched.first.name,
      );
      if (sceneKeys.isNotEmpty) {
        if (mounted) setState(() => _categoryId = sceneKeys.first);
        return;
      }
    }
    // Database row IDs have no industry meaning. Unknown legacy rows use other.
    if (mounted) setState(() => _categoryId = 'other');
  }

  @override
  Widget build(BuildContext context) {
    if (_loadingEdit || _editLoadError != null) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.assetId == null ? '添加权益' : '编辑权益')),
        body: Center(
          child: _loadingEdit
              ? const CircularProgressIndicator()
              : Text(_editLoadError!),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.assetId == null ? '添加权益' : '编辑权益')),
      // 键盘弹出时把「保存」抬到键盘上方，否则填到一半点不到按钮。
      bottomNavigationBar: AnimatedPadding(
        duration: const Duration(milliseconds: 120),
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Align(
              heightFactor: 1,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  OutlinedButton(
                    onPressed: _isLoading || _selectingVariety
                        ? null
                        : () => Navigator.maybePop(context),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 12),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 240),
                      child: SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.primaryBlue,
                            foregroundColor: Colors.white,
                          ),
                          key: const ValueKey('save-asset'),
                          onPressed: _isLoading || _selectingVariety
                              ? null
                              : _save,
                          child: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : Text(
                                  _selectingVariety ? '正在切换类型…' : '保存',
                                  style: const TextStyle(fontSize: 16),
                                ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      body: AbsorbPointer(
        absorbing: _isLoading || _selectingVariety,
        child: Form(
          key: _formKey,
          child: Scrollbar(
            controller: _scrollController,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scrollController,
              padding: const EdgeInsets.all(16),
              child: EquityColumns(
                preview: [_assetPreview()],
                compactRight: [
                  EquityPanel([
                    ExpansionTile(
                      // A PageStorageKey here also scopes the child text scroll
                      // offsets, which cannot share the tile's boolean state.
                      key: const ValueKey('optional-contact'),
                      initiallyExpanded:
                          _contactExpanded ??
                          (MediaQuery.sizeOf(context).width >= 600 ||
                              [
                                _accountController,
                                _phoneController,
                                _emailController,
                                _remarkController,
                              ].any((field) => field.text.isNotEmpty)),
                      onExpansionChanged: (expanded) =>
                          _contactExpanded = expanded,
                      tilePadding: EdgeInsets.zero,
                      title: _sectionTitle('账号与联系信息'),
                      children: [..._contactFields(), _remarks()],
                    ),
                  ]),
                ],
                left: [
                  EquityPanel([
                    _sectionTitle('权益信息'),
                    if (_merchantCategoryName != null)
                      Text(
                        _merchantCategoryName!,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(height: 8),
                    FieldPair(
                      _buildPlatformSelector(),
                      SizedBox(
                        height: 50,
                        child: AppDropdownFormField<String>(
                          // Recreate the field after success or failure so its
                          // displayed value always matches the savable selection.
                          key: ValueKey((_subCategory, _selectingVariety)),
                          initialValue: _subCategory,
                          decoration: _inputDecoration('权益类型'),
                          style: Theme.of(context).textTheme.bodyLarge,
                          isExpanded: true,
                          isDense: true,
                          hint: Text('请选择权益类型', style: _hintStyle),
                          items: [
                            for (final option in _varietyOptions)
                              DropdownMenuItem(
                                value: option,
                                child: Text(option),
                              ),
                          ],
                          onChanged: (v) async {
                            if (v != null) await _selectVariety(v);
                          },
                        ),
                      ),
                      minPairWidth: 460,
                    ),
                    // 清单锁死：选不到时走邮件反馈，不提供自建入口。
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 6,
                      children: [
                        TextButton(
                          onPressed: () => showCatalogFeedbackDialog(
                            context,
                            layer: '权益类型',
                          ),
                          child: const Text(
                            '没有合适的？告诉我们',
                            style: TextStyle(
                              fontSize: 14,
                              color: AppTheme.primaryBlue,
                            ),
                          ),
                        ),
                        if (!_showAllVarieties && _merchantNameFor().isNotEmpty)
                          TextButton(
                            key: const ValueKey('show-all-varieties'),
                            onPressed: () {
                              setState(() => _showAllVarieties = true);
                              _loadVarieties(_merchantNameFor());
                            },
                            child: const Text('查看全部权益类型'),
                          ),
                      ],
                    ),
                    if (!_showAllVarieties && _varietyOptions.length >= 10)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '这个商户的类型偏宽：可到「商户管理」把它的商户类型改准，下次就只列相关的几项。',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTheme.textSecondary,
                          ),
                        ),
                      ),
                    const SizedBox(height: 4),
                    SizedBox(
                      height: 50,
                      child: TextFormField(
                        style: Theme.of(context).textTheme.bodyLarge,
                        controller: _assetNameController,
                        onChanged: (_) => _nameTouched = true,
                        decoration: _inputDecoration('权益名称（默认=商户+权益类型）'),
                        validator: (v) =>
                            v == null || v.trim().isEmpty ? '请输入权益名称' : null,
                      ),
                    ),
                  ]),
                  EquityPanel([
                    Row(
                      children: [
                        Expanded(child: _sectionTitle('权益条目明细')),
                        TextButton.icon(
                          onPressed: () => _editDraft(),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('添加条目'),
                        ),
                      ],
                    ),
                    if (_items.isEmpty) const Text('可仅保存资料。若有余额、次数或服务期，请添加条目。'),
                    if (_subCategory == '云资源') const Text('按租期选服务权益，按小时扣减选时长。'),
                    if (_subCategory == '软件订阅')
                      const Text('加购的 Credits 或 Token 可另加使用额度。'),
                    if (_subCategory == 'API 额度')
                      const Text('按次扣减选次数，预付金额请选储值预存卡。'),
                    for (var i = 0; i < _items.length; i++) _buildItemCard(i),
                  ]),
                  EquityPanel([
                    _sectionTitle('权益有效期'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _buildDatePicker(
                            '开始日期',
                            _openDate,
                            (d) => setState(() => _openDate = d!),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _buildDatePicker(
                            '到期日期',
                            _isPermanent ? null : _expireDate,
                            (_) {},
                            placeholder: _isPermanent ? '永久有效' : null,
                            onTap: _pickExpiryDate,
                          ),
                        ),
                      ],
                    ),
                    if (_assetTypeFor() == 'subscription') ...[
                      const SizedBox(height: 16),
                      _sectionTitle('订阅信息'),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: SizedBox(
                              height: 50,
                              child: TextFormField(
                                style: Theme.of(context).textTheme.bodyLarge,
                                controller: _agreedPriceController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: _inputDecoration(
                                  '每期约定价（$_priceCurrency）',
                                  hint: '留空为未知',
                                ),
                                validator: (v) =>
                                    AmountInput.parse(v ?? '').error,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: SizedBox(
                              height: 50,
                              child: DropdownButtonFormField<String>(
                                key: ValueKey(_billingCycle),
                                initialValue: _billingCycle,
                                decoration: _inputDecoration('付费周期'),
                                style: Theme.of(context).textTheme.bodyLarge,
                                isExpanded: true,
                                isDense: true,
                                items: [
                                  for (final cycle
                                      in SubscriptionBillingCycle.values)
                                    DropdownMenuItem(
                                      value: cycle.name,
                                      child: Text(cycle.label),
                                    ),
                                ],
                                onChanged: (v) => setState(
                                  () => _billingCycle = v ?? 'monthly',
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: SizedBox(
                              height: 50,
                              child: DropdownButtonFormField<String>(
                                key: ValueKey('contract-$_priceCurrency'),
                                initialValue: _priceCurrency,
                                decoration: _inputDecoration('定价币种'),
                                style: Theme.of(context).textTheme.bodyLarge,
                                isExpanded: true,
                                isDense: true,
                                items: [
                                  for (final code in PaidCurrency.all)
                                    DropdownMenuItem(
                                      value: code,
                                      child: Text(
                                        code,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodyLarge,
                                      ),
                                    ),
                                ],
                                onChanged: (v) {
                                  if (v == null) return;
                                  setState(() {
                                    _priceCurrency = v;
                                    _priceCurrencyTouched = true;
                                    // 实付还没填时跟着定价币种走（多半是同一笔货币）；
                                    // 已经填了就尊重用户的选择，不悄悄改。
                                    if (_paidNowController.text
                                        .trim()
                                        .isEmpty) {
                                      _paidCurrency =
                                          PaidCurrency.isSupported(v)
                                          ? v
                                          : PaidCurrency.cny;
                                    }
                                  });
                                },
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 3,
                            child: Text(
                              '定价币种仅属于本项订阅；约定价、续费价、原价不折算人民币',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppTheme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: SizedBox(
                              height: 50,
                              child: TextFormField(
                                style: Theme.of(context).textTheme.bodyLarge,
                                controller: _renewPriceController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: _inputDecoration(
                                  '续费参考价（$_priceCurrency，可选）',
                                ),
                                validator: (v) =>
                                    AmountInput.parse(v ?? '').error,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: SizedBox(
                              height: 50,
                              child: TextFormField(
                                style: Theme.of(context).textTheme.bodyLarge,
                                controller: _originalPriceController,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: _inputDecoration(
                                  '原价（$_priceCurrency，可选）',
                                ),
                                validator: (v) =>
                                    AmountInput.parse(v ?? '').error,
                              ),
                            ),
                          ),
                        ],
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('自动续费'),
                        value: _effectiveAutoRenew,
                        onChanged: (v) => setState(() {
                          _renewalChanged = true;
                          _autoRenew = v;
                          for (final item in _items.where(
                            (item) => isSubscriptionServiceItemType(item.type),
                          )) {
                            item.autoRenew = v;
                          }
                        }),
                      ),
                    ],
                    const SizedBox(height: 16),
                  ]),
                  if (widget.assetId == null)
                    EquityPanel([
                      _sectionTitle('登记方式'),
                      const SizedBox(height: 12),
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('已有权益')),
                          ButtonSegment(value: true, label: Text('本次购买')),
                        ],
                        selected: {_recordInitialPurchase},
                        showSelectedIcon: false,
                        onSelectionChanged: (s) =>
                            setState(() => _recordInitialPurchase = s.single),
                      ),
                      const SizedBox(height: 12),
                      if (_recordInitialPurchase)
                        _buildPaymentFields()
                      else
                        const Text('只登记当前持有情况，不补记购买流水。'),
                    ]),
                ],
                right: [
                  EquityPanel([_sectionTitle('账号与联系信息'), ..._contactFields()]),
                  _review(),
                  EquityPanel([_remarks()]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _contactFields() => [
    const SizedBox(height: 8),
    TextFormField(
      key: const ValueKey('asset-account'),
      controller: _accountController,
      decoration: _inputDecoration('登录账号 / 卡号（可选）'),
    ),
    const SizedBox(height: 12),
    TextFormField(
      key: const ValueKey('asset-phone'),
      controller: _phoneController,
      keyboardType: TextInputType.phone,
      decoration: _inputDecoration('绑定手机（可选）'),
    ),
    const SizedBox(height: 12),
    TextFormField(
      key: const ValueKey('asset-email'),
      controller: _emailController,
      keyboardType: TextInputType.emailAddress,
      decoration: _inputDecoration('绑定邮箱（可选）'),
    ),
    const SizedBox(height: 16),
  ];
  Widget _remarks() => SizedBox(
    height: 50,
    child: TextFormField(
      style: Theme.of(context).textTheme.bodyLarge,
      controller: _remarkController,
      decoration: _inputDecoration('备注（可选）'),
      maxLines: 1,
    ),
  );

  Widget _assetPreview() => ListenableBuilder(
    listenable: Listenable.merge([
      _assetNameController,
      for (final d in _items) d.current,
    ]),
    builder: (context, _) {
      final d = _items.length == 1 ? _items.first : null;
      final expiry = d?.termInherited == true
          ? (_isPermanent ? null : _expireDate)
          : d?.expiresAt;
      final term = d != null && isSubscriptionServiceItemType(d.type);
      final merchant = _merchantNameFor();
      return EquitySummary(
        caption:
            '${merchant.isEmpty ? '选择商户' : merchant} · ${_subCategory ?? '选择类型'}',
        title: _assetNameController.text.trim().isEmpty
            ? '权益预览'
            : _assetNameController.text.trim(),
        note: d == null
            ? '权益条目'
            : term
            ? '服务截止日'
            : itemFields(d.type).current,
        value: d == null
            ? (_items.isEmpty ? '仅资料' : '${_items.length} 项')
            : term
            ? (expiry == null
                  ? (d.state == 'permanent' ? '永久有效' : '未设置')
                  : _formatDate(expiry))
            : d.current.text.trim().isEmpty
            ? '待填写'
            : '${d.current.text.trim()} ${_draftUnit(d)}',
      );
    },
  );

  Widget _review() {
    final original = _editingDetail;
    return EquityReview(original == null ? '保存前核对' : '修改核对', [
      if (original != null) ...[
        ('原权益类型', original.asset.subCategory ?? '未标注'),
        ('目标类型', _subCategory ?? '未标注'),
        (
          '保留旧条目',
          '${_items.where((i) => i.id != null).length} / ${original.items.length}',
        ),
        ('历史流水', '保留'),
      ] else ...[
        ('登记方式', _recordInitialPurchase ? '本次购买' : '已有权益'),
        (
          '本次支付',
          !_recordInitialPurchase
              ? '不记录'
              : _cashDirection == 'out'
              ? '支出'
              : _cashDirection == 'none'
              ? '无现金变动'
              : '待核对',
        ),
      ],
      if (_assetTypeFor() == 'subscription') ('约定币种', _priceCurrency),
      for (final d in _items)
        (
          '条目',
          isSubscriptionServiceItemType(d.type)
              ? '服务权益'
              : '${itemTypeLabel(d.type) ?? d.type} · ${_draftUnit(d)}',
        ),
    ]);
  }

  Widget _buildPaymentFields() => widget.assetId != null
      ? const SizedBox.shrink()
      : Column(
          children: [
            // 是否花钱独占一行；金额与币种另起一行，避免三格挤在 360 宽里。
            SizedBox(
              height: 50,
              child: DropdownButtonFormField<String>(
                initialValue: _cashDirection ?? 'unknown',
                decoration: _inputDecoration('本次是否花钱'),
                style: Theme.of(context).textTheme.bodyLarge,
                isExpanded: true,
                isDense: true,
                items: const [
                  DropdownMenuItem(value: 'out', child: Text('花钱开通/续费')),
                  DropdownMenuItem(value: 'none', child: Text('免费/赠送')),
                  DropdownMenuItem(value: 'unknown', child: Text('稍后确认')),
                ],
                onChanged: (v) =>
                    setState(() => _cashDirection = v == 'unknown' ? null : v),
              ),
            ),
            if (_cashDirection == 'out') ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: SizedBox(
                      height: 50,
                      child: TextFormField(
                        controller: _paidNowController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: _inputDecoration(
                          _paidCurrency == PaidCurrency.cny
                              ? '本次实付(元)'
                              : '本次实付($_paidCurrency)',
                          hint: '0.00',
                        ),
                        validator: (v) {
                          final parsed = AmountInput.parse(v ?? '');
                          if (parsed.isEmpty) return null;
                          return parsed.isValid ? null : parsed.error;
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: SizedBox(
                      height: 50,
                      child: DropdownButtonFormField<String>(
                        initialValue: _paidCurrency,
                        decoration: _inputDecoration('币种'),
                        style: Theme.of(context).textTheme.bodyLarge,
                        isExpanded: true,
                        isDense: true,
                        items: [
                          for (final code in PaidCurrency.all)
                            DropdownMenuItem(
                              value: code,
                              child: Text(
                                code,
                                style: Theme.of(context).textTheme.bodyLarge,
                              ),
                            ),
                        ],
                        onChanged: (v) => setState(
                          () => _paidCurrency = changePaymentFxCurrency(
                            _paidCurrency,
                            v,
                            rate: _fxRateController,
                            base: _fxBaseController,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (_cashDirection == 'out' && _paidCurrency != PaidCurrency.cny)
              PaidFxFields(
                currency: _paidCurrency,
                amountCents: _paidNowCents,
                amountChanges: _paidNowController,
                rateController: _fxRateController,
                baseController: _fxBaseController,
              ),
            const SizedBox(height: 10),
          ],
        );

  Widget _buildItemCard(int i) {
    final d = _items[i];
    final service = isSubscriptionServiceItemType(d.type);
    final unit = _draftUnit(d);
    final expiry = d.termInherited && d.type != 'debt'
        ? (_isPermanent ? null : _expireDate)
        : d.expiresAt;
    return Column(
      key: ObjectKey(d),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 24),
        Row(
          children: [
            ItemBadge(d.type),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                itemTypeLabel(d.type) ?? d.type,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            IconButton(
              tooltip: '编辑条目',
              onPressed: () => _editDraft(d),
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
            IconButton(
              tooltip: '移除条目',
              onPressed: () => _removeDraft(d),
              icon: const Icon(Icons.remove_circle_outline, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _itemNameField(i),
        const SizedBox(height: 12),
        if (!service) ...[
          if (d.type == 'usage_quota' && d.id == null) ...[
            DropdownButtonFormField<String>(
              initialValue: quotaUnits.contains(unit) ? unit : null,
              decoration: _inputDecoration('计量单位'),
              validator: (s) => s == null ? '请选择单位' : null,
              items: [
                for (final u in quotaUnits)
                  DropdownMenuItem(value: u, child: Text(u)),
              ],
              onChanged: (s) => setState(() {
                if (d.unit.isNotEmpty && s != d.unit) {
                  d.current.clear();
                  d.total.clear();
                }
                d.unit = s!;
              }),
            ),
            const SizedBox(height: 12),
          ],
          FieldPair(_quantity(d, true), _quantity(d, false)),
        ],
        if (_expireDate != null &&
            !_isPermanent &&
            d.type != 'debt' &&
            d.expiresAt == null &&
            d.state == null)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('跟随权益有效期'),
            value: d.termInherited,
            onChanged: (v) => setState(() => d.termInherited = v!),
          ),
        TextButton.icon(
          style: TextButton.styleFrom(alignment: Alignment.centerLeft),
          icon: const Icon(Icons.event_outlined, size: 17),
          onPressed: () => _editDraft(d),
          label: Text(
            '${d.termInherited && d.type != 'debt' ? '跟随权益 · ' : ''}${expiry != null
                ? _formatDate(expiry)
                : d.state == 'permanent'
                ? '永久有效'
                : '设置期限'}${service ? ' · ${itemRenewalCycles[d.renewCycle] ?? d.renewCycle}' : ''}',
          ),
        ),
      ],
    );
  }

  Widget _quantity(_ItemDraft d, bool primary) {
    final fields = itemFields(d.type);
    final old = _editingDetail?.items.where((e) => e.id == d.id).firstOrNull;
    return TextFormField(
      key: ValueKey((d, primary)),
      controller: primary ? d.current : d.total,
      keyboardType: const TextInputType.numberWithOptions(
        signed: true,
        decimal: true,
      ),
      decoration: _inputDecoration(
        primary ? fields.current : '${fields.reference}（选填）',
      ).copyWith(suffixText: _draftUnit(d), errorMaxLines: 3),
      validator: (s) {
        final value = s?.trim() ?? '';
        if (primary && canonicalItemType(d.type) == 'credit') {
          final current = double.tryParse(value);
          final limit = double.tryParse(d.total.text);
          if (current != null &&
              limit != null &&
              current > limit &&
              (current != old?.current || limit != old?.baseline)) {
            return '不能超过总授信';
          }
        }
        if (old != null &&
            value.isNotEmpty &&
            value ==
                (primary
                    ? itemNumber(old.current)
                    : old.baseline == null
                    ? null
                    : itemNumber(old.baseline!))) {
          return null;
        }
        if (!primary && value.isEmpty && old?.baseline != null) {
          return '原基准不可清空，请核实';
        }
        return itemQuantityError(d.type, value, current: primary);
      },
    );
  }

  Future<void> _removeDraft(_ItemDraft draft) async {
    if ((draft.id != null ||
            draft.current.text.isNotEmpty ||
            draft.total.text.isNotEmpty) &&
        await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text('移除${draft.name.text}？'),
                content: const Text('保存后移除本条目，历史流水保留。'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('移除'),
                  ),
                ],
              ),
            ) !=
            true) {
      return;
    }
    if (!mounted) return;
    setState(() => _items.remove(draft));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      draft.dispose();
    });
  }

  Future<void> _editDraft([_ItemDraft? d]) async {
    final input = await editItemSheet(
      context,
      title: _assetNameController.text.trim().isEmpty
          ? '权益条目'
          : _assetNameController.text,
      subtitle: [_merchantNameFor(), ?_subCategory].join(' · '),
      parentEnd: _isPermanent ? null : _expireDate,
      locked: d?.originalType != null,
      names: _itemNameOptions,
      suggested: switch (_subCategory) {
        '软件订阅' || 'API 额度' => 'usage_quota',
        '云资源' => 'duration',
        '储值预存卡' => 'balance',
        _ => 'times',
      },
      initial: d == null
          ? null
          : ItemInput(
              type: d.type,
              name: d.name.text,
              current: d.current.text,
              baseline: d.total.text,
              unit: _draftUnit(d),
              start: d.startAt,
              end: d.expiresAt,
              inherit: d.termInherited,
              state: d.state,
              billingDay: d.billingDay,
              dueDay: d.dueDay,
              cycle: d.renewCycle,
              autoRenew: d.autoRenew,
            ),
    );
    if (input == null ||
        !mounted ||
        _editGeneration != SessionNotificationAction.commitEpoch.value) {
      return;
    }
    setState(() {
      final target = d ?? _ItemDraft();
      if (isSubscriptionServiceItemType(input.type) &&
          target.autoRenew != input.autoRenew) {
        _renewalChanged = true;
      }
      if (d == null) _items.add(target);
      target
        ..type = input.type
        ..name.text = input.name
        ..total.text = input.baseline
        ..current.text = input.current
        ..unit = input.unit
        ..startAt = input.start
        ..expiresAt = input.end
        ..termInherited = input.inherit
        ..state = input.state
        ..billingDay = input.billingDay
        ..dueDay = input.dueDay
        ..renewCycle = input.cycle ?? 'none'
        ..autoRenew = input.autoRenew;
    });
  }

  Widget _itemNameField(int i) {
    final draft = _items[i];
    final id = canonicalItemType(draft.type);
    final groups = {id: _nameOptions(id).toSet().toList()};
    final known = groups.values.any((names) => names.contains(draft.name.text));
    return SizedBox(
      height: 50,
      child: DropdownButtonFormField<String>(
        key: ValueKey((draft.type, draft.name.text)),
        initialValue: known
            ? draft.name.text
            : (draft.name.text.isEmpty ? null : '__custom__'),
        isExpanded: true,
        isDense: true,
        style: Theme.of(context).textTheme.bodyLarge,
        decoration: _inputDecoration('条目名称'),
        hint: Text('选择条目名称', style: _hintStyle),
        items: [
          // 「自定义名称」放最上面：清单很长，放底部要滚到底才看得到。
          const DropdownMenuItem<String>(
            value: '__new__',
            child: Text(
              '自定义名称…',
              style: TextStyle(fontSize: 14, color: AppTheme.primaryBlue),
            ),
          ),
          for (final entry in groups.entries) ...[
            DropdownMenuItem<String>(
              value: '__type__${entry.key}',
              enabled: false,
              child: Text(
                itemTypeLabel(entry.key) ?? entry.key,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.textTertiary,
                ),
              ),
            ),
            for (final name in entry.value)
              DropdownMenuItem<String>(
                value: name,
                child: Text(name, style: Theme.of(context).textTheme.bodyLarge),
              ),
          ],
          if (draft.name.text.isNotEmpty && !known)
            DropdownMenuItem<String>(
              value: '__custom__',
              child: Text(
                draft.name.text,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            ),
        ],
        onChanged: (v) async {
          if (v == null || v.startsWith('__type__')) return;
          if (v == '__new__') {
            await _addCustomItemFor(i);
            return;
          }
          if (v == '__custom__') return;
          setState(() {
            draft.name.text = v;
          });
        },
      ),
    );
  }

  Future<void> _addCustomItemFor(int i) async {
    final type = _items[i].type;
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${itemTypeLabel(type) ?? type} 的名称'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '条目名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (name == null || name.isEmpty) return;
    setState(() {
      _items[i]
        ..type = type
        ..name.text = name;
    });
  }

  void _resetTemplateForMerchant() {
    _subCategory = null;
    if (_itemsSignature != _pristineItemsSignature) return;
    final old = _items.toList();
    _items.clear();
    _pristineItemsSignature = _itemsSignature;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final item in old) {
        item.dispose();
      }
    });
  }

  Widget _buildPlatformSelector() {
    return FutureBuilder<List<Merchant>>(
      future: ref.read(assetServiceProvider).getAllMerchants(),
      builder: (context, snapshot) {
        final merchants = List<Merchant>.of(snapshot.data ?? _merchants);
        final original = _editingDetail?.merchant;
        if (original != null && !merchants.any((m) => m.id == original.id)) {
          merchants.add(original);
        }
        _merchants = merchants;
        final duplicates = duplicateMerchantNames(merchants.map((m) => m.name));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _selectedPlatformId,
              decoration: _inputDecoration('选择商户', hint: '请选择或输入'),
              style: Theme.of(context).textTheme.bodyLarge,
              isExpanded: true,
              isDense: true,
              items: [
                ...merchants.map(
                  (m) => DropdownMenuItem(
                    value: m.id.toString(),
                    child: Text(
                      merchantChoiceLabel(
                        m.name,
                        id: m.id,
                        system: m.userId == null,
                        duplicates: duplicates,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const DropdownMenuItem(
                  value: 'custom',
                  child: Text(
                    '✏️ 自定义商户',
                    style: TextStyle(color: AppTheme.primaryBlue),
                  ),
                ),
              ],
              onChanged: (v) {
                if (v == null) return;
                final request = ++_merchantRequest;
                ++_templateRequest;
                ++_varietiesRequest;
                if (v == 'custom') {
                  setState(() {
                    _selectedPlatformId = 'custom';
                    _customPlatformName = '';
                    if (widget.assetId == null) _categoryId = 'other';
                    _merchantCategoryName = null;
                    if (widget.assetId == null) _resetTemplateForMerchant();
                    if (widget.assetId == null) _varietyOptions = const [];
                    _showAllVarieties = false;
                    if (widget.assetId == null) {
                      _priceCurrency = PaidCurrency.cny;
                      _priceCurrencyTouched = false;
                    }
                  });
                } else {
                  final m = merchants.firstWhere((x) => x.id.toString() == v);
                  setState(() {
                    _selectedPlatformId = v;
                    _customPlatformName = '';
                    if (widget.assetId == null) _resetTemplateForMerchant();
                    _merchantCategoryName = null;
                    if (widget.assetId == null) _varietyOptions = const [];
                    _showAllVarieties = false;
                    _applyMerchantCurrency(m.name, m.currencyUnit);
                    _autoNameFrom(m.name);
                  });
                  () async {
                    await _inferCategory(
                      m,
                      request,
                      updateScene: widget.assetId == null,
                    );
                    if (!mounted || request != _merchantRequest) return;
                    await _loadVarieties(m.name);
                  }();
                }
              },
            ),
            if (_selectedPlatformId == 'custom') ...[
              const SizedBox(height: 12),
              TextFormField(
                style: Theme.of(context).textTheme.bodyLarge,
                decoration: _inputDecoration('输入商户名称'),
                onChanged: (v) {
                  final request = ++_merchantRequest;
                  ++_templateRequest;
                  ++_varietiesRequest;
                  setState(() {
                    _customPlatformName = v;
                    _merchantCategoryName = null;
                    if (widget.assetId == null) _resetTemplateForMerchant();
                    if (widget.assetId == null) _varietyOptions = const [];
                  });
                  _autoNameFrom(v);
                  () async {
                    final id = _merchantIdFor();
                    final matched = _merchants
                        .where((m) => m.id == id)
                        .firstOrNull;
                    if (matched != null) {
                      await _inferCategory(
                        matched,
                        request,
                        updateScene: false,
                      );
                    }
                    if (!mounted || request != _merchantRequest) return;
                    await _loadVarieties(v);
                  }();
                },
                validator: (v) =>
                    _selectedPlatformId == 'custom' &&
                        (v == null || v.trim().isEmpty)
                    ? '请输入商户名称'
                    : null,
              ),
              const SizedBox(height: 12),
              // 商户类型是锁定清单；默认落「其他」，不允许留空。
              DropdownButtonFormField<int>(
                initialValue: _customMerchantTypeId,
                decoration: _inputDecoration('商户类型（必选）'),
                style: Theme.of(context).textTheme.bodyLarge,
                isExpanded: true,
                isDense: true,
                items: [
                  for (final c in _merchantTypes)
                    DropdownMenuItem(value: c.id, child: Text(c.name)),
                ],
                validator: (v) => _selectedPlatformId == 'custom' && v == null
                    ? '请选择商户类型'
                    : null,
                onChanged: (v) {
                  final cat = _merchantTypes
                      .where((c) => c.id == v)
                      .firstOrNull;
                  setState(() {
                    _customMerchantTypeId = v;
                    _merchantCategoryName = cat?.name;
                    if (widget.assetId == null &&
                        cat?.defaultAssetCategory != null) {
                      _categoryId = cat!.defaultAssetCategory!;
                    }
                  });
                  _loadVarieties(_customPlatformName);
                },
              ),
            ],
          ],
        );
      },
    );
  }

  Future<void> _save() async {
    if (_isLoading || _selectingVariety) return;
    if (!_formKey.currentState!.validate()) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('请核对必填项、条目数量和单位')));
      return;
    }
    if (_editGeneration != SessionNotificationAction.commitEpoch.value) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('会话已变更，此操作已失效；请重新打开并保存')));
      return;
    }
    for (final d in _items) {
      final end = d.termInherited && d.type != 'debt'
          ? (_isPermanent ? null : _expireDate)
          : d.expiresAt;
      if (end != null &&
          d.startAt != null &&
          DateUtils.dateOnly(end).isBefore(DateUtils.dateOnly(d.startAt!))) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('${d.name.text}截止日期早于生效日期')));
        return;
      }
    }
    if (_selectedPlatformId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请选择商户'), backgroundColor: AppTheme.error),
      );
      return;
    }
    // 到期日早于开始日的记录一定是填错了：先拦住，别写进库。
    if (isExpiryBeforeStart(
      permanent: _isPermanent,
      start: _openDate,
      expiry: _expireDate,
    )) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('到期日期不能早于开始日期，请调整开始日期'),
          backgroundColor: AppTheme.error,
        ),
      );
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _isLoading = true);
    try {
      if (widget.assetId != null) {
        await _saveEditingProfile();
        return;
      }
      final category = _currentCategory;
      final assetType = _assetTypeFor();
      final assetService = ref.read(assetServiceProvider);
      final catalog = ref.read(catalogServiceProvider);
      final merchantName = _merchantNameFor();
      final selection = _selectedPlatformId!;
      final merchantType = _customMerchantTypeId;
      final scene = _categoryId;
      final generation = SessionNotificationAction.commitEpoch.value;
      final lease = SessionNotificationAction.captureBusinessLease();
      final notificationAction = await NotificationService.captureActionFor(
        assetService,
      );

      if (!mounted) return;

      final balance = _items
          .where((d) => d.type == 'balance')
          .fold<double>(0, (s, d) => s + (double.tryParse(d.total.text) ?? 0));
      late final int assetId;
      final remark = _remarkController.text.trim().isEmpty
          ? null
          : _remarkController.text.trim();
      final expireDate = _isPermanent ? null : _expireDate;

      // C-1：条目类型决定资产类型——信用卡/里程/欠款不再借 points 资产。
      double sumTotal(String type) => _items
          .where((d) => d.type == type)
          .fold<double>(0, (s, d) => s + (double.tryParse(d.total.text) ?? 0));
      await ref.read(appDatabaseProvider).transaction(() async {
        final int platformId;
        if (selection == 'custom') {
          final merchants = await assetService.getAllMerchants();
          final existing = _matchingMerchant(merchants, merchantName);
          platformId =
              existing?.id ??
              await assetService.insertMerchant(
                MerchantsCompanion.insert(
                  name: merchantName,
                  category: 'custom',
                  platformCategoryId: Value(merchantType),
                  currencyUnit: Value(_priceCurrency),
                ),
                admissionLease: lease,
              );
        } else {
          platformId = int.parse(selection);
        }

        if (assetType == 'credit') {
          assetId = await assetService.createCreditAsset(
            operationId: _saveOperationId,
            subCategory: _subCategory,
            platformId: platformId,
            name: _assetNameController.text.trim(),
            categoryId: category,
            creditLimit: sumTotal('credit'),
            effectiveUntil: expireDate,
            remark: remark,
            admissionLease: lease,
          );
        } else if (assetType == 'mileage') {
          assetId = await assetService.createMileageAsset(
            operationId: _saveOperationId,
            subCategory: _subCategory,
            platformId: platformId,
            name: _assetNameController.text.trim(),
            categoryId: category,
            initialMiles: sumTotal('mileage'),
            effectiveUntil: expireDate,
            remark: remark,
            admissionLease: lease,
          );
        } else if (assetType == 'debt') {
          assetId = await assetService.createDebtAsset(
            operationId: _saveOperationId,
            subCategory: _subCategory,
            platformId: platformId,
            name: _assetNameController.text.trim(),
            categoryId: category,
            owedAmount: sumTotal('debt'),
            effectiveUntil: expireDate,
            remark: remark,
            admissionLease: lease,
          );
        } else if (assetType == 'stored_value') {
          assetId = await assetService.createStoredValueAsset(
            operationId: _saveOperationId,
            subCategory: _subCategory,
            platformId: platformId,
            name: _assetNameController.text.trim(),
            categoryId: category,
            initialBalance: balance,
            effectiveUntil: expireDate,
            remark: remark,
            admissionLease: lease,
          );
        } else if (assetType == 'subscription') {
          final amount = _recordInitialPurchase ? _paidNowCents() : null;
          final currency = _cashDirection == 'out'
              ? _paidCurrency
              : PaidCurrency.cny;
          final fx = parsePaymentFx(
            amountCents: amount,
            currency: currency,
            rateText: _recordInitialPurchase ? _fxRateController.text : '',
            baseText: _recordInitialPurchase ? _fxBaseController.text : '',
          );
          assetId = await assetService.createSubscriptionAsset(
            operationId: _saveOperationId,
            subCategory: _subCategory,
            platformId: platformId,
            name: _assetNameController.text.trim(),
            categoryId: category,
            agreedPriceCents: AmountInput.parse(
              _agreedPriceController.text,
            ).cents,
            billingCycle: _billingCycle,
            renewPrice: double.tryParse(_renewPriceController.text.trim()),
            originalPrice: double.tryParse(
              _originalPriceController.text.trim(),
            ),
            agreedCurrency: _priceCurrency,
            recordCashEvent: _recordInitialPurchase,
            autoRenew: _effectiveAutoRenew,
            currentPeriodStart: _openDate,
            currentPeriodEnd: expireDate,
            cashDirection: _recordInitialPurchase ? _cashDirection : null,
            paidAmountCents: amount,
            paidCurrency: amount == null ? null : currency,
            paidBaseCents: fx.baseCents,
            fxRateMicros: fx.rateMicros,
            remark: remark,
            admissionLease: lease,
          );
        } else if (assetType == 'points') {
          assetId = await assetService.createPointsAsset(
            operationId: _saveOperationId,
            subCategory: _subCategory,
            platformId: platformId,
            name: _assetNameController.text.trim(),
            categoryId: category,
            initialPoints: 0,
            typedItems: true,
            effectiveUntil: expireDate,
            remark: remark,
            admissionLease: lease,
          );
        } else {
          assetId = await assetService.createItemAsset(
            operationId: _saveOperationId,
            subCategory: _subCategory,
            platformId: platformId,
            name: _assetNameController.text.trim(),
            categoryId: category,
            effectiveUntil: expireDate,
            remark: remark,
            admissionLease: lease,
          );
        }

        await assetService.updateAsset(
          AssetBaseCompanion(
            id: Value(assetId),
            effectiveFrom: Value(_openDate),
            itemsAuthoritative: const Value(true),
            cardNumber: Value(_optionalText(_accountController)),
            bindingPhone: Value(_optionalText(_phoneController)),
            bindingEmail: Value(_optionalText(_emailController)),
          ),
          operationId: '$_saveOperationId-profile',
          admissionLease: lease,
        );

        // 写权益条目（额度与有效期的唯一入口）
        for (var i = 0; i < _items.length; i++) {
          final d = _items[i];
          await assetService.addItem(
            // 条目命令各自独立幂等：同一次保存内按下标派生，重试可收敛。
            operationId: '$_saveOperationId-item-$i',
            assetId: assetId,
            itemType: d.type,
            name: d.name.text.trim().isEmpty
                ? '条目${i + 1}'
                : d.name.text.trim(),
            unit: _draftUnit(d),
            baseline: double.tryParse(d.total.text),
            current: isSubscriptionServiceItemType(d.type)
                ? 0
                : double.parse(d.current.text),
            startAt: d.startAt,
            state: d.state,
            billingDay: d.billingDay,
            dueDay: d.dueDay,
            // 条目投影只认自己的 expiresAt：继承要在保存时落成具体日期，
            // 否则「已过期」永远不成立（权益到期日只对资产级生效）。
            expiresAt: d.termInherited ? expireDate : d.expiresAt,
            renewCycle: d.renewCycle == 'none' ? null : d.renewCycle,
            autoRenew: d.autoRenew,
            sortOrder: i,
            termInherited: d.termInherited,
            admissionLease: lease,
          );
        }
        if (_recordInitialPurchase && assetType != 'subscription') {
          final amount = _paidNowCents();
          final currency = _cashDirection == 'out'
              ? _paidCurrency
              : PaidCurrency.cny;
          final fx = parsePaymentFx(
            amountCents: amount,
            currency: currency,
            rateText: _fxRateController.text,
            baseText: _fxBaseController.text,
          );
          await assetService.recordInitialAcquisition(
            assetId: assetId,
            operationId: '$_saveOperationId-purchase',
            cashDirection: _cashDirection,
            paidAmountCents: amount,
            paidCurrency: amount == null ? null : currency,
            paidBaseCents: fx.baseCents,
            fxRateMicros: fx.rateMicros,
            admissionLease: lease,
          );
        }
      });

      // 成功落库后换新的操作 ID：同一页面再存一张是「新命令」。
      _saveOperationId = const Uuid().v4();

      if (!mounted ||
          generation != SessionNotificationAction.commitEpoch.value) {
        return;
      }
      var savedMessage = '权益已添加';
      try {
        await catalog.learnMerchantScene(merchantName, scene);
      } catch (_) {
        // Catalog suggestions are auxiliary to the already committed asset.
        savedMessage = '权益已添加，商户偏好未保存';
      }
      final synced = await attemptNotificationSync(notificationAction.run);
      if (mounted &&
          generation == SessionNotificationAction.commitEpoch.value) {
        showNotificationFeedback(
          ScaffoldMessenger.of(context),
          savedMessage: savedMessage,
          synced: synced,
          action: notificationAction,
        );
        context.pop();
      }
    } on ExpiredBusinessIntent {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('会话已变更，此操作已失效；请重新打开并保存'),
            backgroundColor: AppTheme.error,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              "${widget.assetId == null ? '添加' : '保存'}失败: ${'$e'.replaceFirst('Invalid argument(s): ', '')}",
            ),
            backgroundColor: AppTheme.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _loadItemNames() async {
    try {
      final names = await ref.read(catalogServiceProvider).itemNameOptions();
      if (!mounted ||
          _editGeneration != SessionNotificationAction.commitEpoch.value) {
        return;
      }
      setState(() {
        for (final entry in names.entries) {
          _itemNameOptions[entry.key] = {
            ...entry.value,
            ...?_itemNameOptions[entry.key],
          }.toList();
        }
      });
    } catch (_) {
      if (mounted &&
          _editGeneration == SessionNotificationAction.commitEpoch.value) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法读取自定义条目名称，仍可手动填写')));
      }
    }
  }

  List<String> _nameOptions(String type) =>
      _itemNameOptions[type] ??
      EquityCatalogService.defaultItemNames[type] ??
      const [];

  String _draftUnit(_ItemDraft d) =>
      d.originalType == d.type && d.originalUnit != null
      ? d.originalUnit!
      : d.unit.isNotEmpty || d.type == 'usage_quota'
      ? d.unit
      : itemTypeUnit(d.type);

  static const _permanentSentinel = 0;

  /// 到期日期选择：日历 + 「永久有效」按钮。
  Future<void> _pickExpiryDate() async {
    // 默认停在「开始日期/今天」，而不是一年后：补录已经过期的卡时，
    // 原先要从 2027 一路往回翻，是走查里最费劲的一步。
    DateTime temp = _isPermanent ? _openDate : (_expireDate ?? _openDate);
    final result = await showDialog<Object>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('到期日期'),
          content: SizedBox(
            width: 320,
            child: CalendarDatePicker(
              initialDate: temp,
              firstDate: DateTime(2000),
              lastDate: DateTime(2100),
              onDateChanged: (d) => temp = d,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, _permanentSentinel),
              child: const Text('永久有效'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, temp),
              child: const Text('确定'),
            ),
          ],
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      if (result == _permanentSentinel) {
        _isPermanent = true;
        _expireDate = null;
      } else {
        _isPermanent = false;
        _expireDate = result as DateTime;
      }
    });
  }

  /// 条目有效期（日历 + 永久有效）。
  void _applyMerchantCurrency(String merchantName, [String? merchantCurrency]) {
    if (_priceCurrencyTouched || widget.assetId != null) return;
    final currency =
        defaultCurrencyForMerchant(merchantName) ??
        (PaidCurrency.isSupported(merchantCurrency)
            ? merchantCurrency!
            : PaidCurrency.cny);
    _priceCurrency = currency;
    if (!_priceCurrencyTouched) {
      _paidCurrency = PaidCurrency.isSupported(currency)
          ? currency
          : PaidCurrency.cny;
    }
  }

  Future<void> _loadVarieties(String merchantName) async {
    merchantName = merchantName.trim();
    final request = ++_varietiesRequest;
    final selection = _selectedPlatformId;
    final merchantId = _merchantIdFor();
    final opts = await ref
        .read(catalogServiceProvider)
        .varietiesForMerchant(
          merchantName,
          _merchantCategoryName,
          merchantId: merchantId,
          knownMerchants: {for (final m in _merchants) m.id: m.name},
          fallbackSceneId: _categoryId,
          recommendationsOnly: true,
        );
    if (mounted &&
        request == _varietiesRequest &&
        selection == _selectedPlatformId &&
        merchantId == _merchantIdFor() &&
        merchantName == _merchantNameFor().trim()) {
      setState(() {
        if (_showAllVarieties) {
          _varietyOptions = allCatalogVarietyNames();
        } else {
          _varietyOptions = opts;
        }
        if (_subCategory != null && !_varietyOptions.contains(_subCategory)) {
          _varietyOptions = [_subCategory!, ..._varietyOptions];
        }
      });
    }
  }

  /// 自定义输入若命中现有商户，读取与保存使用同一个稳定 ID。
  int? _merchantIdFor() {
    final selectedId = int.tryParse(_selectedPlatformId ?? '');
    if (selectedId != null || _selectedPlatformId != 'custom') {
      return selectedId;
    }
    return _matchingMerchant(_merchants, _merchantNameFor())?.id;
  }

  Merchant? _matchingMerchant(Iterable<Merchant> merchants, String name) {
    final normalized = name.trim().toLowerCase();
    final matches = merchants.where(
      (m) => m.name.trim().toLowerCase() == normalized,
    );
    return matches.length == 1 ? matches.single : null;
  }

  String _merchantNameFor() {
    if (_selectedPlatformId == 'custom') return _customPlatformName.trim();
    for (final m in _merchants) {
      if (m.id.toString() == _selectedPlatformId) return m.name;
    }
    return '';
  }

  void _autoNameFrom(String merchantName) {
    if (_nameTouched) return;
    final variety = _subCategory ?? '';
    final composed = merchantName.isEmpty
        ? variety
        : (variety.isEmpty ? merchantName : '$merchantName$variety');
    if (composed.isNotEmpty) {
      setState(() => _assetNameController.text = composed);
    }
  }

  Widget _sectionTitle(String text) => Text(
    text,
    style: Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
  );

  // ===== 本页字号只有四档 =====
  // 16/w600 区块标题与字段值；14 占位；12 字段标签；12 单位与说明。
  // 所有输入框/下拉统一 16，避免同一行里两种字号。
  TextStyle? get _hintStyle => Theme.of(
    context,
  ).textTheme.bodyMedium?.copyWith(color: Theme.of(context).hintColor);

  /// 本页所有框统一：标签常驻在框线左上，未填时框内给浅色提示。
  /// 这样点没点进来长得一样，不会出现「先灰字在框里、点一下才跑到左上」。
  InputDecoration _inputDecoration(String label, {String? hint}) =>
      InputDecoration(
        labelText: label,
        labelStyle: Theme.of(context).textTheme.bodyMedium,
        floatingLabelBehavior: FloatingLabelBehavior.always,
        hintText: hint,
        hintStyle: _hintStyle,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
      );

  String _formatDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Widget _buildDatePicker(
    String label,
    DateTime? date,
    ValueChanged<DateTime?>? onChanged, {
    String? placeholder,
    VoidCallback? onTap,
  }) {
    return SizedBox(
      height: 50,
      child: InkWell(
        onTap:
            onTap ??
            (onChanged != null
                ? () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: date ?? AppDateUtils.now(),
                      firstDate: DateTime(2000),
                      lastDate: DateTime(2100),
                    );
                    if (picked != null) onChanged(picked);
                  }
                : null),
        child: InputDecorator(
          decoration: _inputDecoration(label),
          child: Text(
            date != null
                ? DateFormat('yyyy-MM-dd').format(date)
                : placeholder ?? '点击选择',
            // 「永久有效」是确定值，不是占位符，必须用字段值颜色。
            style: date != null || placeholder != null
                ? Theme.of(context).textTheme.bodyLarge
                : _hintStyle,
          ),
        ),
      ),
    );
  }
}

/// 到期日是否早于开始日（永久有效时永远不冲突）。
/// 单独抽出来便于测试：这是保存前唯一的日期顺序约束。
bool isExpiryBeforeStart({
  required bool permanent,
  required DateTime start,
  required DateTime? expiry,
}) {
  if (permanent || expiry == null) return false;
  final startDay = DateTime(start.year, start.month, start.day);
  final expiryDay = DateTime(expiry.year, expiry.month, expiry.day);
  return expiryDay.isBefore(startDay);
}

/// 权益条目草稿（添加权益表单内编辑）。
class _ItemDraft {
  final int? id;
  final String? originalType;
  final String? originalUnit;
  String type = 'times';
  DateTime? expiresAt;
  String renewCycle = 'none';
  bool autoRenew = false;

  /// 期限默认继承权益有效期；关闭后才用自己的到期日。
  bool termInherited = false;
  String unit = '';
  DateTime? startAt;
  int? billingDay, dueDay;
  String? state;
  final name = TextEditingController();
  final total = TextEditingController();
  final current = TextEditingController();

  void dispose() {
    name.dispose();
    total.dispose();
    current.dispose();
  }

  _ItemDraft({
    this.type = 'times',
    String name = '',
    this.id,
    this.originalType,
    this.originalUnit,
  }) {
    this.name.text = name;
  }
}
