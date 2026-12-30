part of 'add_asset_page.dart';

extension _AssetProfileEditing on _AddAssetPageState {
  String? _optionalText(TextEditingController controller) {
    final value = controller.text.trim();
    return value.isEmpty ? null : value;
  }

  Future<void> _loadEditingAsset() async {
    try {
      final service = ref.read(assetServiceProvider);
      final detail = await service.getAssetDetail(widget.assetId!);
      if (detail == null) throw StateError('权益不存在或不属于当前账户');
      final merchants = await service.getAllMerchants();
      if (!mounted) return;
      if (_editGeneration != SessionNotificationAction.commitEpoch.value) {
        throw const ExpiredBusinessIntent();
      }
      final asset = detail.asset;
      for (final draft in _items) {
        draft.dispose();
      }
      _items.clear();
      for (final item in detail.items) {
        _items.add(
          _ItemDraft(
              id: item.id,
              type: item.itemType,
              originalType: item.itemType,
              originalUnit: item.unit,
              name: item.name,
            )
            ..total.text = item.baseline == null
                ? ''
                : itemNumber(item.baseline!)
            ..current.text = itemNumber(item.current)
            ..state = item.state
            ..unit = item.unit
            ..startAt = item.startAt
            ..billingDay = item.billingDay
            ..dueDay = item.dueDay
            ..expiresAt = item.expiresAt
            ..termInherited = item.termInherited
            ..renewCycle = item.renewCycle ?? 'none'
            ..autoRenew = item.autoRenew,
        );
      }
      if (detail.items.isEmpty && !asset.itemsAuthoritative) {
        final type = switch (asset.assetType) {
          'stored_value' => 'balance',
          'subscription' => 'service',
          _ => asset.assetType,
        };
        _items.add(
          _ItemDraft(
              type: type,
              originalType: type,
              originalUnit: asset.valueUnit,
              name: assetTypeLabel(asset.assetType),
            )
            ..total.text = type == 'service' ? '' : asset.totalValue.toString()
            ..current.text = type == 'service'
                ? '0'
                : asset.remainingValue.toString()
            ..expiresAt = asset.effectiveUntil
            ..termInherited = asset.assetType != 'debt',
        );
      }
      if (detail.items.isEmpty &&
          !asset.itemsAuthoritative &&
          asset.assetType == 'points') {
        final batches = await service.getPointsBatchesForAsset(asset.id);
        final active = batches
            .where((batch) => batch.status == 'active')
            .toList();
        final sum = active.fold<double>(
          0,
          (sum, batch) => sum + batch.remainingAmount,
        );
        if (active.isNotEmpty &&
            (sum - asset.remainingValue).abs() < 0.000001) {
          for (final item in _items) {
            item.dispose();
          }
          _items.clear();
          for (final batch in active) {
            _items.add(
              _ItemDraft(
                  type: 'points',
                  originalType: 'points',
                  originalUnit: asset.valueUnit,
                  name: batch.source ?? '历史批次',
                )
                ..total.text = batch.originalAmount.toString()
                ..current.text = batch.remainingAmount.toString()
                ..expiresAt = batch.expiresAt
                ..termInherited = false,
            );
          }
        }
      }
      _refreshEdit(() {
        _editingDetail = detail;
        _merchants = merchants;
        _selectedPlatformId = detail.merchant == null
            ? null
            : asset.platformId.toString();
        _categoryId = asset.categoryId;
        _subCategory = asset.subCategory;
        _assetNameController.text = asset.name ?? '';
        _nameTouched = true;
        _remarkController.text = asset.remark ?? '';
        _accountController.text = asset.cardNumber ?? '';
        _phoneController.text = asset.bindingPhone ?? '';
        _emailController.text = asset.bindingEmail ?? '';
        _openDate = asset.effectiveFrom ?? asset.acquiredAt;
        _expireDate = asset.effectiveUntil;
        _isPermanent = asset.effectiveUntil == null;
        _priceCurrency = PaidCurrency.isSupported(detail.merchant?.currencyUnit)
            ? detail.merchant!.currencyUnit
            : PaidCurrency.cny;
        _showAllVarieties = false;
        _varietyOptions = {if (_subCategory != null) _subCategory!}.toList();
        final subscription = detail.extension;
        if (subscription is AssetSubscriptionData) {
          final cents = subscription.agreedPriceCents;
          _agreedPriceController.text = cents == null
              ? ''
              : (cents / 100).toStringAsFixed(2);
          _renewPriceController.text =
              subscription.renewPrice?.toString() ?? '';
          _originalPriceController.text =
              subscription.originalPrice?.toString() ?? '';
          _billingCycle = subscription.billingCycle;
          _autoRenew = subscription.autoRenew;
          if (detail.items.isEmpty && !asset.itemsAuthoritative) {
            for (final item in _items.where(
              (item) => isSubscriptionServiceItemType(item.type),
            )) {
              item.autoRenew = subscription.autoRenew;
            }
          }
        }
        if (subscription is AssetSubscriptionData) {
          _expireDate = subscription.currentPeriodEnd;
          _isPermanent = _expireDate == null;
          if (PaidCurrency.isSupported(subscription.agreedCurrency)) {
            _priceCurrency = subscription.agreedCurrency!;
          }
        }
        _initialExpiry = _isPermanent ? null : _expireDate;
        _initialOpenDate = _openDate;
        _initialItemsSignature = _itemsSignature;
        _initialTypeSignature = _typeSignature;
        // Existing values are user data. Type templates need confirmation.
        _pristineItemsSignature = '';
      });
      if (detail.merchant != null) {
        await _inferCategory(
          detail.merchant!,
          ++_merchantRequest,
          updateScene: false,
        );
        await _loadVarieties(detail.merchant!.name);
      }
      if (mounted &&
          _editGeneration == SessionNotificationAction.commitEpoch.value) {
        _refreshEdit(() => _loadingEdit = false);
      }
    } catch (error) {
      if (!mounted) return;
      _refreshEdit(() {
        _loadingEdit = false;
        _editLoadError = '读取权益失败：$error';
      });
    }
  }

