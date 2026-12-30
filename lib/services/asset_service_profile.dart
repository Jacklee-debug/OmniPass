part of 'asset_service.dart';

Map<String, Object?> _profileValues<T>(Insertable<T> changes) =>
    changes.toColumns(false).map((name, expression) {
      if (expression is! Variable) {
        throw ArgumentError('编辑资料只接受字段值');
      }
      return MapEntry(name, expression.value);
    });

extension AssetServiceProfile on AssetService {
  /// Save the form against its opening snapshot. Identity, history and all
  /// changes stay inside the same admitted transaction and command receipt.
  Future<void> updateAssetProfile({
    required AssetDetail expected,
    required AssetBaseCompanion asset,
    required List<AssetItemsCompanion> items,
    AssetSubscriptionCompanion? subscription,
    bool convertLegacy = false,
    required String operationId,
    required CommitAdmissionLease admissionLease,
  }) {
    final assetId = expected.asset.id;
    final values = _profileValues(asset);
    const editable = {
      'id',
      'platform_id',
      'asset_type',
      'category_id',
      'sub_category',
      'name',
      'card_number',
      'binding_phone',
      'binding_email',
      'remark',
      'acquired_at',
      'effective_from',
      'effective_until',
      'value_unit',
    };
    if (!asset.id.present ||
        asset.id.value != assetId ||
        !editable.containsAll(values.keys)) {
      throw ArgumentError('不可变更权益标识或历史事实字段');
    }
    final oldSubscription = expected.extension is AssetSubscriptionData
        ? expected.extension as AssetSubscriptionData
        : null;
    return _mutate(
      (owner) => _receipts.runOrWrite<void>(
        userId: owner,
        operationId: operationId,
        commandType: 'asset.profile.update',
        payload: {
          'expectedAsset': expected.asset.toJson(),
          'expectedItems': expected.items.map((item) => item.toJson()).toList(),
          'expectedSubscription': oldSubscription?.toJson(),
          'asset': values,
          'convertLegacy': convertLegacy,
          'items': items.map(_profileValues).toList(),
          'subscription': subscription == null
              ? null
              : _profileValues(subscription),
        },
        action: () async {
          final current = await _db.getAssetById(assetId, userId: owner);
          final currentItems = await _db.getItemsByAsset(
            assetId,
            userId: owner,
          );
          if (expected.asset.userId != owner ||
              current == null ||
              jsonEncode(current.toJson()) !=
                  jsonEncode(expected.asset.toJson()) ||
              jsonEncode(currentItems.map((item) => item.toJson()).toList()) !=
                  jsonEncode(
                    expected.items.map((item) => item.toJson()).toList(),
                  )) {
            throw StateError('权益已变化，请重新打开编辑');
          }
          final previousSubscription = await _db.getSubscriptionExtension(
            assetId,
            userId: owner,
          );
          if (oldSubscription != null &&
              jsonEncode(previousSubscription?.toJson()) !=
                  jsonEncode(oldSubscription.toJson())) {
            throw StateError('订阅信息已变化，请重新打开编辑');
          }
          final ids = items
              .where((item) => item.id.present)
              .map((item) => item.id.value)
              .toList();
          final oldIds = currentItems.map((item) => item.id).toSet();
          if (ids.toSet().length != ids.length || !oldIds.containsAll(ids)) {
            throw StateError('条目已变化或不属于当前权益');
          }
          // Delete against the original type so legacy renewal classification is
          // preserved by the existing ledger-detachment logic.
          for (final item in currentItems.where(
            (item) => !ids.contains(item.id),
          )) {
            await _db.deleteItem(item.id, userId: owner);
          }
          // Legacy auxiliary renewals used 期. Keep their non-service meaning
          // when an existing item is reclassified as a service item.
          if (current.assetType == AssetTypes.subscription) {
            for (final old in currentItems.where(
              (item) =>
                  !const {'service', 'membership'}.contains(item.itemType) &&
                  items.any(
                    (next) =>
                        next.id.present &&
                        next.id.value == item.id &&
                        next.itemType.present &&
                        const {
                          'service',
                          'membership',
                        }.contains(next.itemType.value),
                  ),
            )) {
              await (_db.update(_db.transactionLedger)..where(
                    (row) =>
                        row.assetId.equals(assetId) &
                        row.itemId.equals(old.id) &
                        row.txType.equals('renewal'),
                  ))
                  .write(const TransactionLedgerCompanion(txUnit: Value('次')));
            }
          }
          final type = asset.assetType.present
              ? asset.assetType.value
              : current.assetType;
          // Legacy subscription amounts are signed day caches, not a quantity
          // to reinterpret as money. Quantified legacy models need conversion.
          if (type != current.assetType &&
              current.assetType != AssetTypes.subscription &&
              currentItems.isEmpty &&
              !current.itemsAuthoritative &&
              !convertLegacy) {
            throw StateError('旧权益变更计量模型需要明确确认转换，并保留当前数量与期限');
          }
          // Parent amounts are legacy caches once items are authoritative.
          // Different types have different units (e.g. overdue days are signed).
          // Keep user quantities in the item rows; never reinterpret old caches
          // as money/points or touch the historical cash ledger.
          final profile = type == current.assetType
              ? asset
              : asset.copyWith(
                  totalValue: const Value(0),
                  remainingValue: const Value(0),
                  usedValue: const Value(0),
                  frozenValue: const Value(0),
                  valueUnit: Value(switch (type) {
                    'points' => '积分',
                    'mileage' => '里程',
                    'subscription' => '天',
                    'stored_value' || 'credit' || 'debt' => '元',
                    _ => '',
                  }),
                );
          await updateAsset(profile, admissionLease: admissionLease);
          if (!AssetTypes.all.contains(type)) throw ArgumentError('不支持的权益类型');
          if (type == AssetTypes.points &&
              await _db.getPointsExtension(assetId, userId: owner) == null) {
            await _db.insertPointsExtension(
              AssetPointsCompanion.insert(
                assetId: assetId,
                legacySource: const Value(false),
              ),
              userId: owner,
            );
          }
          if (type == AssetTypes.storedValue &&
              await _db.getStoredValueExtension(assetId, userId: owner) ==
                  null) {
            await _db.insertStoredValueExtension(
              AssetStoredValueCompanion.insert(assetId: assetId),
              userId: owner,
            );
          }
          if (type == AssetTypes.subscription) {
            if (previousSubscription == null) {
              await _db.insertSubscriptionExtension(
                AssetSubscriptionCompanion.insert(assetId: assetId),
                userId: owner,
              );
            }
            if (subscription != null) {
              const fields = {
                'agreed_price_cents',
                'billing_cycle',
                'current_period_start',
                'current_period_end',
                'next_renew_date',
                'agreed_currency',
                'renew_price',
                'original_price',
                'auto_renew',
              };
              if (!fields.containsAll(_profileValues(subscription).keys)) {
                throw ArgumentError('不可变更订阅的历史实付字段');
              }
              if (subscription.agreedCurrency.present &&
                  subscription.agreedCurrency.value != null &&
                  !PaidCurrency.isSupported(
                    subscription.agreedCurrency.value,
                  )) {
                throw ArgumentError('不支持的约定币种');
              }
              if (subscription.agreedPriceCents.present) {
                AssetService._validateAgreedPrice(
                  subscription.agreedPriceCents.value,
                );
              }
              if (subscription.billingCycle.present) {
                AssetService._validateBillingCycle(
                  subscription.billingCycle.value,
                );
              }
              for (final price in [
                subscription.renewPrice,
                subscription.originalPrice,
              ]) {
                if (price.present &&
                    price.value != null &&
                    (!price.value!.isFinite || price.value! < 0)) {
                  throw ArgumentError('价格必须为有限非负数');
                }
              }
              await (_db.update(_db.assetSubscription)
                    ..where((row) => row.assetId.equals(assetId)))
                  .write(subscription);
            }
          }
          await _db.updateAsset(
            AssetBaseCompanion(
              id: Value(assetId),
              itemsAuthoritative: Value(
                convertLegacy ||
                    current.itemsAuthoritative ||
                    currentItems.isNotEmpty ||
                    items.isNotEmpty,
              ),
            ),
            userId: owner,
          );
          for (final item in items) {
            if ((item.userId.present && item.userId.value != owner) ||
                (item.assetId.present && item.assetId.value != assetId)) {
              throw StateError('不可变更条目归属');
            }
            if (item.id.present) {
              final old = currentItems.firstWhere(
                (old) => old.id == item.id.value,
              );
              await _db.updateItem(item.id.value, item, userId: owner);
              if (item.current.present &&
                  old.current != item.current.value &&
                  (!item.itemType.present ||
                      item.itemType.value == old.itemType) &&
                  (!item.unit.present || item.unit.value == old.unit)) {
                final delta = itemAfterDelta(
                  old.itemType,
                  item.current.value,
                  -old.current,
                );
                await _db.insertTransaction(
                  TransactionLedgerCompanion(
                    assetId: Value(assetId),
                    itemId: Value(old.id),
                    txType: const Value('adjust'),
                    txDirection: Value(delta >= 0 ? 'in' : 'out'),
                    txAmount: Value(delta.abs()),
                    txUnit: Value(old.unit),
                    balanceAfter: Value(item.current.value),
                    cashDirection: const Value('none'),
                    remark: const Value('完整编辑修正数量'),
                  ),
                  userId: owner,
                );
              }
            } else {
              await _db.insertItem(
                item.copyWith(userId: Value(owner), assetId: Value(assetId)),
              );
            }
          }
        },
        encode: (_) => '{}',
        decode: (_) {},
      ),
      admissionLease: admissionLease,
    );
  }
}
