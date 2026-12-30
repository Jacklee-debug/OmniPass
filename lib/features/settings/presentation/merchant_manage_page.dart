import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/providers.dart';
import '../../../app/theme.dart';
import '../../../database/app_database.dart';
import '../../../services/asset_service.dart';
import '../../../services/equity_catalog_service.dart';
import '../../../core/constants/catalog_constants.dart';
import '../../../services/session_notification_action.dart';
import '../../../core/constants/item_types.dart';
import '../../../core/widgets/list_search_bar.dart';
import '../../asset/presentation/equity_layout.dart';

/// 商户管理（v10 扁平结构）：商户 = 发行方（山姆/招行），归入商户类型。
/// 旧「分类→子分类→平台」树已废弃——品种归权益条目，与商户无关。
class MerchantManagePage extends ConsumerStatefulWidget {
  final bool embedded;
  const MerchantManagePage({
    this.embedded = false,
    super.key,
    this.openCategoriesOnInit = false,
  });

  /// 从「商户类型管理」入口进入时自动展开分类管理弹窗。
  final bool openCategoriesOnInit;

  @override
  ConsumerState<MerchantManagePage> createState() => _MerchantManagePageState();
}

class _MerchantManagePageState extends ConsumerState<MerchantManagePage> {
  String _query = '';
  int? _selectedMerchant;
  Map<String, List<String>> _nameRecommendations = {};

