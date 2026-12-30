part of 'asset_service.dart';

/// 平台与商户查询。
/// v17：字典表（merchants/platform_category*）按账户库隔离——读过滤
/// `userId == 当前用户 OR userId IS NULL`（NULL = 系统预设全局共享），
/// 写操作显式写入当前 userId。
extension AssetServicePlatform on AssetService {
  Future<List<Merchant>> getAllMerchants() =>
      _readForCurrentSession(_db.getAllMerchants);

  Future<List<PlatformCategoryData>> getAllPlatformCategories() =>
      _readForCurrentSession(_db.getAllPlatformCategories);

  Future<int> insertPlatformCategory(PlatformCategoryCompanion category) =>
      _mutate(
        (userId) => _db.insertPlatformCategory(
          category.copyWith(userId: Value(userId)),
        ),
      );

  Future<bool> updatePlatformCategory(PlatformCategoryCompanion category) =>
      _mutate(
        (userId) => _db.updatePlatformCategory(
          category.copyWith(userId: Value(userId)),
          userId,
        ),
      );

  Future<void> deletePlatformCategory(int id) =>
      _mutate((userId) => _db.deletePlatformCategory(id, userId));

  Future<List<Merchant>> getMerchantsByPlatformCategory(
    int platformCategoryId,
  ) => _readForCurrentSession(
    (userId) => _db.getMerchantsByPlatformCategory(platformCategoryId, userId),
  );

  Future<int> insertMerchant(
    MerchantsCompanion merchant, {
    CommitAdmissionLease? admissionLease,
  }) => _mutate((userId) async {
    if (!merchant.name.present || merchant.name.value.trim().isEmpty) {
      throw StateError('商户名称不能为空');
    }
    await _assertMerchantNameAvailable(userId, merchant.name.value.trim());
    // P2（2026-10-28 验收 F3）：创建与更新共用父行业归属校验。
    await _assertCategoryOwned(
      userId,
      merchant.platformCategoryId.present
          ? merchant.platformCategoryId.value
          : null,
    );
    return _db.insertMerchant(
      merchant.copyWith(
        name: Value(merchant.name.value.trim()),
        userId: Value(userId),
      ),
    );
  }, admissionLease: admissionLease);

  Future<bool> updateMerchant(
    MerchantsCompanion merchant, {
    CommitAdmissionLease? admissionLease,
  }) => _mutate((userId) async {
    if (!merchant.id.present) throw StateError('商户不存在');
    // P2（2026-10-27）：商户归类也要校验父记录归属。
    await _assertCategoryOwned(
      userId,
      merchant.platformCategoryId.present
          ? merchant.platformCategoryId.value
          : null,
    );
    if (merchant.isActive.present && !merchant.isActive.value) {
      await _assertMerchantUnused(userId, merchant.id.value);
    }
    if (merchant.name.present) {
      if (merchant.name.value.trim().isEmpty) {
        throw StateError('商户名称不能为空');
      }
      await _assertMerchantNameAvailable(
        userId,
        merchant.name.value.trim(),
        exceptId: merchant.id.value,
      );
      merchant = merchant.copyWith(name: Value(merchant.name.value.trim()));
    }
    return _db.updateMerchant(merchant.copyWith(userId: Value(userId)), userId);
  }, admissionLease: admissionLease);

  /// 记住商户的定价币种（订阅约定价/续费价/原价用）。
  /// 只改写 currency_unit；系统预设商户也能改，因为「这家按美元计价」是
  /// 用户自己的观察，不是厂商数据。
  Future<void> updateMerchantCurrency({
    required int merchantId,
    required String currency,
    CommitAdmissionLease? admissionLease,
  }) => _mutate((userId) async {
    if (!PaidCurrency.isSupported(currency)) {
      throw StateError('不支持的币种: $currency');
    }
    final merchant = await _db.getMerchantById(merchantId, userId);
    if (merchant == null) throw StateError('商户不存在或不属于当前账户');
    if (merchant.currencyUnit == currency) return;
    await _db.updateMerchant(
      MerchantsCompanion(
        id: Value(merchantId),
        userId: Value(merchant.userId ?? userId),
        currencyUnit: Value(currency),
      ),
      merchant.userId ?? userId,
    );
  }, admissionLease: admissionLease);

  /// P2（2026-10-28 验收 F3）：创建与更新共用父行业归属校验。
  /// 只接受本账户私有行业或系统预设（user_id IS NULL）。
  Future<void> _assertCategoryOwned(String userId, int? categoryId) async {
    if (categoryId == null) return;
    if (await _db.getPlatformCategoryById(categoryId, userId) == null) {
      throw StateError('行业不存在或不属于当前账户');
    }
  }

  Future<void> _assertMerchantNameAvailable(
    String userId,
    String name, {
    int? exceptId,
  }) async {
    // 仅在本账户库自建 + 系统预设范围内查重，不探测其他账户库的机构。
    final all = await (_db.select(
      _db.merchants,
    )..where((m) => m.userId.equals(userId) | m.userId.isNull())).get();
    if (all.any((m) => m.id != exceptId && m.name.trim() == name)) {
      throw StateError('商户名称已存在，请使用不同名称');
    }
  }

  Future<void> _assertMerchantUnused(String userId, int id) async {
    // 仅检查本账户库的权益引用，不跨账户暴露其他账户库的数据。
    final reference =
        await (_db.select(_db.assetBase)
              ..where((a) => a.platformId.equals(id) & a.userId.equals(userId))
              ..limit(1))
            .getSingleOrNull();
    if (reference != null) throw StateError('该商户仍被权益使用，不能删除');
  }

  /// 保留预置商户和其他账户商户的只读语义。调用方可区分无操作和实际删除。
  Future<bool> softDeleteMerchant(int id) => _mutate((userId) async {
    final merchant = await _db.getMerchantById(id, userId);
    if (merchant == null || merchant.userId != userId || !merchant.isActive) {
      return false;
    }
    await _assertMerchantUnused(userId, id);
    return await _db.softDeleteMerchant(id, userId) == 1;
  });

  /// 重复检测：同平台 + 同卡号视为重复。
  Future<bool> checkDuplicate({
    required int platformId,
    String? cardNumber,
  }) async {
    if (cardNumber == null || cardNumber.isEmpty) return false;
    return _readForCurrentSession((userId) async {
      final merchant = await _db.getMerchantById(platformId, userId);
      if (merchant?.isActive != true) return false;
      final assets = await _db.getAllAssets(userId: userId);
      return assets.any(
        (asset) =>
            asset.platformId == platformId && asset.cardNumber == cardNumber,
      );
    });
  }
}