  Future<void> _saveEditingProfile() async {
    final expected = _editingDetail!;
    final service = ref.read(assetServiceProvider);
    final category = _currentCategory;
    final type = _assetTypeFor();
    final expiry = _isPermanent ? null : _expireDate;
    final expiryChanged = expiry != _initialExpiry;
    final startChanged = _openDate != _initialOpenDate;
    final legacy = expected.items.isEmpty && !expected.asset.itemsAuthoritative;
    final convertLegacy =
        legacy &&
        (_itemsSignature != _initialItemsSignature ||
            type != expected.asset.assetType);
    final prior = expected.extension;
    final newSubscription = prior is! AssetSubscriptionData;
    final agreedCents = AmountInput.parse(_agreedPriceController.text).cents;
    final writeCurrency =
        _priceCurrencyTouched ||
        newSubscription ||
        (agreedCents != null && agreedCents != prior.agreedPriceCents);
    if (convertLegacy) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认转换旧权益'),
          content: Text(
            '${expected.merchant?.name ?? '未设置'} → ${_merchantNameFor()}\n${expected.asset.subCategory ?? '未标注'} → ${_subCategory ?? '未标注'}\n'
            '本次修改将采用当前条目管理数量和期限。旧积分批次保留为历史参考，之后按页面中的条目提醒和扣减。请先核对各批数量与独立到期日；仅修改账号等资料无需转换。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('返回核对'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认转换'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    final removed = expected.items
        .where((v) => !_items.any((d) => d.id == v.id))
        .map((e) => e.name)
        .toList();
    if (!convertLegacy &&
        (expected.asset.platformId != _merchantIdFor() ||
            _subCategory != expected.asset.subCategory ||
            removed.isNotEmpty)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认权益变更'),
          content: SingleChildScrollView(
            child: Text(
              '商户  ${expected.merchant?.name ?? '未设置'} → ${_merchantNameFor()}\n权益类型  ${expected.asset.subCategory ?? '未标注'} → ${_subCategory ?? '未标注'}\n\n${removed.isEmpty ? '保留现有条目' : '将移除  ${removed.join('、')}'}\n原有流水保留，修改数量将记录非现金修正。',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('返回核对'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认保存'),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !mounted ||
          _editGeneration != SessionNotificationAction.commitEpoch.value) {
        return;
      }
    }
    final notifications = await NotificationService.captureActionFor(service);
    await ref.read(appDatabaseProvider).transaction(() async {
      var merchantId = int.tryParse(_selectedPlatformId ?? '');
      if (_selectedPlatformId == 'custom') {
        final merchants = await service.getAllMerchants();
        merchantId =
            _matchingMerchant(merchants, _customPlatformName)?.id ??
            await service.insertMerchant(
              MerchantsCompanion.insert(
                name: _customPlatformName.trim(),
                category: 'custom',
                platformCategoryId: Value(_customMerchantTypeId),
                currencyUnit: Value(_priceCurrency),
              ),
              admissionLease: _editLease,
            );
      }
      if (merchantId == null) throw StateError('请选择商户');
      await service.updateAssetProfile(
        expected: expected,
        convertLegacy: convertLegacy,
        asset: AssetBaseCompanion(
          id: Value(expected.asset.id),
          platformId: Value(merchantId),
          name: Value(_assetNameController.text.trim()),
          categoryId: Value(category),
          subCategory: Value(_subCategory),
          assetType: Value(type),
          effectiveFrom: startChanged ? Value(_openDate) : const Value.absent(),
          effectiveUntil: expiryChanged ? Value(expiry) : const Value.absent(),
          cardNumber: Value(_optionalText(_accountController)),
          bindingPhone: Value(_optionalText(_phoneController)),
          bindingEmail: Value(_optionalText(_emailController)),
          remark: Value(_optionalText(_remarkController)),
        ),
        items: [
          for (var i = 0; i < _items.length && (!legacy || convertLegacy); i++)
            AssetItemsCompanion(
              id: _items[i].id == null
                  ? const Value.absent()
                  : Value(_items[i].id!),
              itemType: Value(_items[i].type),
              name: Value(
                _items[i].name.text.trim().isEmpty
                    ? '条目${i + 1}'
                    : _items[i].name.text.trim(),
              ),
              unit: Value(_draftUnit(_items[i])),
              baseline: Value(double.tryParse(_items[i].total.text)),
              startAt: Value(_items[i].startAt),
              state: Value(_items[i].state),
              billingDay: Value(_items[i].billingDay),
              dueDay: Value(_items[i].dueDay),
              current: Value(
                isSubscriptionServiceItemType(_items[i].type)
                    ? double.tryParse(_items[i].current.text) ?? 0
                    : double.parse(_items[i].current.text),
              ),
              expiresAt: Value(
                _items[i].termInherited &&
                        _items[i].type != 'debt' &&
                        (expiryChanged ||
                            _items[i].id == null ||
                            !expected.items
                                .firstWhere((e) => e.id == _items[i].id)
                                .termInherited)
                    ? expiry
                    : _items[i].expiresAt,
              ),
              termInherited: Value(_items[i].termInherited),
              renewCycle: Value(
                _items[i].renewCycle == 'none' ? null : _items[i].renewCycle,
              ),
              autoRenew: Value(_items[i].autoRenew),
              sortOrder: Value(i),
            ),
        ],
        subscription: type != 'subscription'
            ? null
            : AssetSubscriptionCompanion(
                agreedPriceCents: Value(agreedCents),
                agreedCurrency: writeCurrency
                    ? Value(_priceCurrency)
                    : const Value.absent(),
                billingCycle: Value(_billingCycle),
                renewPrice: Value(
                  double.tryParse(_renewPriceController.text.trim()),
                ),
                originalPrice: Value(
                  double.tryParse(_originalPriceController.text.trim()),
                ),
                autoRenew: newSubscription || _renewalChanged
                    ? Value(_effectiveAutoRenew)
                    : const Value.absent(),
                currentPeriodStart: startChanged || newSubscription
                    ? Value(_openDate)
                    : const Value.absent(),
                currentPeriodEnd: expiryChanged || newSubscription
                    ? Value(expiry)
                    : const Value.absent(),
                nextRenewDate: expiryChanged || newSubscription
                    ? Value(expiry)
                    : const Value.absent(),
              ),
        operationId: _saveOperationId,
        admissionLease: _editLease,
      );
    });
    _saveOperationId = const Uuid().v4();
    final synced = await attemptNotificationSync(notifications.run);
    if (!mounted ||
        _editGeneration != SessionNotificationAction.commitEpoch.value) {
      return;
    }
    showNotificationFeedback(
      ScaffoldMessenger.of(context),
      savedMessage: '权益已保存',
      synced: synced,
      action: notifications,
    );
    Navigator.of(context).pop(true);
  }
}
