import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import '../core/money/amount_format.dart';
import '../core/security/database_encryption_service.dart';

import 'package:crypto/crypto.dart';
import 'command_receipt_service.dart';
import 'database_context.dart';
import 'session_notification_action.dart';
import 'package:csv/csv.dart';
import 'package:drift/drift.dart';
import 'package:intl/intl.dart';
import '../core/constants/asset_categories.dart';
import '../core/constants/catalog_constants.dart';
import '../core/constants/asset_types.dart';
import '../core/constants/item_types.dart';
import '../core/constants/item_fields.dart';
import '../core/constants/asset_quantity.dart';
import '../core/constants/currency.dart';
import '../core/constants/subscription_billing_cycle.dart';
import '../core/money/amount_input.dart';
import '../core/money/fx_amount.dart';
import '../core/lifecycle/asset_lifecycle.dart';
import '../core/lifecycle/reconciliation_archive.dart';
import '../core/utils/date_utils.dart';
import '../database/app_database.dart';

part 'asset_service_reconciliation.dart';
part 'asset_service_io.dart';
part 'asset_transfer_stage.dart';
part 'asset_transfer_json_stream.dart';
part 'asset_transfer_file.dart';
part 'asset_transfer_export.dart';
part 'asset_service_items.dart';
part 'asset_service_profile.dart';
part 'asset_service_platform.dart';
part 'asset_service_statistics.dart';
part 'asset_service_waste.dart';
part 'asset_service_remaining.dart';
part 'asset_service_migration.dart';
part 'asset_service_transactions.dart';

/// 统一的权益服务
typedef CurrentUserIdResolver = Future<String?> Function();

class AssetService {
  final AppDatabase _db;
  final CurrentUserIdResolver _currentUserId;
  final DatabaseContext? databaseContext;
  Future<String> currentCatalogOwner() => _requireCurrentUserId();
  final CommitAdmissionClock reconciliationClock;
  late final CommandReceiptService _receipts = CommandReceiptService(_db);

  AssetService(
    this._db, {
    required CurrentUserIdResolver currentUserId,
    this.databaseContext,
    CommitAdmissionClock? reconciliationClock,
  }) : reconciliationClock = reconciliationClock ?? CommitAdmissionClock.system,
       _currentUserId = currentUserId;

  /// Capture before the first owner await. The same closed scalar lease is
  /// carried by Drift through nested RELEASE to the final native COMMIT.
  Future<T> _mutate<T>(
    Future<T> Function(String userId) action, {
    CommitAdmissionLease? admissionLease,
  }) async {
    final epoch = SessionNotificationAction.commitEpoch;
    final lease = admissionLease ?? epoch.capture(epoch.value);
    final userId = await _requireCurrentUserId();
    final guard = CommitAdmissionGuard(
      leases: [lease],
      ranges: const [],
      invalidLease: const ExpiredBusinessIntent(),
      invalidTime: const ExpiredBusinessIntent(),
    );
    guard.check();
    return _db.transaction(() async {
      await _db.requireCommitAdmission(guard);
      // Resolve again inside the transaction: an injected/session resolver can
      // change owner while transaction entry is awaiting without changing the
      // process epoch. Never substitute that owner or recapture the epoch.
      final transactionUserId = await _requireCurrentUserId();
      guard.check();
      if (transactionUserId != userId) {
        throw const ExpiredBusinessIntent();
      }
      final result = await action(userId);
      guard.check();
      return result;
    });
  }

  Future<String> _requireCurrentUserId() async {
    final epoch = SessionNotificationAction.commitEpoch.value;
    final userId = await _currentUserId();
    if (epoch != SessionNotificationAction.commitEpoch.value) {
      throw const ExpiredBusinessIntent();
    }
    if (userId == null || userId.isEmpty) {
      throw StateError('请先登录后再访问权益');
    }
    return userId;
  }

  Future<T> _readForCurrentSession<T>(
    Future<T> Function(String userId) read,
  ) async {
    final epoch = SessionNotificationAction.commitEpoch;
    final generation = epoch.value;
    final userId = await _requireCurrentUserId();
    final result = await read(userId);
    if (epoch.value != generation ||
        await _currentUserId() != userId ||
        epoch.value != generation) {
      throw const ExpiredBusinessIntent();
    }
    return result;
  }

  /// P2（2026-10-27 审计）：父记录必须属于本账户或系统预设（userId IS NULL）。
  ///
  /// 否则可保存跨账户引用：A 引用 B 的私有商户时写入会成功，
  /// 但 A 的完整 JSON 导出会因缺图引用而失败。
  Future<void> _assertPlatformOwned(String userId, int? platformId) async {
    if (platformId == null) return;
    final platform = await _db.getMerchantById(platformId, userId);
    if (platform == null) {
      throw StateError('商户不存在或不属于当前账户');
    }
  }

  Future<int> _updateOwnedAsset(
    AssetBaseCompanion asset, {
    required String userId,
  }) async {
    for (final value in [
      asset.totalValue,
      asset.remainingValue,
      asset.usedValue,
    ]) {
      if (value.present && !value.value.isFinite) {
        throw ArgumentError('余额变动后的数值必须有限');
      }
    }
    return _db.updateAsset(asset, userId: userId);
  }

  // ===== 平台相关 =====
  // ===== 权益相关 =====
  Future<List<AssetWithPlatform>> getAllAssetsWithPlatform() =>
      _readForCurrentSession(_assetsWithPlatformFor);

  Future<List<AssetWithPlatform>> _assetsWithPlatformFor(String userId) async {
    final assets = await _db.getAllAssets(userId: userId);
    final result = <AssetWithPlatform>[];

    for (final asset in assets) {
      final merchant = await _db.getMerchantById(asset.platformId, userId);
      result.add(AssetWithPlatform(asset: asset, merchant: merchant));
    }

    return result;
  }