  int? _loadedEpoch;
  Future<void> _loadItemNames() async {
    final catalog = ref.read(catalogServiceProvider);
    final epoch = SessionNotificationAction.commitEpoch.value;
    try {
      final options = await catalog.itemNameOptions();
      if (mounted && epoch == SessionNotificationAction.commitEpoch.value) {
        setState(() {
          _loadedEpoch = epoch;
          _nameRecommendations = options;
        });
      }
    } catch (_) {
      if (mounted && epoch == SessionNotificationAction.commitEpoch.value) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('无法读取自定义条目名称，仍可手动填写')));
      }
    }
  }

  List<String> _itemNameOptions(String type) =>
      (_loadedEpoch == SessionNotificationAction.commitEpoch.value
          ? _nameRecommendations[type]
          : null) ??
      EquityCatalogService.defaultItemNames[type] ??
      const [];

  @override
  void initState() {
    super.initState();
    _loadItemNames();
    if (widget.openCategoriesOnInit) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _showCategoryManager(),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = ref.read(assetServiceProvider);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: !widget.embedded,
        title: const Text('商户管理'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.storefront_outlined, size: 18),
            label: const Text('商户类型'),
            onPressed: _showCategoryManager,
          ),
        ],
      ),
      body: Column(
        children: [
          ListSearchBar(
            addLabel: '新增商户',
            onAdd: () async {
              final cats = await ref
                  .read(assetServiceProvider)
                  .getAllPlatformCategories();
              if (!mounted) return;
              _showMerchantDialog(cats: cats);
            },
            search: TextField(
              decoration: const InputDecoration(
                hintText: '搜索商户…',
                prefixIcon: Icon(Icons.search, size: 20),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.all(Radius.circular(10)),
                ),
                contentPadding: EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
              ),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),
          Expanded(
            child: FutureBuilder(
              future: Future.wait([
                service.getAllMerchants(),
                service.getAllPlatformCategories(),
              ]),
              builder: (context, snapshot) {
                if (!snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                final allMerchants = snapshot.data![0] as List<Merchant>;
                final duplicates = duplicateMerchantNames(
                  allMerchants.map((m) => m.name),
                );
                String titleFor(Merchant m) => merchantChoiceLabel(
                  m.name,
                  id: m.id,
                  system: m.userId == null,
                  duplicates: duplicates,
                );
                final merchants = allMerchants
                    .where(
                      (m) =>
                          _query.isEmpty ||
                          titleFor(
                            m,
                          ).toLowerCase().contains(_query.toLowerCase()),
                    )
                    .toList();
                final cats = snapshot.data![1] as List<PlatformCategoryData>;
                String catName(int? id) =>
                    cats
                        .where((c) => c.id == id)
                        .map((c) => c.name)
                        .firstOrNull ??
                    '未分类';
                if (merchants.isEmpty) {
                  return Center(
                    child: Text(_query.isEmpty ? '还没有商户，可从上方新增' : '没有匹配的商户'),
                  );
                }
                return LayoutBuilder(
                  builder: (ctx, c) {
                    final wide =
                        c.maxWidth >= 900 &&
                        MediaQuery.textScalerOf(context).scale(16) <= 21;
                    final selected =
                        merchants
                            .where((m) => m.id == _selectedMerchant)
                            .firstOrNull ??
                        merchants.first;
                    final bottom = 12 + MediaQuery.paddingOf(ctx).bottom;
                    final list = ListView.builder(
                      padding: EdgeInsets.fromLTRB(14, 12, 14, bottom),
                      itemCount: merchants.length,
                      itemBuilder: (context, i) {
                        Widget tile(Merchant m) {
                          final industry =
                              (m.userId == null
                                  ? catalogMerchantTypeForName(m.name)
                                  : null) ??
                              catName(m.platformCategoryId);
                          return EquityPanel([
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              selected: wide && m.id == selected.id,
                              onTap: wide
                                  ? () =>
                                        setState(() => _selectedMerchant = m.id)
                                  : m.userId == null
                                  ? null
                                  : () => _showMerchantDialog(
                                      cats: cats,
                                      editing: m,
                                    ),
                              leading: const Icon(
                                Icons.storefront_outlined,
                                color: AppTheme.primaryBlue,
                              ),
                              title: Text(titleFor(m)),
                              subtitle: Text([industry, m.region].join(' · ')),
                              trailing: m.userId == null
                                  ? const Text('预置 · 只读')
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: '编辑商户',
                                          icon: const Icon(
                                            Icons.edit_outlined,
                                            size: 20,
                                          ),
                                          onPressed: () => _showMerchantDialog(
                                            cats: cats,
                                            editing: m,
                                          ),
                                        ),
                                        IconButton(
                                          tooltip: '删除商户',
                                          icon: Icon(
                                            Icons.delete_outline,
                                            size: 20,
                                            color: AppTheme.error,
                                          ),
                                          onPressed: () =>
                                              _deleteMerchant(m, titleFor(m)),
                                        ),
                                      ],
                                    ),
                            ),
                          ], padding: 9);
                        }

                        return tile(merchants[i]);
                      },
                    );
                    if (!wide) return list;
                    final industry =
                        (selected.userId == null
                            ? catalogMerchantTypeForName(selected.name)
                            : null) ??
                        catName(selected.platformCategoryId);
                    final seeds = _suggestions(selected.name, industry);
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 9,
                          child: SingleChildScrollView(
                            padding: EdgeInsets.fromLTRB(0, 12, 16, bottom),
                            child: Column(
                              children: [
                                EquityPanel([
                                  Text(
                                    titleFor(selected),
                                    style: Theme.of(ctx).textTheme.titleLarge,
                                  ),
                                  const SizedBox(height: 10),
                                  Text('$industry · ${selected.region}'),
                                  if (seeds.isNotEmpty)
                                    Text(
                                      '使用场景  ${sceneNameById(EquityCatalogService.resolveSceneFor(variety: seeds.first, merchantName: selected.name, merchantTypeName: industry))}',
                                    ),
                                  if (_isOpenAIProduct(selected.name))
                                    const Text('关联入口  ChatGPT 订阅、OpenAI API'),
                                ]),
                                FutureBuilder<MerchantEquityCatalog>(
                                  key: ValueKey(selected.id),
                                  future: ref
                                      .read(catalogServiceProvider)
                                      .merchantCatalogFor(
                                        selected.id,
                                        selected.name,
                                        knownMerchants: {
                                          for (final m
                                              in snapshot.data![0]
                                                  as List<Merchant>)
                                            m.id: m.name,
                                        },
                                      ),
                                  builder: (ctx, result) {
                                    if (result.hasError) {
                                      return const Text('无法读取商户模板，请重试');
                                    }
                                    final templates =
                                        result.data?.templates ?? {};
                                    return EquityPanel([
                                      Text(
                                        '权益类型与条目模板',
                                        style: Theme.of(
                                          ctx,
                                        ).textTheme.titleMedium,
                                      ),
                                      for (final v in {
                                        ...templates.keys,
                                        ...seeds,
                                      }) ...[
                                        const Divider(height: 24),
                                        Text(
                                          v,
                                          style: Theme.of(
                                            ctx,
                                          ).textTheme.titleSmall,
                                        ),
                                        for (final t
                                            in templates[v] ??
                                                [
                                                  for (final d
                                                      in catalogDefaultTemplatesFor(
                                                        v,
                                                        merchantName:
                                                            selected.name,
                                                      ))
                                                    EquityItemTemplate(
                                                      type: d.type,
                                                      name: d.name,
                                                      unit: d.unit,
                                                    ),
                                                ])
                                          ListTile(
                                            contentPadding: EdgeInsets.zero,
                                            leading: ItemBadge(t.type),
                                            title: Text(t.name),
                                            subtitle: Text(
                                              [
                                                itemTypeLabel(t.type) ?? t.type,
                                                if (t.unit.isNotEmpty) t.unit,
                                              ].join(' · '),
                                            ),
                                          ),
                                        if (templates[v]?.isEmpty ??
                                            catalogDefaultTemplatesFor(
                                              v,
                                              merchantName: selected.name,
                                            ).isEmpty)
                                          const Text('仅资料'),
                                      ],
                                      const SizedBox(height: 12),
                                      if (selected.userId != null)
                                        FilledButton(
                                          onPressed: () => _showMerchantDialog(
                                            cats: cats,
                                            editing: selected,
                                          ),
                                          child: const Text('编辑商户与模板'),
                                        )
                                      else
                                        FilledButton.tonalIcon(
                                          onPressed: null,
                                          icon: const Icon(
                                            Icons.lock_outline,
                                            size: 18,
                                          ),
                                          label: const Text('预置模板只读'),
                                        ),
                                      const SizedBox(height: 12),
                                      const Text('模板只影响以后的登记，已有条目和流水保持不变。'),
                                    ]);
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                        Expanded(flex: 5, child: list),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // Match the add form's fallback for a merchant with no product override.
  List<String> _suggestions(String name, String? industry) {
    final product = EquityCatalogService.seedsFor(name, industry: industry);
    if (product.isNotEmpty || industry == null) return product;
    return varietiesForMerchantType(industry);
  }

  bool _isOpenAIProduct(String name) => const {
    'openai',
    'chatgpt',
    'openaiapi',
  }.contains(name.toLowerCase().replaceAll(RegExp(r'\s+'), ''));

  Future<void> _showMerchantDialog({
    required List<PlatformCategoryData> cats,
    Merchant? editing,
  }) async {
    final lease = SessionNotificationAction.captureBusinessLease();
    final name = TextEditingController(text: editing?.name ?? '');
    // v19：商户联系与位置（同一商户共用；账号密码挂权益级）
    final contactName = TextEditingController(text: editing?.contactName ?? '');
    final contactPhone = TextEditingController(
      text: editing?.contactPhone ?? '',
    );
    final contactEmail = TextEditingController(
      text: editing?.contactEmail ?? '',
    );
    final address = TextEditingController(text: editing?.address ?? '');
    final serviceHours = TextEditingController(
      text: editing?.serviceHours ?? '',
    );
    var catId =
        editing?.platformCategoryId ?? (cats.isEmpty ? null : cats.first.id);
    var region = editing?.region ?? '未限定/通用';
    var pickedIndustry = editing != null;
    var pickedRegion = editing != null;
    final service = ref.read(assetServiceProvider);
    // 权益建档：品种 + 条目模板
    final drafts = <_VarietyDraft>[if (editing == null) _VarietyDraft()];
    var needsLegacyConfirmation = false;
    if (editing != null) {
      try {
        final merchants = await service.getAllMerchants();
        final catalog = await ref
            .read(catalogServiceProvider)
            .merchantCatalogFor(
              editing.id,
              editing.name,
              knownMerchants: {for (final m in merchants) m.id: m.name},
            );
        needsLegacyConfirmation = catalog.needsLegacyConfirmation;
        for (final e in catalog.templates.entries) {
          final d = _VarietyDraft()..variety.text = e.key;
          d.items.clear();
          for (final tpl in e.value) {
            d.items.add(
              _ItemTpl()
                ..type = tpl.type
                ..renewCycle = tpl.cycleFor(e.key)
                ..unit = tpl.unit
                ..name.text = tpl.name
                ..base.text = tpl.baseline,
            );
          }
          drafts.add(d);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text('无法编辑目录：$e')));
        }
        return;
      }
    }
    if (!mounted) return;
    var saving = false;
    final messenger = GlobalKey<ScaffoldMessengerState>();
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          final merchant = name.text.trim();
          final industry = cats.where((c) => c.id == catId).firstOrNull?.name;
          final suggestions = _suggestions(
            merchant,
            pickedIndustry ? industry : null,
          );
          final choices = {
            ...suggestions,
            ...varietiesForMerchantType(industry ?? '其他'),
            ...allCatalogVarietyNames(),
          };
          final scene = EquityCatalogService.resolveSceneFor(
            variety: drafts.firstOrNull?.variety.text ?? '',
            merchantName: merchant,
            merchantTypeName: industry,
          );
          void useTemplate(_VarietyDraft d, String value) {
            d.variety.text = value;
            d.items.clear();
            for (final t in catalogDefaultTemplatesFor(
              value,
              merchantName: merchant,
            )) {
              d.items.add(
                _ItemTpl()
                  ..type = t.type
                  ..name.text = t.name
                  ..renewCycle = t.renewCycle
                  ..unit = t.unit,
              );
            }
          }

          void add(String type) {
            final blank = drafts
                .where((d) => d.variety.text.isEmpty)
                .firstOrNull;
            final d = blank ?? _VarietyDraft();
            setD(() {
              if (blank == null) drafts.add(d);
              useTemplate(d, type);
            });
          }

          return PopScope(
            canPop: !saving,
            child: AbsorbPointer(
              absorbing: saving,
              child: EquitySheet(
                messenger: messenger,
                title: editing == null ? '新增商户' : '编辑商户',
                action: saving ? '保存中…' : '保存',
                save: () async {
                  if (saving) return;
                  final n = name.text.trim();
                  if (n.isEmpty) return;
                  setD(() => saving = true);
                  try {
                    final merchants = await service.getAllMerchants();
                    final known = {for (final m in merchants) m.id: m.name};
                    await ref
                        .read(catalogServiceProvider)
                        .validateMerchantCatalogName(
                          editing?.id,
                          n,
                          previousName: editing?.name,
                          knownMerchants: known,
                        );
                    final fullDraft = <String, List<EquityItemTemplate>>{};
                    for (final d in drafts) {
                      final v = d.variety.text.trim();
                      if (v.isEmpty) continue;
                      if (fullDraft.containsKey(v)) {
                        throw StateError('权益类型重复：$v，不能自动覆盖');
                      }
                      for (final t in d.items) {
                        if (t.name.text.trim().isEmpty) {
                          throw StateError('请填写建议条目名称');
                        }
                        if (t.type == 'usage_quota' &&
                            !quotaUnits.contains(t.unit)) {
                          throw StateError('请选择使用额度的计量单位');
                        }
                      }
                      fullDraft[v] = d.items
                          .where((it) => it.name.text.trim().isNotEmpty)
                          .map(
                            (it) => EquityItemTemplate(
                              type: it.type,
                              name: it.name.text.trim(),
                              baseline: it.base.text.trim(),
                              renewCycle: it.renewCycle,
                              unit: it.unit,
                            ),
                          )
                          .toList();
                    }
                    if (editing == null) {
                      final preview = await ref
                          .read(catalogServiceProvider)
                          .merchantCatalogFor(null, n, knownMerchants: known);
                      needsLegacyConfirmation = preview.needsLegacyConfirmation;
                    }
                    var adopt = false;
                    if (needsLegacyConfirmation && ctx.mounted) {
                      adopt =
                          await showDialog<bool>(
                            context: ctx,
                            builder: (c) => AlertDialog(
                              title: const Text('核对旧模板归属'),
                              content: const Text(
                                '旧模板无法确认所属账户，原文会保留。'
                                '确认后仅将当前草稿绑定到本账户的新商户。',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(c, false),
                                  child: const Text('取消'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.pop(c, true),
                                  child: const Text('确认绑定此商户'),
                                ),
                              ],
                            ),
                          ) ??
                          false;
                      if (!adopt) return;
                    }
                    // 目录持久化失败时回滚本次新增/改名，避免半完成商户。
                    await ref
                        .read(catalogServiceProvider)
                        .runMerchantCatalogWrite(
                          ref.read(appDatabaseProvider),
                          (writer) async {
                            final int id;
                            if (editing == null) {
                              id = await service.insertMerchant(
                                MerchantsCompanion.insert(
                                  name: n,
                                  category: 'custom',
                                  platformCategoryId: Value(catId),
                                  region: Value(region),
                                  contactName: Value(
                                    contactName.text.trim().isEmpty
                                        ? null
                                        : contactName.text.trim(),
                                  ),
                                  contactPhone: Value(
                                    contactPhone.text.trim().isEmpty
                                        ? null
                                        : contactPhone.text.trim(),
                                  ),
                                  contactEmail: Value(
                                    contactEmail.text.trim().isEmpty
                                        ? null
                                        : contactEmail.text.trim(),
                                  ),
                                  address: Value(
                                    address.text.trim().isEmpty
                                        ? null
                                        : address.text.trim(),
                                  ),
                                  serviceHours: Value(
                                    serviceHours.text.trim().isEmpty
                                        ? null
                                        : serviceHours.text.trim(),
                                  ),
                                ),
                                admissionLease: lease,
                              );
                            } else {
                              id = editing.id;
                              final updated = await service.updateMerchant(
                                MerchantsCompanion(
                                  id: Value(id),
                                  name: Value(n),
                                  shortName: Value(editing.shortName),
                                  category: Value(editing.category),
                                  platformCategoryId: Value(catId),
                                  region: Value(region),
                                  contactName: Value(
                                    contactName.text.trim().isEmpty
                                        ? null
                                        : contactName.text.trim(),
                                  ),
                                  contactPhone: Value(
                                    contactPhone.text.trim().isEmpty
                                        ? null
                                        : contactPhone.text.trim(),
                                  ),
                                  contactEmail: Value(
                                    contactEmail.text.trim().isEmpty
                                        ? null
                                        : contactEmail.text.trim(),
                                  ),
                                  address: Value(
                                    address.text.trim().isEmpty
                                        ? null
                                        : address.text.trim(),
                                  ),
                                  serviceHours: Value(
                                    serviceHours.text.trim().isEmpty
                                        ? null
                                        : serviceHours.text.trim(),
                                  ),
                                ),
                                admissionLease: lease,
                              );
                              if (!updated) throw StateError('商户已不存在');
                            }
                            await writer.save(
                              id,
                              n,
                              fullDraft,
                              previousName: editing?.name,
                              knownMerchants: known,
                              adoptLegacy: adopt,
                            );
                          },
                        );
                    if (ctx.mounted) Navigator.pop(ctx);
                    if (mounted) setState(() {});
                  } catch (e) {
                    if (mounted) {
                      messenger.currentState?.showSnackBar(
                        SnackBar(content: Text('保存失败：$e')),
                      );
                    }
                  } finally {
                    if (ctx.mounted) setD(() => saving = false);
                  }
                },
                child: EquityColumns(
                  preview: [
                    EquitySummary(
                      caption: industry ?? '未选择行业',
                      title: merchant.isEmpty ? '商户资料' : merchant,
                      note: '权益模板',
                      value:
                          '${drafts.where((d) => d.variety.text.isNotEmpty).length} 种',
                    ),
                    EquityReview('模板核对', [
                      ('默认场景', sceneNameById(scene)),
                      ('适用范围', '新建权益'),
                      for (final draft in drafts)
                        if (draft.variety.text.isNotEmpty)
                          (draft.variety.text, '${draft.items.length} 个条目'),
                    ]),
                  ],
                  left: [
                    EquityPanel([
                      Text('商户信息', style: Theme.of(ctx).textTheme.titleMedium),
                      const SizedBox(height: 16),
                      _dlgField(
                        child: TextField(
                          controller: name,
                          autofocus: true,
                          onChanged: (v) => setD(() {
                            if (!pickedIndustry) {
                              final normalized = v.trim().toLowerCase();
                              final type = normalized == 'openai'
                                  ? 'AI 服务'
                                  : normalized == 'app store'
                                  ? '电商平台'
                                  : catalogMerchantTypeForName(v);
                              catId =
                                  cats
                                      .where((c) => c.name == (type ?? '其他'))
                                      .firstOrNull
                                      ?.id ??
                                  catId;
                            }
                            if (!pickedRegion) {
                              region =
                                  catalogMerchantRegionForName(v) ?? '未限定/通用';
                            }
                          }),
                          decoration: _dlgInput('商户名称'),
                        ),
                      ),
                      const SizedBox(height: 12),
                      LayoutBuilder(
                        builder: (ctx, constraints) {
                          final typeField = _dlgField(
                            child: DropdownButtonFormField<int>(
                              key: ValueKey(catId),
                              initialValue: catId,
                              isExpanded: true,
                              decoration: _dlgInput('商户类型'),
                              style: Theme.of(ctx).textTheme.bodyLarge,
                              items: cats
                                  .map(
                                    (c) => DropdownMenuItem(
                                      value: c.id,
                                      child: Text(c.name),
                                    ),
                                  )
                                  .toList(),
                              onChanged: (v) => setD(() {
                                pickedIndustry = true;
                                catId = v;
                              }),
                            ),
                          );
                          final regionField = _dlgField(
                            child: DropdownButtonFormField<String>(
                              key: ValueKey(region),
                              isExpanded: true,
                              initialValue:
                                  catalogMerchantRegions.contains(region)
                                  ? region
                                  : '未限定/通用',
                              decoration: _dlgInput('地域'),
                              style: Theme.of(ctx).textTheme.bodyMedium,
                              isDense: true,
                              items: [
                                for (final r in catalogMerchantRegions)
                                  DropdownMenuItem(value: r, child: Text(r)),
                              ],
                              onChanged: (v) => setD(() {
                                pickedRegion = true;
                                region = v ?? '未限定/通用';
                              }),
                            ),
                          );
                          // 窄屏上下排，宽屏并排：360 宽两列会把文字挤成省略号。
                          if (constraints.maxWidth < 420) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                typeField,
                                const SizedBox(height: 12),
                                regionField,
                              ],
                            );
                          }
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 3, child: typeField),
                              const SizedBox(width: 8),
                              Expanded(flex: 2, child: regionField),
                            ],
                          );
                        },
                      ),

                      const SizedBox(height: 12),
                      Text('使用场景  ${sceneNameById(scene)}'),
                      if (_isOpenAIProduct(merchant))
                        const Text('OpenAI · ChatGPT 订阅与 API 可分开登记，各账户保留原归属。'),
                    ]),
                    EquityPanel([
                      Text(
                        '权益类型与条目模板',
                        style: Theme.of(ctx).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      const Text('模板仅用于之后添加的权益。已有条目、余额和流水保持不变。'),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final v in suggestions)
                            ActionChip(
                              labelStyle: Theme.of(ctx).textTheme.labelLarge
                                  ?.copyWith(
                                    color: Theme.of(ctx).colorScheme.onSurface,
                                  ),
                              label: Text(v),
                              onPressed: drafts.any((d) => d.variety.text == v)
                                  ? null
                                  : () => add(v),
                            ),
                        ],
                      ),
                      for (final d in drafts)
                        Column(
                          key: ObjectKey(d),
                          children: [
                            const Divider(height: 28),
                            Row(
                              children: [
                                Expanded(
                                  child: DropdownButtonFormField<String>(
                                    key: ValueKey((d.variety.text, d.revision)),
                                    initialValue: d.variety.text.isEmpty
                                        ? null
                                        : d.variety.text,
                                    isExpanded: true,
                                    decoration: _dlgInput('权益类型'),
                                    items: [
                                      for (final v in {
                                        ...choices,
                                        if (d.variety.text.isNotEmpty)
                                          d.variety.text,
                                      })
                                        DropdownMenuItem(
                                          value: v,
                                          child: Text(v),
                                        ),
                                    ],
                                    onChanged: (v) async {
                                      if (v == null || v == d.variety.text) {
                                        return;
                                      }
                                      if (d.items.isNotEmpty) {
                                        final ok = await showDialog<bool>(
                                          context: ctx,
                                          builder: (c) => AlertDialog(
                                            title: const Text('替换建议条目？'),
                                            content: Text(
                                              '更换类型将移除当前模板的 ${d.items.length} 个建议条目。',
                                            ),
                                            actions: [
                                              TextButton(
                                                onPressed: () =>
                                                    Navigator.pop(c),
                                                child: const Text('取消'),
                                              ),
                                              FilledButton(
                                                onPressed: () =>
                                                    Navigator.pop(c, true),
                                                child: const Text('替换'),
                                              ),
                                            ],
                                          ),
                                        );
                                        if (ok != true || !ctx.mounted) {
                                          if (ctx.mounted) {
                                            setD(() => d.revision++);
                                          }
                                          return;
                                        }
                                      }
                                      setD(() => useTemplate(d, v));
                                    },
                                  ),
                                ),
                                IconButton(
                                  tooltip: '移除该模板',
                                  icon: const Icon(Icons.close),
                                  onPressed: () => setD(() => drafts.remove(d)),
                                ),
                              ],
                            ),
                            if (d.items.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text('仅资料，未设置数量或服务期'),
                              ),
                            for (final t in d.items)
                              Column(
                                key: ObjectKey(t),
                                children: [
                                  const SizedBox(height: 14),
                                  Row(
                                    children: [
                                      ItemBadge(t.type),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: DropdownButtonFormField<String>(
                                          initialValue: t.type,
                                          isExpanded: true,
                                          decoration: _dlgInput('条目类型'),
                                          items: [
                                            for (final type in kItemTypes)
                                              DropdownMenuItem(
                                                value: type.id,
                                                child: Text(type.label),
                                              ),
                                            if (!kItemTypes.any(
                                              (v) => v.id == t.type,
                                            ))
                                              DropdownMenuItem(
                                                value: t.type,
                                                child: Text(
                                                  itemTypeLabel(t.type) ??
                                                      t.type,
                                                ),
                                              ),
                                          ],
                                          onChanged: (v) => setD(() {
                                            if (v == null || v == t.type) {
                                              return;
                                            }
                                            t.type = v;
                                            t.unit = '';
                                            t.renewCycle = 'none';
                                            t.base.clear();
                                            t.name.text =
                                                _itemNameOptions(
                                                  v,
                                                ).firstOrNull ??
                                                '';
                                          }),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: '删除条目',
                                        onPressed: () =>
                                            setD(() => d.items.remove(t)),
                                        icon: const Icon(Icons.delete_outline),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  DropdownButtonFormField<String>(
                                    key: ValueKey((
                                      t.name.text,
                                      t.type,
                                      t.revision,
                                    )),
                                    initialValue: t.name.text.isEmpty
                                        ? null
                                        : t.name.text,
                                    isExpanded: true,
                                    decoration: _dlgInput('条目名称'),
                                    items: [
                                      for (final n in {
                                        if (t.name.text.isNotEmpty) t.name.text,
                                        ..._itemNameOptions(
                                          canonicalItemType(t.type),
                                        ),
                                      })
                                        DropdownMenuItem(
                                          value: n,
                                          child: Text(n),
                                        ),
                                      const DropdownMenuItem(
                                        value: '__custom_name__',
                                        child: Text('自定义名称…'),
                                      ),
                                    ],
                                    onChanged: (v) async {
                                      if (v == null) return;
                                      var result = v;
                                      if (v == '__custom_name__') {
                                        var typed = '';
                                        result =
                                            await showDialog<String>(
                                              context: ctx,
                                              builder: (c) => AlertDialog(
                                                title: const Text('条目名称'),
                                                content: TextField(
                                                  autofocus: true,
                                                  onChanged: (s) =>
                                                      typed = s.trim(),
                                                ),
                                                actions: [
                                                  TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(c),
                                                    child: const Text('取消'),
                                                  ),
                                                  FilledButton(
                                                    onPressed: () =>
                                                        Navigator.pop(c, typed),
                                                    child: const Text('确定'),
                                                  ),
                                                ],
                                              ),
                                            ) ??
                                            '';
                                      }
                                      if (ctx.mounted) {
                                        setD(() {
                                          if (result.isNotEmpty) {
                                            t.name.text = result;
                                          }
                                          t.revision++;
                                        });
                                      }
                                    },
                                  ),
                                  if (t.type == 'usage_quota') ...[
                                    const SizedBox(height: 12),
                                    DropdownButtonFormField<String>(
                                      initialValue: quotaUnits.contains(t.unit)
                                          ? t.unit
                                          : null,
                                      decoration: _dlgInput('计量单位'),
                                      items: [
                                        for (final u in quotaUnits)
                                          DropdownMenuItem(
                                            value: u,
                                            child: Text(u),
                                          ),
                                      ],
                                      onChanged: (v) => setD(() => t.unit = v!),
                                    ),
                                  ],
                                  if (t.base.text.isNotEmpty)
                                    Text('旧模板参考值 ${t.base.text}，登记时请核对'),
                                ],
                              ),
                            TextButton.icon(
                              onPressed: d.variety.text.isEmpty
                                  ? null
                                  : () => setD(
                                      () => d.items.add(
                                        _ItemTpl()..name.text = '储值余额',
                                      ),
                                    ),
                              icon: const Icon(Icons.add),
                              label: const Text('添加建议条目'),
                            ),
                          ],
                        ),
                      OutlinedButton.icon(
                        onPressed: () =>
                            setD(() => drafts.add(_VarietyDraft())),
                        icon: const Icon(Icons.add),
                        label: const Text('添加权益类型'),
                      ),
                    ]),
                  ],
                  right: [
                    EquityPanel([
                      Theme(
                        data: Theme.of(
                          ctx,
                        ).copyWith(dividerColor: Colors.transparent),
                        child: ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          childrenPadding: const EdgeInsets.only(bottom: 8),
                          title: const Text(
                            '联系与位置（可选）',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF374151),
                            ),
                          ),
                          children: [
                            _dlgField(
                              child: TextField(
                                controller: contactName,
                                decoration: _dlgInput('联系人'),
                              ),
                            ),
                            const SizedBox(height: 8),
                            _dlgField(
                              child: TextField(
                                controller: contactPhone,
                                keyboardType: TextInputType.phone,
                                decoration: _dlgInput('客服电话'),
                              ),
                            ),
                            const SizedBox(height: 8),
                            _dlgField(
                              child: TextField(
                                controller: contactEmail,
                                keyboardType: TextInputType.emailAddress,
                                decoration: _dlgInput('客服邮箱'),
                              ),
                            ),
                            const SizedBox(height: 8),
                            _dlgField(
                              child: TextField(
                                controller: address,
                                decoration: _dlgInput('地址'),
                              ),
                            ),
                            const SizedBox(height: 8),
                            _dlgField(
                              child: TextField(
                                controller: serviceHours,
                                decoration: _dlgInput('客服时间（如 9:00-21:00）'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ]),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _deleteMerchant(Merchant m, String label) async {
    final service = ref.read(assetServiceProvider);
    final assets = await service.getAllAssetsWithPlatform();
    if (!mounted) return;
    final used = assets.where((a) => a.merchant?.id == m.id).length;
    if (used > 0) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('「$label」下还有 $used 个权益，处理后再删除')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除商户「$label」'),
        content: const Text('删除后不可恢复，确定？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok == true) {
      try {
        final deleted = await service.softDeleteMerchant(m.id);
        if (!deleted) throw StateError('商户已不存在或为只读商户，请刷新后重试');
        if (mounted) setState(() {});
      } catch (e) {
        if (mounted) {
          final message = e is StateError ? e.message : '删除失败：$e';
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(message)));
        }
      }
    }
  }

  // ===== 商户类型管理（行业） =====
  Future<void> _showCategoryManager() async {
    final service = ref.read(assetServiceProvider);
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('商户类型管理'),
          content: SizedBox(
            width: 480,
            height: 380,
            child: FutureBuilder(
              future: service.getAllPlatformCategories(),
              builder: (context, snapshot) {
                final cats = snapshot.data ?? [];
                return ListView(
                  children: [
                    for (final c in cats)
                      ListTile(
                        dense: true,
                        title: Text(c.name),
                        subtitle: Text(
                          c.subCatKey == null
                              ? '预置分类'
                              : '默认场景：${c.defaultAssetCategory ?? '自动'}',
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('完成'),
            ),
          ],
        ),
      ),
    );
  }
}

InputDecoration _dlgInput(String label) => InputDecoration(
  labelText: label.isEmpty ? null : label,
  isDense: true,
  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
  border: OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
  ),
  enabledBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
  ),
  focusedBorder: OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: const BorderSide(color: Color(0xFF3B82F6), width: 1.6),
  ),
);

Widget _dlgField({required Widget child}) =>
    Padding(padding: const EdgeInsets.only(bottom: 2), child: child);

/// 商户建档草稿：品种 + 条目模板。
class _VarietyDraft {
  int revision = 0;
  final variety = TextEditingController();
  final items = <_ItemTpl>[];
}

class _ItemTpl {
  int revision = 0;
  String type = 'balance', unit = '', renewCycle = 'none';
  final name = TextEditingController();
  final base = TextEditingController();
}