  // Build 91 could classify a subscription by an auxiliary item. A matching
  // profile only allows us to look for an existing contract, never create one.
  static bool _hasLegacyContractProfile(
    AssetBaseData asset,
    List<AssetItem> items,
  ) =>
      asset.subCategory == '软件订阅' &&
      const {'credit', 'mileage', 'debt'}.contains(asset.assetType) &&
      items.any((i) => isSubscriptionServiceItemType(i.itemType));

  Future<AssetDetail?> getAssetDetail(int assetId) => _readForCurrentSession((
    userId,
  ) async {
    final asset = await _db.getAssetById(assetId, userId: userId);
    if (asset == null) return null;

    final merchant = await _db.getMerchantById(asset.platformId, userId);
    final transactions = await _db.getTransactionsByAsset(
      assetId,
      userId: userId,
    );

    dynamic extension;
    switch (asset.assetType) {
      case 'points':
        extension = await _db.getPointsExtension(assetId, userId: userId);
        break;
      case 'stored_value':
        extension = await _db.getStoredValueExtension(assetId, userId: userId);
        break;
      case 'subscription':
        extension = await _db.getSubscriptionExtension(assetId, userId: userId);
        break;
    }

    final items = await _db.getItemsByAsset(assetId, userId: userId);
    if (extension == null && _hasLegacyContractProfile(asset, items)) {
      extension = await _db.getSubscriptionExtension(assetId, userId: userId);
    }
    return AssetDetail(
      asset: asset,
      items: items,
      merchant: merchant,
      extension: extension,
      transactions: transactions,
    );
  });

  // ===== 积分卡相关 =====
  Future<int> createPointsAsset({
    required int platformId,
    required String name,
    String categoryId = 'travel',
    String? cardNumber,
    String? bindingPhone,
    String? bindingEmail,
    double initialPoints = 0,
    String pointsUnit = '积分',
    bool typedItems = false,
    double? exchangeRate,
    DateTime? effectiveUntil,
    String? remark,
    String? subCategory,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    if (typedItems && initialPoints != 0) {
      throw ArgumentError('条目模型的积分数量请填写在条目中');
    }
    // A-1：payload 只含决定结果的业务字段，重试必须命中同一回执。
    final payload = <String, Object?>{
      'platformId': platformId,
      'name': name.trim(),
      'categoryId': canonicalAssetCategoryId(categoryId),
      'cardNumber': cardNumber,
      'bindingPhone': bindingPhone,
      'bindingEmail': bindingEmail,
      'initialPoints': initialPoints,
      'pointsUnit': pointsUnit,
      'typedItems': typedItems,
      'exchangeRate': exchangeRate,
      'effectiveUntil': effectiveUntil?.toUtc().toIso8601String(),
      'remark': remark,
      'subCategory': subCategory,
    };
    return _mutate((userId) async {
      Future<int> write() async {
        await _assertPlatformOwned(userId, platformId);
        final now = DateTime.now();

        // 创建主权益
        final assetId = await _db.insertAsset(
          AssetBaseCompanion(
            userId: Value(userId),
            name: Value(name.trim()),
            platformId: Value(platformId),
            assetType: const Value('points'),
            categoryId: Value(canonicalAssetCategoryId(categoryId)),
            cardNumber: Value(cardNumber),
            bindingPhone: Value(bindingPhone),
            bindingEmail: Value(bindingEmail),
            totalValue: Value(initialPoints),
            remainingValue: Value(initialPoints),
            valueUnit: Value(pointsUnit),
            effectiveUntil: Value(effectiveUntil),
            remark: Value(remark),
            subCategory: Value(subCategory),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

        // 创建积分卡扩展
        final pointsExtensionId = await _db.insertPointsExtension(
          AssetPointsCompanion(
            assetId: Value(assetId),
            pointsUnit: Value(pointsUnit),
            legacySource: Value(!typedItems),
            exchangeRate: Value(exchangeRate),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
          userId: userId,
        );

        // 创建初始积分批次（归属扩展表 id）
        if (initialPoints > 0) {
          await _db.insertPointsBatch(
            PointsBatchCompanion(
              assetPointsId: Value(pointsExtensionId),
              source: const Value('初始'),
              originalAmount: Value(initialPoints),
              remainingAmount: Value(initialPoints),
              expiresAt: Value(effectiveUntil),
              createdAt: Value(now),
            ),
            userId: userId,
          );
        }

        return assetId;
      }

      return _receipts.runOrWrite<int>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.points.create',
        payload: payload,
        action: write,
        encode: (assetId) => jsonEncode({'assetId': assetId}),
        decode: (json) => (jsonDecode(json) as Map)['assetId'] as int,
      );
    }, admissionLease: admissionLease);
  }

  Future<int> createStoredValueAsset({
    required int platformId,
    required String name,
    String categoryId = 'commute',
    String? cardNumber,
    String? bindingPhone,
    String? bindingEmail,
    double initialBalance = 0,
    DateTime? effectiveUntil,
    String? remark,
    String? subCategory,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    // A-1：命令构造层生成一次 operationId，UI 重试沿用同一个。
    // payload 只包含决定结果的业务字段，不含租约或时间戳。
    final payload = <String, Object?>{
      'platformId': platformId,
      'name': name.trim(),
      'categoryId': canonicalAssetCategoryId(categoryId),
      'cardNumber': cardNumber,
      'bindingPhone': bindingPhone,
      'bindingEmail': bindingEmail,
      'initialBalance': initialBalance,
      'effectiveUntil': effectiveUntil?.toUtc().toIso8601String(),
      'remark': remark,
      'subCategory': subCategory,
    };
    return _mutate((userId) async {
      Future<int> write() async {
        await _assertPlatformOwned(userId, platformId);
        final now = DateTime.now();

        // 创建主权益
        final assetId = await _db.insertAsset(
          AssetBaseCompanion(
            userId: Value(userId),
            name: Value(name.trim()),
            platformId: Value(platformId),
            assetType: const Value('stored_value'),
            categoryId: Value(canonicalAssetCategoryId(categoryId)),
            cardNumber: Value(cardNumber),
            bindingPhone: Value(bindingPhone),
            bindingEmail: Value(bindingEmail),
            totalValue: Value(initialBalance),
            remainingValue: Value(initialBalance),
            valueUnit: const Value('元'),
            effectiveUntil: Value(effectiveUntil),
            remark: Value(remark),
            subCategory: Value(subCategory),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

        // 创建预存卡扩展
        await _db.insertStoredValueExtension(
          AssetStoredValueCompanion(
            assetId: Value(assetId),
            cardType: const Value('registered'),
            totalRecharged: Value(initialBalance),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
          userId: userId,
        );

        return assetId;
      }

      return _receipts.runOrWrite<int>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.stored_value.create',
        payload: payload,
        action: write,
        encode: (assetId) => jsonEncode({'assetId': assetId}),
        decode: (json) => (jsonDecode(json) as Map)['assetId'] as int,
      );
    }, admissionLease: admissionLease);
  }

  /// C-1：信用卡 / 欠款 / 里程三类此前只能借 `points` 资产表达，
  /// 统计时被算进积分。这里给它们独立资产类型（纯文本列，无需迁移）。
  Future<int> createCreditAsset({
    required int platformId,
    required String name,
    String categoryId = 'finance',
    double creditLimit = 0,
    String? cardNumber,
    DateTime? effectiveUntil,
    String? remark,
    String? subCategory,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) => _createTypedAsset(
    assetType: 'credit',
    commandType: 'asset.credit.create',
    valueUnit: '元',
    platformId: platformId,
    name: name,
    categoryId: categoryId,
    amount: creditLimit,
    cardNumber: cardNumber,
    effectiveUntil: effectiveUntil,
    remark: remark,
    subCategory: subCategory,
    operationId: operationId,
    admissionLease: admissionLease,
  );

  Future<int> createDebtAsset({
    required int platformId,
    required String name,
    String categoryId = 'finance',
    double owedAmount = 0,
    DateTime? effectiveUntil,
    String? remark,
    String? subCategory,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) => _createTypedAsset(
    assetType: 'debt',
    commandType: 'asset.debt.create',
    valueUnit: '元',
    platformId: platformId,
    name: name,
    categoryId: categoryId,
    amount: owedAmount,
    effectiveUntil: effectiveUntil,
    remark: remark,
    subCategory: subCategory,
    operationId: operationId,
    admissionLease: admissionLease,
  );

  Future<int> createMileageAsset({
    required int platformId,
    required String name,
    String categoryId = 'travel',
    double initialMiles = 0,
    DateTime? effectiveUntil,
    String? remark,
    String? subCategory,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) => _createTypedAsset(
    assetType: 'mileage',
    commandType: 'asset.mileage.create',
    valueUnit: '里程',
    platformId: platformId,
    name: name,
    categoryId: categoryId,
    amount: initialMiles,
    effectiveUntil: effectiveUntil,
    remark: remark,
    subCategory: subCategory,
    operationId: operationId,
    admissionLease: admissionLease,
  );

  Future<int> createItemAsset({
    required int platformId,
    required String name,
    String categoryId = 'other',
    String? subCategory,
    DateTime? effectiveUntil,
    String? remark,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) => _createTypedAsset(
    assetType: AssetTypes.other,
    commandType: 'asset.items.create',
    valueUnit: '',
    platformId: platformId,
    name: name,
    categoryId: categoryId,
    amount: 0,
    subCategory: subCategory,
    effectiveUntil: effectiveUntil,
    remark: remark,
    operationId: operationId,
    admissionLease: admissionLease,
  );

  Future<int> _createTypedAsset({
    required String assetType,
    required String commandType,
    required String valueUnit,
    required int platformId,
    required String name,
    required String categoryId,
    required double amount,
    String? cardNumber,
    DateTime? effectiveUntil,
    String? remark,
    String? subCategory,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    final payload = <String, Object?>{
      'assetType': assetType,
      'platformId': platformId,
      'name': name.trim(),
      'categoryId': canonicalAssetCategoryId(categoryId),
      'amount': amount,
      'cardNumber': cardNumber,
      'effectiveUntil': effectiveUntil?.toUtc().toIso8601String(),
      'remark': remark,
      'subCategory': subCategory,
    };
    return _mutate((userId) async {
      Future<int> write() async {
        await _assertPlatformOwned(userId, platformId);
        final now = DateTime.now();
        return _db.insertAsset(
          AssetBaseCompanion(
            userId: Value(userId),
            name: Value(name.trim()),
            platformId: Value(platformId),
            assetType: Value(assetType),
            categoryId: Value(canonicalAssetCategoryId(categoryId)),
            cardNumber: Value(cardNumber),
            // 额度/欠款/里程的数值由条目承载，主表余额不重复计一份。
            totalValue: const Value(0),
            remainingValue: const Value(0),
            valueUnit: Value(valueUnit),
            effectiveUntil: Value(effectiveUntil),
            remark: Value(remark),
            subCategory: Value(subCategory),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
      }

      return _receipts.runOrWrite<int>(
        userId: userId,
        operationId: operationId,
        commandType: commandType,
        payload: payload,
        action: write,
        encode: (assetId) => jsonEncode({'assetId': assetId}),
        decode: (json) => (jsonDecode(json) as Map)['assetId'] as int,
      );
    }, admissionLease: admissionLease);
  }

  Future<int> createSubscriptionAsset({
    required int platformId,
    required String name,
    String categoryId = 'media',
    String? cardNumber,
    String? bindingPhone,
    String? bindingEmail,
    String? planName,
    String billingCycle = 'monthly',
    double? originalPrice,
    double? actualPrice,
    DateTime? currentPeriodStart,
    DateTime? currentPeriodEnd,
    bool autoRenew = true,
    String? renewPaymentMethod,
    double? renewPrice,
    DateTime? nextRenewDate,
    String? remark,
    String? subCategory,
    int? agreedPriceCents,
    String agreedCurrency = 'CNY',
    bool recordCashEvent = false,
    String? cashDirection,
    int? paidAmountCents,
    String? paidCurrency,
    int? paidBaseCents,
    int? fxRateMicros,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    AssetService._validateAgreedPrice(agreedPriceCents);
    if (!PaidCurrency.isSupported(agreedCurrency)) {
      throw ArgumentError('不支持的约定币种');
    }
    _validateBillingCycle(billingCycle);
    AssetService._validateCashEvent(cashDirection, paidAmountCents);
    final money = AssetService._resolvePaidMoney(
      currency: paidCurrency,
      paidAmountCents: paidAmountCents,
      baseCents: paidBaseCents,
      rateMicros: fxRateMicros,
    );
    final resolvedCurrency = money.currency;
    // A-1：payload 只含决定结果的业务字段，重试必须命中同一回执。
    final payload = <String, Object?>{
      'platformId': platformId,
      'name': name.trim(),
      'categoryId': canonicalAssetCategoryId(categoryId),
      'cardNumber': cardNumber,
      'bindingPhone': bindingPhone,
      'bindingEmail': bindingEmail,
      'planName': planName,
      'billingCycle': billingCycle,
      'originalPrice': originalPrice,
      'actualPrice': actualPrice,
      'currentPeriodStart': currentPeriodStart?.toUtc().toIso8601String(),
      'currentPeriodEnd': currentPeriodEnd?.toUtc().toIso8601String(),
      'autoRenew': autoRenew,
      'renewPaymentMethod': renewPaymentMethod,
      'renewPrice': renewPrice,
      'nextRenewDate': nextRenewDate?.toUtc().toIso8601String(),
      'remark': remark,
      'subCategory': subCategory,
      'agreedPriceCents': agreedPriceCents,
      'agreedCurrency': agreedCurrency,
      'recordCashEvent': recordCashEvent,
      'cashDirection': cashDirection,
      'paidAmountCents': paidAmountCents,
      'paidCurrency': resolvedCurrency,
      'paidBaseCents': money.baseCents,
      'fxRateMicros': money.rateMicros,
    };
    return _mutate((userId) async {
      Future<int> write() async {
        await _assertPlatformOwned(userId, platformId);
        // P2（2026-10-27 审计）：订阅价格必须有限且非负。
        // double.tryParse 能接受 'Infinity'/'NaN'，直接持久化会让完整导出失败。
        for (final value in [actualPrice, originalPrice, renewPrice]) {
          if (value != null && (!value.isFinite || value < 0)) {
            throw ArgumentError('订阅金额必须是有限的非负数');
          }
        }
        final now = AppDateUtils.now();
        final startDate = currentPeriodStart ?? now;
        final endDate = currentPeriodEnd;

        // 创建主权益
        final assetId = await _db.insertAsset(
          AssetBaseCompanion(
            userId: Value(userId),
            name: Value(name.trim()),
            platformId: Value(platformId),
            assetType: const Value('subscription'),
            categoryId: Value(canonicalAssetCategoryId(categoryId)),
            cardNumber: Value(cardNumber),
            bindingPhone: Value(bindingPhone),
            bindingEmail: Value(bindingEmail),
            remainingValue: Value(
              (endDate?.difference(now).inDays.toDouble() ?? 0),
            ),
            valueUnit: const Value('天'),
            effectiveFrom: Value(startDate),
            effectiveUntil: Value(endDate),
            remark: Value(remark),
            subCategory: Value(subCategory),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );

        // 创建订阅扩展
        await _db.insertSubscriptionExtension(
          AssetSubscriptionCompanion(
            assetId: Value(assetId),
            planName: Value(planName),
            billingCycle: Value(billingCycle),
            currentPeriodStart: Value(startDate),
            currentPeriodEnd: Value(endDate),
            originalPrice: Value(originalPrice),
            actualPrice: Value(actualPrice),
            agreedPriceCents: Value(agreedPriceCents),
            agreedCurrency: Value(agreedCurrency),
            autoRenew: Value(autoRenew),
            renewPaymentMethod: Value(renewPaymentMethod),
            renewPrice: Value(renewPrice ?? actualPrice),
            nextRenewDate: Value(nextRenewDate ?? endDate),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
          userId: userId,
        );

        // A1-3：只有调用方显式声明了现金事件才写购买流水；
        // 旧路径保持「创建不产生流水」的既有行为。
        if (recordCashEvent ||
            cashDirection != null ||
            paidAmountCents != null) {
          await _db.insertTransaction(
            TransactionLedgerCompanion(
              assetId: Value(assetId),
              txType: const Value('purchase'),
              txDirection: const Value('in'),
              txAmount: const Value(1),
              txUnit: const Value('期'),
              cashDirection: Value(cashDirection),
              paidAmountCents: Value(paidAmountCents),
              paidCurrency: Value(resolvedCurrency),
              paidBaseCents: Value(money.baseCents),
              fxRateMicros: Value(money.rateMicros),
              remark: const Value('订阅开通'),
              createdAt: Value(now),
            ),
            userId: userId,
          );
        }

        return assetId;
      }

      return _receipts.runOrWrite<int>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.subscription.create',
        payload: payload,
        action: write,
        encode: (assetId) => jsonEncode({'assetId': assetId}),
        decode: (json) => (jsonDecode(json) as Map)['assetId'] as int,
      );
    }, admissionLease: admissionLease);
  }

  /// Confirm or clear the CNY amount per billing period without recording cash.
  /// Bind the change to the agreement the user reviewed before opening the form.
  Future<void> updateSubscriptionAgreement(
    int assetId, {
    required int? agreedPriceCents,
    required String billingCycle,
    required int? expectedAgreedPriceCents,
    required String expectedBillingCycle,
    String? agreedCurrency,
    String? expectedAgreedCurrency,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    _validateAgreedPrice(agreedPriceCents);
    _validateBillingCycle(billingCycle);
    if (agreedCurrency != null && !PaidCurrency.isSupported(agreedCurrency)) {
      throw ArgumentError('不支持的约定币种');
    }
    await _mutate((userId) async {
      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.subscription.agreement',
        payload: {
          'assetId': assetId,
          'agreedPriceCents': agreedPriceCents,
          'billingCycle': billingCycle,
          'expectedAgreedPriceCents': expectedAgreedPriceCents,
          'expectedBillingCycle': expectedBillingCycle,
          'agreedCurrency': agreedCurrency,
          'expectedAgreedCurrency': expectedAgreedCurrency,
        },
        action: () async {
          final asset = await _db.getAssetById(assetId, userId: userId);
          if (asset?.assetType != 'subscription') {
            throw StateError('订阅不存在或不属于当前账户');
          }
          final previous = await _db.getSubscriptionExtension(
            assetId,
            userId: userId,
          );
          if (previous == null) throw StateError('订阅信息不存在');
          if (previous.agreedPriceCents != expectedAgreedPriceCents ||
              previous.billingCycle != expectedBillingCycle ||
              (agreedCurrency != null &&
                  previous.agreedCurrency != expectedAgreedCurrency)) {
            throw StateError('订阅约定已变化，请重新打开确认');
          }
          if (previous.agreedPriceCents == agreedPriceCents &&
              previous.billingCycle == billingCycle &&
              (agreedCurrency == null ||
                  previous.agreedCurrency == agreedCurrency)) {
            return true;
          }
          await (_db.update(
            _db.assetSubscription,
          )..where((row) => row.id.equals(previous.id))).write(
            AssetSubscriptionCompanion(
              agreedPriceCents: Value(agreedPriceCents),
              billingCycle: Value(billingCycle),
              agreedCurrency: agreedCurrency == null
                  ? const Value.absent()
                  : Value(agreedCurrency),
              updatedAt: Value(AppDateUtils.now()),
            ),
          );
          return true;
        },
        encode: (_) => '{}',
        decode: (_) => true,
      );
    }, admissionLease: admissionLease);
  }

  /// Record the payment of a newly registered non-subscription asset.
  /// Quantities were supplied by the item form and must not be credited again.
  Future<void> recordInitialAcquisition({
    required int assetId,
    required String operationId,
    required String? cashDirection,
    int? paidAmountCents,
    String? paidCurrency,
    int? paidBaseCents,
    int? fxRateMicros,
    required CommitAdmissionLease admissionLease,
  }) async {
    _validateCashEvent(cashDirection, paidAmountCents);
    final money = _resolvePaidMoney(
      currency: paidCurrency,
      paidAmountCents: paidAmountCents,
      baseCents: paidBaseCents,
      rateMicros: fxRateMicros,
    );
    await _mutate(
      (owner) => _receipts.runOrWrite<bool>(
        userId: owner,
        operationId: operationId,
        commandType: 'asset.initial.purchase',
        payload: {
          'assetId': assetId,
          'cashDirection': cashDirection,
          'amount': paidAmountCents,
          'currency': money.currency,
          'base': money.baseCents,
          'rate': money.rateMicros,
        },
        action: () async {
          await _assertAssetOwned(assetId, owner);
          await _db.insertTransaction(
            TransactionLedgerCompanion(
              assetId: Value(assetId),
              txType: const Value('purchase'),
              txDirection: const Value('in'),
              txAmount: const Value(1),
              txUnit: const Value('项'),
              cashDirection: Value(cashDirection),
              paidAmountCents: Value(paidAmountCents),
              paidCurrency: Value(money.currency),
              paidBaseCents: Value(money.baseCents),
              fxRateMicros: Value(money.rateMicros),
              remark: const Value('新购登记，权益数量以条目为准'),
            ),
            userId: owner,
          );
          return true;
        },
        encode: (_) => '{}',
        decode: (_) => true,
      ),
      admissionLease: admissionLease,
    );
  }

  // ===== 交易相关 =====

  /// Extend one explicitly selected deadline. This updates dates only and does
  /// not manufacture a payment or change historical points batches.
  Future<void> renewAssetExpiry(
    int assetId,
    DateTime expiresAt, {
    required DateTime? expectedExpiresAt,
    int? itemId,
    Value<DateTime?> expectedContractEnd = const Value.absent(),
    bool independentTerm = false,
    bool recordCashEvent = false,
    String? cashDirection,
    int? paidAmountCents,
    String? paidCurrency,
    int? paidBaseCents,
    int? fxRateMicros,
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) async {
    AssetService._validateCashEvent(cashDirection, paidAmountCents);
    final money = AssetService._resolvePaidMoney(
      currency: paidCurrency,
      paidAmountCents: paidAmountCents,
      baseCents: paidBaseCents,
      rateMicros: fxRateMicros,
    );
    final resolvedCurrency = money.currency;
    // A caller must not publish a renewal after only an inner RELEASE.
    // ignore: invalid_use_of_internal_member
    if (!identical(_db.resolvedEngine, _db)) {
      throw StateError('续期必须独立提交，不能在外层事务中执行');
    }
    final payload = <String, Object?>{
      'assetId': assetId,
      'expiresAt': expiresAt.toUtc().toIso8601String(),
      'expectedExpiresAt': expectedExpiresAt?.toUtc().toIso8601String(),
      if (independentTerm) 'independentTerm': true,
      if (expectedContractEnd.present)
        'expectedContractEnd': expectedContractEnd.value
            ?.toUtc()
            .toIso8601String(),
      'itemId': itemId,
      'recordCashEvent': recordCashEvent,
      'cashDirection': cashDirection,
      'paidAmountCents': paidAmountCents,
      'paidCurrency': resolvedCurrency,
      'paidBaseCents': money.baseCents,
      'fxRateMicros': money.rateMicros,
    };
    await _mutate((userId) async {
      Future<bool> write() async {
        final asset = await _db.getAssetById(assetId, userId: userId);
        if (asset == null) throw StateError('权益不存在或不属于当前账户');
        final items = await _db.getItemsByAsset(assetId, userId: userId);
        AssetItem? target;
        if (items.isNotEmpty) {
          if (itemId == null && items.length != 1) {
            throw StateError('请选择本次要续期的条目');
          }
          target = itemId == null
              ? items.single
              : items.where((item) => item.id == itemId).firstOrNull;
          if (target == null) throw StateError('续期条目已删除或不属于当前权益');
          if (const {'usage_quota', 'debt'}.contains(target.itemType)) {
            throw StateError('该条目请单独核对期限');
          }
        } else if (asset.itemsAuthoritative || itemId != null) {
          throw StateError('暂无可续期条目，请重新读取权益');
        }
        final previous =
            target?.expiresAt ?? (target == null ? asset.effectiveUntil : null);
        if (previous != expectedExpiresAt) {
          throw StateError('到期日期已变化，请重新读取后续期');
        }
        final date = DateTime(expiresAt.year, expiresAt.month, expiresAt.day);
        final today = AppDateUtils.renewalBase(null, DateTime.now());
        final previousDay = previous == null
            ? null
            : DateTime(previous.year, previous.month, previous.day);
        if (date.isBefore(today) ||
            (previousDay != null && !date.isAfter(previousDay))) {
          throw ArgumentError('续期日期不能早于今天，且必须晚于原到期日');
        }
        final classified = asset.assetType == 'subscription';
        final contract = classified || _hasLegacyContractProfile(asset, items)
            ? await _db.getSubscriptionExtension(assetId, userId: userId)
            : null;
        final isSubscription = classified || contract != null;
        final end = contract?.currentPeriodEnd;
        if (expectedContractEnd.present &&
            (contract == null || end != expectedContractEnd.value)) {
          throw StateError('订阅期限已变化，请重新读取后续期');
        }
        if (independentTerm && (target == null || target.termInherited)) {
          throw StateError('条目期限归属已变化，请重新读取');
        }
        // The parent renewal action supports old sole service rows without
        // termInherited. An explicit independent item edit never takes this path.
        final primary =
            target != null &&
            isSubscriptionServiceItemType(target.itemType) &&
            (target.termInherited ||
                (previous == end &&
                    items
                            .where(
                              (i) => isSubscriptionServiceItemType(i.itemType),
                            )
                            .length ==
                        1));
        final renewsService =
            isSubscription && !independentTerm && (target == null || primary);
        if (renewsService &&
            end != null &&
            (!date.isAfter(DateTime(end.year, end.month, end.day)) ||
                (!expectedContractEnd.present && previous != end))) {
          throw StateError('合同期限已变化或新日期未延长合同，请重新核对');
        }
        if (target != null) {
          await _db.updateItem(
            target.id,
            AssetItemsCompanion(expiresAt: Value(date)),
            userId: userId,
          );
        }
        // Only a service renewal can move the inherited subscription period.
        for (final sibling in items) {
          if (sibling.id == target?.id) continue;
          // A repayment deadline belongs to its bill. Within a subscription
          // only the service period can move any inherited expiry.
          if (!sibling.termInherited ||
              sibling.itemType == 'debt' ||
              (isSubscription && !renewsService)) {
            continue;
          }
          final siblingExpiry = sibling.expiresAt;
          if (siblingExpiry != null && !date.isAfter(siblingExpiry)) continue;
          await _db.updateItem(
            sibling.id,
            AssetItemsCompanion(expiresAt: Value(date)),
            userId: userId,
          );
        }
        // Keep the contract term separate from the next deadline shown in
        // lists. An earlier add-on must never become the subscription period.
        DateTime? parentExpiry = date;
        if (isSubscription) {
          if (!renewsService) parentExpiry = asset.effectiveUntil;
        } else if (items.isNotEmpty) {
          parentExpiry = AssetFactProjection(
            asset: asset,
            items: await _db.getItemsByAsset(assetId, userId: userId),
          ).effectiveUntil;
        }
        await _db.updateAsset(
          AssetBaseCompanion(
            id: Value(assetId),
            effectiveUntil: Value(parentExpiry),
            updatedAt: Value(DateTime.now()),
          ),
          userId: userId,
        );
        if (renewsService) {
          final extension = contract;
          if (extension != null) {
            await (_db.update(
              _db.assetSubscription,
            )..where((row) => row.id.equals(extension.id))).write(
              AssetSubscriptionCompanion(
                currentPeriodEnd: Value(date),
                nextRenewDate: Value(date),
                updatedAt: Value(DateTime.now()),
              ),
            );
          }
        }
        // A1-3：续期同样支持实付采集；未声明现金事件时不写流水。
        if (recordCashEvent ||
            cashDirection != null ||
            paidAmountCents != null) {
          await _db.insertTransaction(
            TransactionLedgerCompanion(
              assetId: Value(assetId),
              itemId: Value(target?.id),
              txType: const Value('renewal'),
              txDirection: const Value('in'),
              txAmount: const Value(1),
              // An auxiliary deadline changes once; it buys no service period.
              txUnit: Value(isSubscription && !renewsService ? '次' : '期'),
              cashDirection: Value(cashDirection),
              paidAmountCents: Value(paidAmountCents),
              paidCurrency: Value(resolvedCurrency),
              paidBaseCents: Value(money.baseCents),
              fxRateMicros: Value(money.rateMicros),
              remark: const Value('续期'),
              createdAt: Value(DateTime.now()),
            ),
            userId: userId,
          );
        }
        return true;
      }

      await _receipts.runOrWrite<bool>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.renew_expiry',
        payload: payload,
        action: write,
        encode: (_) => '{}',
        decode: (_) => true,
      );
    }, admissionLease: admissionLease);
  }

  Future<int> updateAsset(
    AssetBaseCompanion asset, {
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) {
    final payload = <String, Object?>{
      'assetId': asset.id.present ? asset.id.value : null,
      'name': asset.name.present ? asset.name.value : '#absent',
      'platformId': asset.platformId.present
          ? asset.platformId.value
          : '#absent',
      'assetType': asset.assetType.present ? asset.assetType.value : '#absent',
      'categoryId': asset.categoryId.present
          ? canonicalAssetCategoryId(asset.categoryId.value)
          : '#absent',
      'subCategory': asset.subCategory.present
          ? asset.subCategory.value
          : '#absent',
      'cardNumber': asset.cardNumber.present
          ? asset.cardNumber.value
          : '#absent',
      'bindingPhone': asset.bindingPhone.present
          ? asset.bindingPhone.value
          : '#absent',
      'bindingEmail': asset.bindingEmail.present
          ? asset.bindingEmail.value
          : '#absent',
      'totalValue': asset.totalValue.present
          ? asset.totalValue.value
          : '#absent',
      'usedValue': asset.usedValue.present ? asset.usedValue.value : '#absent',
      'remainingValue': asset.remainingValue.present
          ? asset.remainingValue.value
          : '#absent',
      'frozenValue': asset.frozenValue.present
          ? asset.frozenValue.value
          : '#absent',
      'giftedValue': asset.giftedValue.present
          ? asset.giftedValue.value
          : '#absent',
      'valueUnit': asset.valueUnit.present ? asset.valueUnit.value : '#absent',
      'status': asset.status.present ? asset.status.value : '#absent',
      'isRealName': asset.isRealName.present
          ? asset.isRealName.value
          : '#absent',
      'isTransferable': asset.isTransferable.present
          ? asset.isTransferable.value
          : '#absent',
      'activatedAt': asset.activatedAt.present
          ? asset.activatedAt.value?.toUtc().toIso8601String()
          : '#absent',
      'effectiveFrom': asset.effectiveFrom.present
          ? asset.effectiveFrom.value?.toUtc().toIso8601String()
          : '#absent',
      'effectiveUntil': asset.effectiveUntil.present
          ? asset.effectiveUntil.value?.toUtc().toIso8601String()
          : '#absent',
      'lastUsedAt': asset.lastUsedAt.present
          ? asset.lastUsedAt.value?.toUtc().toIso8601String()
          : '#absent',
      'acquireChannel': asset.acquireChannel.present
          ? asset.acquireChannel.value
          : '#absent',
      'acquireCost': asset.acquireCost.present
          ? asset.acquireCost.value
          : '#absent',
      'remark': asset.remark.present ? asset.remark.value : '#absent',
      'sortOrder': asset.sortOrder.present ? asset.sortOrder.value : '#absent',
    };
    return _mutate((userId) async {
      Future<int> write() async {
        if (!asset.id.present ||
            await _db.getAssetById(asset.id.value, userId: userId) == null) {
          throw StateError('权益不存在');
        }
        // P2（2026-10-27 审计）：更新同样要校验父记录归属。
        if (asset.platformId.present) {
          await _assertPlatformOwned(userId, asset.platformId.value);
        }
        final normalized = asset.categoryId.present
            ? asset.copyWith(
                categoryId: Value(
                  canonicalAssetCategoryId(asset.categoryId.value),
                ),
              )
            : asset;
        return _db.updateAsset(normalized, userId: userId);
      }

      return _receipts.runOrWrite<int>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.update',
        payload: payload,
        action: write,
        encode: (rows) => jsonEncode({'rows': rows}),
        decode: (json) => (jsonDecode(json) as Map)['rows'] as int,
      );
    }, admissionLease: admissionLease);
  }

  Future<void> deleteAsset(
    int assetId, {
    String? operationId,
    CommitAdmissionLease? admissionLease,
  }) => _mutate((userId) async {
    return _receipts.runOrWrite<void>(
      userId: userId,
      operationId: operationId,
      commandType: 'asset.delete',
      payload: {'assetId': assetId},
      action: () => _db.softDeleteAsset(assetId, userId: userId),
      encode: (_) => '{}',
      decode: (_) {},
    );
  }, admissionLease: admissionLease);

  Future<void> batchDeleteAssets(List<int> assetIds, {String? operationId}) {
    // 顺序不影响结果：按 ID 排序后再算 payload，避免同一批不同顺序被判成冲突。
    final ids = List<int>.of(assetIds)..sort();
    return _mutate((userId) async {
      return _receipts.runOrWrite<void>(
        userId: userId,
        operationId: operationId,
        commandType: 'asset.batch_delete',
        payload: {'assetIds': ids},
        action: () async {
          for (final id in ids) {
            await _db.softDeleteAsset(id, userId: userId);
          }
        },
        encode: (_) => '{}',
        decode: (_) {},
      );
    });
  }

  /// A1-3：现金事件的两步采集校验（保存接口，不只靠 UI）。
  ///
  /// 合法组合：
  /// - `out` / `in` + 有限非负金额，或金额未知（null）
  /// - `none` + 0（确认免费）或 null（无现金事件）
  /// - null + null（事件性质待确认）
  ///
  /// 拒绝：有金额无方向、`none` 带正金额、`out`/`in` 带 0、负数、未知方向。
  /// 汇率分母：1 外币 = rate / kFxRateOne 人民币。
  static const int kFxRateOne = kFxMicrosPerUnit;

  static void _validateAgreedPrice(int? cents) {
    if (cents != null && (cents < 0 || cents > kAmountMaxCents)) {
      throw ArgumentError('订阅约定价超出单笔允许范围');
    }
  }

  static void _validateBillingCycle(String billingCycle) {
    if (SubscriptionBillingCycle.fromId(billingCycle) == null) {
      throw ArgumentError('订阅付费周期无效');
    }
  }

  static void _validateCashEvent(String? direction, int? paidAmountCents) {
    const allowed = {'out', 'in', 'none'};
    if (direction != null && !allowed.contains(direction)) {
      throw ArgumentError('现金方向必须是 out / in / none，或留空表示未分类');
    }
    if (paidAmountCents != null &&
        (paidAmountCents < 0 || paidAmountCents > kAmountMaxCents)) {
      throw ArgumentError('实付金额超出单笔允许范围');
    }
    if (paidAmountCents != null && direction == null) {
      throw ArgumentError('填写了实付金额时必须声明现金方向');
    }
    if (paidAmountCents == 0 && direction != 'none') {
      throw ArgumentError('实付 0 表示确认免费，方向必须是 none');
    }
    if (paidAmountCents != null && paidAmountCents > 0 && direction == 'none') {
      throw ArgumentError('方向为 none（无现金事件）时不能记录实付金额');
    }
  }

  /// 实付币种：金额为空时币种必须为空；有金额时默认 CNY 并校验白名单。
  /// 实付金额 + 币种 + 本位币折算（v20）。
  ///
  /// 规则：人民币付款折算额等于原金额、汇率记 1.0；外币付款必须给出
  /// 折算额或汇率（不联网取实时汇率），两者至少一个，缺一即拒绝。
  static ({String? currency, int? baseCents, int? rateMicros})
  _resolvePaidMoney({
    required String? currency,
    required int? paidAmountCents,
    int? baseCents,
    int? rateMicros,
  }) {
    final resolved = _resolvePaidCurrency(currency, paidAmountCents);
    if (paidAmountCents == null) {
      if (baseCents != null || rateMicros != null) {
        throw ArgumentError('没有实付金额时不需要折算');
      }
      return (currency: null, baseCents: null, rateMicros: null);
    }
    if (resolved == PaidCurrency.cny) {
      if ((baseCents != null && baseCents != paidAmountCents) ||
          (rateMicros != null && rateMicros != kFxRateOne)) {
        throw ArgumentError('人民币付款的折算额必须等于原金额');
      }
      return (
        currency: resolved,
        baseCents: paidAmountCents,
        rateMicros: kFxRateOne,
      );
    }
    if (paidAmountCents <= 0) {
      throw ArgumentError('外币付款金额必须大于 0');
    }
    var base = baseCents;
    var rate = rateMicros;
    if (base != null && base <= 0) {
      throw ArgumentError(
        '折算成人民币的金额必须大于 0（当前 ${formatAmount(base / 100)} 元），'
        '请检查汇率方向：应填「1 外币 = ? 元」，不是「1 元 = ? 外币」',
      );
    }
    if (rate != null && rate <= 0) throw ArgumentError('汇率必须大于 0');
    if ((base != null && base > kPortableIntegerLimit) ||
        (rate != null && rate > kPortableIntegerLimit)) {
      throw ArgumentError('折算金额或汇率超出迁移支持范围');
    }
    if (base != null &&
        rate != null &&
        !isConsistentFxPair(paidAmountCents, base, rate)) {
      throw ArgumentError('汇率与折算人民币金额不一致，请核对');
    }
    if (base == null) {
      if (rate == null) {
        throw ArgumentError('外币付款需要填写汇率，或直接填写折算成人民币的金额');
      }
      base = _roundedFxRatio(paidAmountCents, rate, kFxRateOne);
      if (base <= 0) {
        throw ArgumentError(
          '按这个汇率折算后金额为 0 元，请检查汇率是否填反：'
          '应填「1 外币 = ? 元」，不是「1 元 = ? 外币」',
        );
      }
    }
    // 两者都存：只给了折算额就反算汇率，保证回执与导出可复核。
    rate ??= _roundedFxRatio(base, kFxRateOne, paidAmountCents);
    if (rate <= 0) throw ArgumentError('汇率精度不足');
    return (currency: resolved, baseCents: base, rateMicros: rate);
  }

  static int _roundedFxRatio(int left, int right, int divisor) {
    final result = roundedFxRatio(left, right, divisor);
    if (result > BigInt.from(kPortableIntegerLimit)) {
      throw ArgumentError('折算金额或汇率超出迁移支持范围');
    }
    return result.toInt();
  }

  static String? _resolvePaidCurrency(String? currency, int? paidAmountCents) {
    if (paidAmountCents == null) {
      // null = 金额未知，此时不需要币种。
      // 0 = 确认免费，按既有契约仍记 CNY（「免费」发生在该币种下）。
      if (currency != null && currency.isNotEmpty) {
        throw ArgumentError('没有实付金额时不需要币种');
      }
      return null;
    }
    final resolved = (currency == null || currency.isEmpty)
        ? PaidCurrency.cny
        : currency;
    if (!PaidCurrency.isSupported(resolved)) {
      throw ArgumentError('不支持的币种：$resolved');
    }
    return resolved;
  }

  String? validateAssetInput({
    required String? platformId,
    required String assetName,
    required String balance,
    required String categoryId,
  }) {
    if (platformId == null) return '请选择商户';
    if (assetName.trim().isEmpty) return '请输入权益名称';
    final balanceValue = double.tryParse(balance);
    if (balanceValue == null || !balanceValue.isFinite || balanceValue < 0) {
      return '请输入有效的余额数值';
    }
    return null; // 验证通过
  }

  // ===== 统计方法 =====
}

class AssetWithPlatform {
  final AssetBaseData asset;
  final Merchant? merchant;

  AssetWithPlatform({required this.asset, this.merchant});
}

class AssetDetail {
  final List<AssetItem> items;
  final AssetBaseData asset;
  final Merchant? merchant;
  final dynamic extension;
  final List<TransactionLedgerData> transactions;

  AssetDetail({
    required this.asset,
    this.merchant,
    this.extension,
    required this.transactions,
    this.items = const [],
  });
}
