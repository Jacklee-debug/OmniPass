import 'dart:async';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/backends.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;

import '../core/storage/app_paths.dart';
import '../core/qa_data_dir.dart';
import '../core/security/database_encryption_service.dart';
import '../core/security/pre_migration_backup.dart';

import '../core/constants/catalog_constants.dart';
import '../core/constants/asset_quantity.dart';
import '../core/constants/item_fields.dart';
import '../core/constants/item_types.dart';

part 'app_database.g.dart';
part 'commit_admission.dart';

// ===== 平台分类 =====
class PlatformCategory extends Table {
  IntColumn get id => integer().autoIncrement()();
  // 字典归属：NULL = 系统预设（全局共享），非空 = 该账户库自建（隔离）。
  TextColumn get userId => text().nullable()();
  TextColumn get name => text().withLength(min: 1, max: 50)();
  // v7：自定义行业——所属子分类（label）与默认权益大类（用于新权益自动推断）
  TextColumn get subCatKey => text().nullable()();
  TextColumn get defaultAssetCategory => text().nullable()();
  TextColumn get icon => text().withDefault(const Constant('📦'))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 平台分类与场景关联（多对多）=====
class PlatformCategoryAssetType extends Table {
  IntColumn get platformCategoryId => integer()();
  TextColumn get assetCategoryId => text().withLength(min: 1, max: 30)();
  // 字典归属：NULL = 系统预设（全局共享），非空 = 该账户库自建（隔离）。
  TextColumn get userId => text().nullable()();

  @override
  Set<Column> get primaryKey => {platformCategoryId, assetCategoryId};
}

// ===== 权益条目（v9）：一权益多条目（余额/次数/积分/会员期） =====
class AssetItems extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get userId => text()();
  IntColumn get assetId => integer()();
  // 类型目录见 item_types.dart，旧标识按原值保存。
  TextColumn get itemType => text()();
  TextColumn get name => text()();
  TextColumn get unit => text().withDefault(const Constant('次'))();
  // v10：初始总量 + 当前剩余（类型化双值；字段按业务性质可空，不机械对齐）
  RealColumn get baseline => real().nullable()(); // 初始/总量/累计（可空）
  RealColumn get current =>
      real().withDefault(const Constant(0))(); // 当前余额/剩余/可用/欠款
  TextColumn get state => text().nullable()(); // 服务状态（service 类型：有效/暂停/到期）
  DateTimeColumn get expiresAt => dateTime().nullable()(); // 到期日/还款期限
  DateTimeColumn get startAt => dateTime().nullable()(); // 开通日期
  IntColumn get billingDay => integer().nullable()(); // 账单日（每月 N 日）
  IntColumn get dueDay => integer().nullable()(); // 还款日（每月 N 日）
  TextColumn get renewCycle =>
      text().nullable()(); // monthly/quarterly/yearly/none
  BoolColumn get autoRenew => boolean().withDefault(const Constant(false))();
  // 场景（原 12 大类）与权益类型（原子分类）——挂条目
  TextColumn get scene => text().nullable()();
  TextColumn get variety => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  // v21：期限是否「跟随权益有效期」。续费时同步顺延这些条目，
  // 独立设置过期限的条目不动。
  BoolColumn get termInherited =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get insertedAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
  // 旧列冻结保留（v9 语义，仅迁移回填用）：total/used
  RealColumn get total => real().withDefault(const Constant(0))();
  RealColumn get used => real().withDefault(const Constant(0))();
}

// ===== 设备互信：已配对设备（手机解锁电脑，B2） =====
// 结构借鉴 tcm KEY-ARCHITECTURE/AI-LINK 设计规范：token 只存哈希、可撤销
class DeviceLinks extends Table {
  TextColumn get id => text()();
  TextColumn get deviceName => text()();
  TextColumn get deviceType => text().withDefault(const Constant('android'))();
  TextColumn get devicePubkey => text()();
  TextColumn get wrappedUnlockKey => text()();
  TextColumn get tokenHash => text()();
  DateTimeColumn get pairedAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get lastSeenAt => dateTime().nullable()();
  TextColumn get status => text().withDefault(const Constant('active'))();
  @override
  Set<Column> get primaryKey => {id};
}

// ===== 平台/商户字典 =====
class Merchants extends Table {
  IntColumn get id => integer().autoIncrement()();
  // 字典归属：NULL = 系统预设（全局共享），非空 = 该账户库自建（隔离）。
  TextColumn get userId => text().nullable()();
  TextColumn get name => text().withLength(min: 1, max: 100)();
  IntColumn get platformCategoryId => integer().nullable()();
  TextColumn get shortName => text().nullable()();
  TextColumn get logoUrl => text().nullable()();
  TextColumn get category => text().withLength(min: 1, max: 50)();
  TextColumn get website => text().nullable()();
  TextColumn get appScheme => text().nullable()();
  TextColumn get pointsUnit => text().nullable()();
  TextColumn get currencyUnit => text().withDefault(const Constant('CNY'))();
  // v22：地域/海外标识（中国大陆 / 海外-美国 / 海外-香港 / 海外-全球 /
  // 全球-地区账户 / 未限定-通用）。与商户类型分开，别把地区当分类。
  TextColumn get region => text().withDefault(const Constant('未限定/通用'))();
  TextColumn get contactPhone => text().nullable()();
  // v19：商户联系与位置（同一商户共用）。账号/密码挂权益级，不放这里。
  TextColumn get contactName => text().nullable()();
  TextColumn get contactEmail => text().nullable()();
  TextColumn get address => text().nullable()();
  TextColumn get serviceHours => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 权益凭据（账号 / 网址 / 密码 / IP 等，挂在权益下）=====
// 密码类条目的 value 以 enc:v1: 开头（AES-GCM 由主密码派生密钥加密）；
// 本表不进入 JSON/CSV 导出，避免备份文件变成凭据包。
class AssetCredential extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get userId => text()();
  IntColumn get assetId => integer()();
  // account / email / phone / password / url / host / port / apiKey / note
  TextColumn get kind => text().withLength(min: 1, max: 20)();
  TextColumn get label => text().nullable()();
  TextColumn get value => text()();
  BoolColumn get isSecret => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 用户表 =====
class Users extends Table {
  TextColumn get id => text()();
  TextColumn get username => text().withLength(min: 3, max: 30)();
  TextColumn get email => text().withLength(min: 5, max: 100)();
  TextColumn get passwordHash => text().withLength(min: 60, max: 60)();
  TextColumn get displayName => text().nullable()();
  TextColumn get avatarUrl => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<Set<Column>> get uniqueKeys => [
    {username},
    {email},
  ];
}

// ===== 权益主表 =====
class AssetBase extends Table {
  // v9：权益类型（选平台带出，可改；如 电商积分/超市卡/礼品卡）
  TextColumn get subCategory => text().nullable()();
  IntColumn get id => integer().autoIncrement()();
  TextColumn get userId => text()();
  TextColumn get name => text().nullable()();
  IntColumn get platformId => integer()();
  TextColumn get assetType => text().withLength(min: 1, max: 20)();
  TextColumn get categoryId =>
      text().withLength(min: 1, max: 30).withDefault(const Constant('other'))();
  TextColumn get cardNumber => text().nullable()();
  TextColumn get bindingPhone => text().nullable()();
  TextColumn get bindingEmail => text().nullable()();
  RealColumn get totalValue => real().withDefault(const Constant(0))();
  RealColumn get usedValue => real().withDefault(const Constant(0))();
  RealColumn get remainingValue => real().withDefault(const Constant(0))();
  // Durable provenance: an empty typed account must never revive legacy fields.
  BoolColumn get itemsAuthoritative =>
      boolean().withDefault(const Constant(false))();
  RealColumn get frozenValue => real().withDefault(const Constant(0))();
  RealColumn get giftedValue => real().withDefault(const Constant(0))();
  TextColumn get valueUnit => text().withDefault(const Constant('元'))();
  TextColumn get status => text().withDefault(const Constant('active'))();
  BoolColumn get isRealName => boolean().withDefault(const Constant(false))();
  BoolColumn get isTransferable =>
      boolean().withDefault(const Constant(false))();
  DateTimeColumn get acquiredAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get activatedAt => dateTime().nullable()();
  DateTimeColumn get effectiveFrom => dateTime().nullable()();
  DateTimeColumn get effectiveUntil => dateTime().nullable()();
  DateTimeColumn get lastUsedAt => dateTime().nullable()();
  TextColumn get acquireChannel => text().nullable()();
  RealColumn get acquireCost => real().nullable()();
  TextColumn get remark => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get isDeleted => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 积分卡扩展 =====
class AssetPoints extends Table {
  // v23: true for historical sources; false for explicitly typed new entries.
  BoolColumn get legacySource => boolean().withDefault(const Constant(true))();
  IntColumn get id => integer().autoIncrement()();
  IntColumn get assetId => integer()();
  TextColumn get pointsUnit => text().withDefault(const Constant('积分'))();
  RealColumn get exchangeRate => real().nullable()();
  RealColumn get earnMultiplier => real().withDefault(const Constant(1.0))();
  TextColumn get currentLevel => text().nullable()();
  RealColumn get levelThreshold => real().nullable()();
  RealColumn get totalEarned => real().withDefault(const Constant(0))();
  RealColumn get totalConsumed => real().withDefault(const Constant(0))();
  RealColumn get totalExpired => real().withDefault(const Constant(0))();
  TextColumn get clearRule => text().withDefault(const Constant('none'))();
  TextColumn get clearDay => text().nullable()();
  IntColumn get rollingMonths => integer().nullable()();
  RealColumn get minRedeemPoints => real().nullable()();
  TextColumn get redeemableScenes => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 积分批次明细 =====
class PointsBatch extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get assetPointsId => integer()();
  TextColumn get source => text().nullable()();
  RealColumn get originalAmount => real()();
  RealColumn get remainingAmount => real()();
  DateTimeColumn get expiresAt => dateTime().nullable()();
  TextColumn get status => text().withDefault(const Constant('active'))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 预存卡扩展 =====
class AssetStoredValue extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get assetId => integer()();
  TextColumn get cardType => text().withDefault(const Constant('registered'))();
  RealColumn get cardFaceValue => real().nullable()();
  TextColumn get cardSerial => text().nullable()();
  RealColumn get totalRecharged => real().withDefault(const Constant(0))();
  RealColumn get totalSpent => real().withDefault(const Constant(0))();
  RealColumn get totalRefunded => real().withDefault(const Constant(0))();
  RealColumn get discountRate => real().nullable()();
  RealColumn get cashbackRate => real().nullable()();
  RealColumn get rechargeBonusRate => real().nullable()();
  RealColumn get issueFee => real().nullable()();
  RealColumn get replaceFee => real().nullable()();
  RealColumn get withdrawalFeeRate => real().nullable()();
  DateTimeColumn get lostAt => dateTime().nullable()();
  IntColumn get replacedBy => integer().nullable()();
  TextColumn get usableStores => text().nullable()();
  TextColumn get nonUsable => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 订阅扩展 =====
class AssetSubscription extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get assetId => integer()();
  TextColumn get planName => text().nullable()();
  TextColumn get planTier => text().nullable()();
  TextColumn get planFeatures => text().nullable()();
  TextColumn get billingCycle =>
      text().withDefault(const Constant('monthly'))();
  DateTimeColumn get currentPeriodStart => dateTime().nullable()();
  DateTimeColumn get currentPeriodEnd => dateTime().nullable()();
  RealColumn get originalPrice => real().nullable()();
  RealColumn get actualPrice => real().nullable()();
  // v18：约定价格（整数分），与 actualPrice 的历史语义分开：
  // 月化/年化估算只读本列，不静默回退到 actualPrice。
  IntColumn get agreedPriceCents => integer().nullable()();
  // v23: currency belongs to this agreement; null means historically unknown.
  TextColumn get agreedCurrency => text().nullable()();
  TextColumn get discountInfo => text().nullable()();
  BoolColumn get autoRenew => boolean().withDefault(const Constant(true))();
  TextColumn get renewPaymentMethod => text().nullable()();
  RealColumn get renewPrice => real().nullable()();
  DateTimeColumn get nextRenewDate => dateTime().nullable()();
  BoolColumn get cancelAtPeriodEnd =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get isTrial => boolean().withDefault(const Constant(false))();
  DateTimeColumn get trialEnd => dateTime().nullable()();
  RealColumn get quotaTotal => real().nullable()();
  RealColumn get quotaUsed => real().nullable()();
  TextColumn get quotaUnit => text().nullable()();
  IntColumn get totalPaidPeriods => integer().withDefault(const Constant(0))();
  RealColumn get totalPaidAmount => real().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 交易流水 =====
class TransactionLedger extends Table {
  // v10：变动记录挂条目（可空，历史流水 NULL）
  IntColumn get itemId => integer().nullable()();
  IntColumn get id => integer().autoIncrement()();
  IntColumn get assetId => integer()();
  TextColumn get txType => text()();
  TextColumn get txDirection => text()();
  RealColumn get txAmount => real()();
  TextColumn get txUnit => text().withDefault(const Constant('元'))();
  // v18：实付金额（整数分），与权益数量 tx_amount 分开。
  // null = 未知 / 0 = 确认免费 / 有限非负 = 实付。
  IntColumn get paidAmountCents => integer().nullable()();
  TextColumn get paidCurrency => text().nullable()();
  // v18：现金方向 out / in / none / null（未分类）。
  // 谁写入谁声明，禁止从 txType 或 txUnit 反推。
  TextColumn get cashDirection => text().nullable()();
  // v20：本位币（CNY）折算金额，整数分。CNY 付款时等于 paid_amount_cents；
  // 外币付款时必须由用户提供（汇率或折算额），统计的人民币合计只认这一列。
  IntColumn get paidBaseCents => integer().nullable()();
  // v20：手工汇率，1 外币 = rate / 1_000_000 CNY（CNY 记 1_000_000）。
  // 不联网取实时汇率，因此汇率是用户输入的事实，与折算额一起留痕。
  IntColumn get fxRateMicros => integer().nullable()();
  RealColumn get balanceAfter => real().nullable()();
  DateTimeColumn get txTime => dateTime().withDefault(currentDateAndTime)();
  TextColumn get remark => text().nullable()();
  TextColumn get paymentMethod => text().nullable()();
  TextColumn get externalRef => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 标签字典 =====
class Tag extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get userId => text()();
  TextColumn get name => text().withLength(min: 1, max: 50)();
  TextColumn get color => text().withDefault(const Constant('#4A90D9'))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

// ===== 权益-标签关联 =====
class AssetTag extends Table {
  IntColumn get assetId => integer()();
  IntColumn get tagId => integer()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {assetId, tagId};
}

// Independent, account-owned idempotency archive. Payload IDs belong to the
// immutable evidence namespace, never foreign keys into mutable business rows.
class AssetTransferReceipts extends Table {
  TextColumn get operationId => text()();
  TextColumn get userId => text()();
  IntColumn get sourceVersion => integer()();
  IntColumn get sourceSchema => integer()();
  TextColumn get sourceDigest => text()();
  TextColumn get countsJson => text()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  @override
  Set<Column> get primaryKey => {operationId};
}

class PointsReconciliationOperations extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get userId => text()();
  TextColumn get operationId => text()();
  TextColumn get planJson => text()();
  TextColumn get evidenceJson => text()();
  TextColumn get resultJson => text()();
  DateTimeColumn get createdAt => dateTime()();
  @override
  List<Set<Column>> get uniqueKeys => [
    {userId, operationId},
  ];
}

// v18：命令回执（幂等）。业务写入与回执同事务；同 ID 同 payload 返回原结果，
// 异 payload 拒绝；唯一索引把并发重复收敛到同一行。
@TableIndex(
  name: 'idx_receipt_owner_op',
  columns: {#userId, #operationId},
  unique: true,
)
class CommandReceipt extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get userId => text()();
  TextColumn get operationId => text()();
  TextColumn get commandType => text()();
  TextColumn get payloadHash => text()();
  TextColumn get resultJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

@DriftDatabase(
  include: {'trust.drift'},
  tables: [
    PlatformCategory,
    PlatformCategoryAssetType,
    Merchants,
    AssetCredential,
    Users,
    AssetBase,
    AssetPoints,
    PointsBatch,
    AssetStoredValue,
    AssetSubscription,
    TransactionLedger,
    Tag,
    AssetTag,
    DeviceLinks,
    AssetItems,
    PointsReconciliationOperations,
    AssetTransferReceipts,
    CommandReceipt,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase({QueryInterceptor? interceptor})
    : super(
        _OwnedScopeExecutor.root(
          interceptor == null
              ? _openConnection()
              : _openConnection().interceptWith(interceptor),
          supported: true,
        ),
      );
  AppDatabase.test(QueryExecutor executor)
    : super(
        _OwnedScopeExecutor.root(
          _withCommitAdmission(executor),
          supported:
              executor is NativeDatabase || _receiptSupported[executor] == true,
        ),
      );

  _OwnedScopeExecutor get _ownedRoot => super.executor as _OwnedScopeExecutor;

  /// Whether the caller is already inside a transaction or exclusive scope.
  bool get isInScopedConnection {
    // ignore: invalid_use_of_internal_member
    return !identical(resolvedEngine, this);
  }

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) {
    // Used only to route permitted child work; reservation never reads a Zone.
    // ignore: invalid_use_of_internal_member
    final release = _ownedRoot.state.intent(resolvedEngine.executor);
    return super
        .transaction(action, requireNew: requireNew)
        .whenComplete(release);
  }

  @override
  Future<T> exclusively<T>(Future<T> Function() action) {
    // Used only to route permitted child work; reservation never reads a Zone.
    // ignore: invalid_use_of_internal_member
    final release = _ownedRoot.state.intent(resolvedEngine.executor);
    return super
        .exclusively(() async {
          // Drift 2.35.1 does not await close in its finally. Capture its exact
          // child before invoking caller code and await finalization ourselves.
          // Admission still counts both the scope and this intent until settled.
          // ignore: invalid_use_of_internal_member
          final exclusive = resolvedEngine.executor as _OwnedScopeExecutor;
          try {
            return await action();
          } finally {
            await exclusive.close();
          }
        })
        .whenComplete(release);
  }

  /// Admission is synchronous and DB-owned, before any open/store/callback await.
  Future<T> runOwnedTopLevelTransaction<T>(
    Future<T> Function(OwnedDatabaseWrite write) body, {
    Future<void> Function(Object error)? onFailure,
  }) {
    final ticket = _ownedRoot.state.reserve(this);
    return _runOwned(ticket, body, onFailure);
  }

  Future<T> _runOwned<T>(
    _OwnedTicket ticket,
    Future<T> Function(OwnedDatabaseWrite) body,
    Future<void> Function(Object)? onFailure,
  ) async {
    try {
      final user = _OwnedConnectionUser(this, _OwnedEntry(_ownedRoot, ticket));
      final result = await user.transaction(() async {
        await customStatement(_ownedReceiptStatement, [ticket.receipt]);
        if (!ticket.receipt.registered) {
          throw StateError('Owned COMMIT receipt unavailable');
        }
        ticket.active = true;
        try {
          return await body(OwnedDatabaseWrite._(ticket));
        } finally {
          ticket.active = false;
        }
      });
      if (!ticket.receipt.committed) {
        throw StateError('Owned durable COMMIT not acknowledged');
      }
      return result;
    } catch (error) {
      if (onFailure != null) await onFailure(error);
      rethrow;
    } finally {
      ticket.active = false;
      _ownedRoot.state.releaseOwner();
    }
  }

  /// 等待 owned 层完全空闲（含 onFailure 补偿 settle）。维护 barrier 在
  /// checkpoint/close 前用它排空「DB 事务已 rollback、补偿尚未 settle」的窗口。
  Future<void> drainOwnedPublication() => _ownedRoot.state.drain();

  /// Register only closed, data-only guards. Legacy extension callbacks are
  /// deliberately rejected without invocation, including outside transactions.
  /// They are not assumed pure or trusted, and cannot enter the final seam.
  /// Registration on unsupported executors fails before business writes.
  Future<void> requireCommitAdmission(Object guard) async {
    if (guard is! CommitAdmissionGuard) {
      throw StateError(
        'COMMIT admission callbacks are unsupported; use a closed guard',
      );
    }
    final request = _CommitAdmissionCheck(guard);
    await customStatement(_commitAdmissionStatement, [request]);
    if (!request.registered) {
      throw StateError('Database executor did not register COMMIT admission');
    }
  }

  static const int schemaVersionValue = 23;
  @override
  int get schemaVersion => schemaVersionValue;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (Migrator m) async {
      await m.createAll();
      await _seedData();
    },
    onUpgrade: (Migrator m, int from, int to) => transaction(() async {
      if (from < 23) {
        final pointColumns = await customSelect(
          'PRAGMA table_info(asset_points)',
        ).get();
        if (pointColumns.isNotEmpty &&
            !pointColumns.any(
              (row) => row.read<String>('name') == 'legacy_source',
            )) {
          await m.addColumn(assetPoints, assetPoints.legacySource);
        }
        final columns = await customSelect(
          'PRAGMA table_info(asset_subscription)',
        ).get();
        if (columns.isNotEmpty &&
            !columns.any(
              (row) => row.read<String>('name') == 'agreed_currency',
            )) {
          await m.addColumn(
            assetSubscription,
            assetSubscription.agreedCurrency,
          );
        }
      }
      if (from < 22) {
        // v22：商户地域/海外标识。老库可能没有 merchants 表（部分测试库）。
        final hasMerchants = (await customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='merchants'",
        ).get()).isNotEmpty;
        if (hasMerchants) {
          try {
            await m.addColumn(merchants, merchants.region);
          } on Exception {
            // 已存在该列（重复升级）时不失败。
          }
        }
      }
      if (from < 21) {
        // v21：条目期限是否继承权益有效期（续费时据此同步顺延）。
        // 老库（或只建了部分表的测试库）可能没有 asset_items，先确认再改。
        final hasItems = (await customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_items'",
        ).get()).isNotEmpty;
        if (hasItems) {
          try {
            await customStatement(
              'ALTER TABLE asset_items ADD COLUMN term_inherited INTEGER NOT NULL DEFAULT 0',
            );
          } on Exception catch (e) {
            if (!e.toString().contains('duplicate column')) rethrow;
          }
        }
      }
      if (from < 20) {
        // v20：本位币折算额与手工汇率（统计的人民币合计只认 paid_base_cents）。
        for (final sql in const [
          'ALTER TABLE transaction_ledger ADD COLUMN paid_base_cents INTEGER NULL',
          'ALTER TABLE transaction_ledger ADD COLUMN fx_rate_micros INTEGER NULL',
        ]) {
          try {
            await customStatement(sql);
          } on Exception catch (e) {
            if (!e.toString().contains('duplicate column')) rethrow;
          }
        }
      }
      if (from < 19) {
        // v19：商户联系字段 + 权益凭据表（凭据不进导出）。
        for (final sql in const [
          'ALTER TABLE merchants ADD COLUMN contact_name TEXT NULL',
          'ALTER TABLE merchants ADD COLUMN contact_email TEXT NULL',
          'ALTER TABLE merchants ADD COLUMN address TEXT NULL',
          'ALTER TABLE merchants ADD COLUMN service_hours TEXT NULL',
        ]) {
          try {
            await customStatement(sql);
          } on Exception catch (e) {
            if (!e.toString().contains('duplicate column')) rethrow;
          }
        }
        final credentialTable = await customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='asset_credential'",
        ).get();
        if (credentialTable.isEmpty) await m.createTable(assetCredential);
      }
      if (from < 18) {
        // v18：实付金额与现金方向（整数分；null=未知 / 0=确认免费），
        // 订阅约定价，以及命令回执表（幂等）。
        // 幂等：结构已含该列时跳过（按新结构建库再模拟旧版本号的迁移测试）。
        for (final sql in const [
          'ALTER TABLE transaction_ledger ADD COLUMN paid_amount_cents INTEGER NULL',
          'ALTER TABLE transaction_ledger ADD COLUMN paid_currency TEXT NULL',
          'ALTER TABLE transaction_ledger ADD COLUMN cash_direction TEXT NULL',
          'ALTER TABLE asset_subscription ADD COLUMN agreed_price_cents INTEGER NULL',
        ]) {
          try {
            await customStatement(sql);
          } on Exception catch (e) {
            if (!e.toString().contains('duplicate column')) rethrow;
          }
        }
        final receiptTable = await customSelect(
          "SELECT name FROM sqlite_master WHERE type='table' AND name='command_receipt'",
        ).get();
        if (receiptTable.isEmpty) await m.createTable(commandReceipt);
        // 唯一索引让并发重复收敛；幂等作用域是账户，不是全库。
        await customStatement(
          'CREATE UNIQUE INDEX IF NOT EXISTS idx_receipt_owner_op '
          'ON command_receipt(user_id, operation_id)',
        );
      }
      if (from < 17) {
        // v17：字典表归属列——NULL 保持系统预设全局共享，非空为该账户库自建。
        // 幂等：库结构已含该列时跳过（如按新结构建库后模拟旧版本号的迁移测试）。
        for (final sql in const [
          'ALTER TABLE platform_category ADD COLUMN user_id TEXT NULL',
          'ALTER TABLE platform_category_asset_type ADD COLUMN user_id TEXT NULL',
          'ALTER TABLE merchants ADD COLUMN user_id TEXT NULL',
        ]) {
          try {
            await customStatement(sql);
          } on Exception catch (e) {
            if (!e.toString().contains('duplicate column')) rethrow;
          }
        }
      }
      if (from < 16) await m.createTable(assetTransferReceipts);
      if (from < 15) {
        for (final table in allTables.where(
          (e) => e.actualTableName.startsWith('trust_'),
        )) {
          final existing = await customSelect(
            'SELECT name FROM sqlite_master WHERE type=\'table\' AND name=?',
            variables: [Variable.withString(table.actualTableName)],
          ).get();
          if (existing.isEmpty) await m.createTable(table);
        }
        for (final index in allSchemaEntities.whereType<Index>().where(
          (e) => e.entityName.startsWith('trust_'),
        )) {
          final existing = await customSelect(
            'SELECT name FROM sqlite_master WHERE type=\'index\' AND name=?',
            variables: [Variable.withString(index.entityName)],
          ).get();
          if (existing.isEmpty) await m.createIndex(index);
        }
      }
      if (from < 14) {
        await m.createTable(pointsReconciliationOperations);
      }
      if (from < 13) {
        await m.addColumn(assetBase, assetBase.itemsAuthoritative);
      }
      if (from < 2) {
        await m.alterTable(
          TableMigration(
            assetBase,
            newColumns: [assetBase.name],
            columnTransformer: {
              assetBase.userId: const CustomExpression<String>(
                "COALESCE((SELECT id FROM users ORDER BY created_at ASC LIMIT 1), 'legacy')",
              ),
            },
          ),
        );
      }
      if (from < 3) {
        await customStatement('''
          UPDATE asset_base
          SET category_id = CASE category_id
            WHEN 'money' THEN 'finance'
            WHEN 'points' THEN 'travel'
            WHEN 'prepaid_points' THEN 'travel'
            WHEN 'stored' THEN 'commute'
            WHEN 'prepaid_stored' THEN 'commute'
            WHEN 'subscription' THEN 'media'
            WHEN 'prepaid_subscription' THEN 'media'
            WHEN 'prepaid_other' THEN 'other'
            ELSE category_id
          END
          WHERE category_id IN (
            'money', 'points', 'prepaid_points', 'stored', 'prepaid_stored',
            'subscription', 'prepaid_subscription', 'prepaid_other'
          )
        ''');
      }
      if (from < 4) {
        await m.alterTable(
          TableMigration(
            tag,
            columnTransformer: {
              tag.userId: const CustomExpression<String>(
                "COALESCE((SELECT id FROM users ORDER BY created_at ASC LIMIT 1), 'legacy')",
              ),
            },
          ),
        );
      }
      if (from < 5) {
        // v5：移除未使用的提醒规则/日志表（业务零引用，提醒走 ReminderService 本地设置）
        await customStatement('DROP TABLE IF EXISTS alert_log');
        await customStatement('DROP TABLE IF EXISTS alert_rule');
      }
      if (from < 6) {
        // v6：修正积分批次归属口径——历史写入混用 assetId 与扩展表 id，
        // 统一为 asset_points.id（仅改写仍是 asset_id 口径的行）。
        await customStatement('''
          UPDATE points_batch
          SET asset_points_id = (
            SELECT ap.id FROM asset_points ap WHERE ap.asset_id = points_batch.asset_points_id
          )
          WHERE asset_points_id NOT IN (SELECT id FROM asset_points)
            AND asset_points_id IN (SELECT asset_id FROM asset_points)
        ''');
      }
      if (from < 7) {
        // v7：行业自定义——平台分类挂载子分类与默认权益大类（只增列，历史行 NULL）。
        // 幂等：库结构已含该列时跳过（如按新结构建库后模拟旧版本号的场景）。
        for (final sql in [
          'ALTER TABLE platform_category ADD COLUMN sub_cat_key TEXT NULL',
          'ALTER TABLE platform_category ADD COLUMN default_asset_category TEXT NULL',
        ]) {
          try {
            await customStatement(sql);
          } on Exception catch (e) {
            // 仅「列已存在」幂等跳过；其他错误（磁盘/权限）必须上抛
            if (!e.toString().contains('duplicate column')) rethrow;
          }
        }
      }
      if (from < 8) {
        // v8：设备互信——device_links 表（手机扫码解锁电脑，B2）
        await m.createTable(deviceLinks);
      }
      if (from < 9) {
        // v9：权益条目模型——asset_items 表 + 权益类型列；
        // 历史三扩展表数据转换为条目（旧表冻结保留，只增不删）
        try {
          await m.createTable(assetItems);
        } on Exception catch (e) {
          if (!e.toString().contains('already exists')) rethrow;
        }
        try {
          await m.addColumn(assetBase, assetBase.subCategory);
        } on Exception catch (e) {
          if (!e.toString().contains('duplicate column')) rethrow;
        }
        await customStatement('''
          INSERT INTO asset_items
            (user_id, asset_id, item_type, name, unit, total, used, sort_order)
          SELECT ab.user_id, p.asset_id, 'points', '积分', '分',
                 p.total_earned - p.total_expired, p.total_consumed, 0
          FROM asset_points p JOIN asset_base ab ON ab.id = p.asset_id
        ''');
        await customStatement('''
          INSERT INTO asset_items
            (user_id, asset_id, item_type, name, unit, total, used, sort_order)
          SELECT ab.user_id, s.asset_id, 'balance', '余额', '元',
                 s.total_recharged - s.total_refunded, s.total_spent, 0
          FROM asset_stored_value s JOIN asset_base ab ON ab.id = s.asset_id
        ''');
        await customStatement('''
          INSERT INTO asset_items
            (user_id, asset_id, item_type, name, unit, total, used,
             expires_at, sort_order)
          SELECT ab.user_id, u.asset_id, 'membership',
                 COALESCE(u.plan_name, '会员'), '期', 1, 0,
                 u.current_period_end, 0
          FROM asset_subscription u JOIN asset_base ab ON ab.id = u.asset_id
        ''');
      }
      if (from < 10) {
        // v10：权益条目类型化双值（基准/当前）+ 周期属性 + 场景/品种挂条目；
        // 变动记录挂条目。旧 total/used 冻结并回填新列。
        for (final sql in [
          'ALTER TABLE asset_items ADD COLUMN baseline REAL NULL',
          'ALTER TABLE asset_items ADD COLUMN current REAL NOT NULL DEFAULT 0',
          'ALTER TABLE asset_items ADD COLUMN state TEXT NULL',
          'ALTER TABLE asset_items ADD COLUMN start_at DATETIME NULL',
          'ALTER TABLE asset_items ADD COLUMN billing_day INTEGER NULL',
          'ALTER TABLE asset_items ADD COLUMN due_day INTEGER NULL',
          'ALTER TABLE asset_items ADD COLUMN renew_cycle TEXT NULL',
          'ALTER TABLE asset_items ADD COLUMN auto_renew INTEGER NOT NULL DEFAULT 0',
          'ALTER TABLE asset_items ADD COLUMN scene TEXT NULL',
          'ALTER TABLE asset_items ADD COLUMN variety TEXT NULL',
          'ALTER TABLE transaction_ledger ADD COLUMN item_id INTEGER NULL',
        ]) {
          try {
            await customStatement(sql);
          } on Exception catch (e) {
            if (!e.toString().contains('duplicate column')) rethrow;
          }
        }
        // 回填：基准=旧 total、当前=旧 total-used、场景/品种继承权益类型
        await customStatement(
          'UPDATE asset_items SET baseline = total, current = total - used',
        );
        await customStatement('''
          UPDATE asset_items SET scene = (
            SELECT ab.sub_category FROM asset_base ab WHERE ab.id = asset_items.asset_id
          ), variety = (
            SELECT ab.sub_category FROM asset_base ab WHERE ab.id = asset_items.asset_id
          )
        ''');
      }
      if (from < 12) {
        // Re-run after all columns exist; v11 targeted a nonexistent table.
        const migrations = {
          '电商积分': '电商会员',
          '餐饮积分': '餐饮储值卡',
          '里程积分': '里程卡',
          '酒店积分': '酒店会员',
          '加油积分': '加油卡',
          '打车积分': '打车会员',
          '打车余额': '打车会员',
          '话费余额': '通信套餐',
          '流量包': '通信套餐',
          '信用卡积分': '信用卡',
          '信用额度': '信用卡',
          '银行余额': '储蓄卡',
          '支付余额': '支付账户',
          'AI生成内容': 'AI服务',
          '健身订阅': '健身卡',
          '音视频内容': '音视频会员',
          '优惠券与折扣码': '通用预付卡',
          '包邮券': '通用预付卡',
        };
        for (final e in migrations.entries) {
          await customStatement(
            'UPDATE asset_base SET sub_category = ? WHERE sub_category = ?',
            [e.value, e.key],
          );
          await customStatement(
            'UPDATE asset_items SET variety = ? WHERE variety = ?',
            [e.value, e.key],
          );
        }
        await _repairLegacyPoints(freshMigration: from < 9);
      }
      if (from < 13) {
        // Only surviving owner-matched children prove provenance. Historical
        // empty accounts (including previously deleted children) stay ambiguous.
        await customStatement('''
          UPDATE asset_base SET items_authoritative = 1
          WHERE EXISTS (
            SELECT 1 FROM asset_items i
            WHERE i.asset_id = asset_base.id AND i.user_id = asset_base.user_id
          )
        ''');
      }
    }),
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
      // 老库升级后补上新增的商户类型（建库时已种过，这里只补缺）。
      if (!details.wasCreated) {
        await transaction(() async {
          await syncMerchantTypeCatalog();
          await syncCatalogMerchants();
        });
      }
    },
  );

  /// 清单随版本发布：老库补上新增的商户类型。
  ///
  /// 种子只在建库时跑一次，所以旧库永远看不到新版本加的商户类型——
  /// 用户看到的就是「清单不是最新的」。这里按名称补齐缺失项，不改动已存在的行，
  /// 也不删除用户已在用的类型。
  /// 预置商户同样随版本发布：老库补上新增的商户，不覆盖用户改过的行。
  /// 只补 `user_id IS NULL` 的系统预置；用户自建的同名商户不动。
  Future<void> syncCatalogMerchants() async {
    final categories = await (select(
      platformCategory,
    )..where((c) => c.userId.isNull())).get();
    final typeIdByName = {for (final c in categories) c.name: c.id};
    // Private rows cannot satisfy another account's public seed requirement.
    final existing = await (select(
      merchants,
    )..where((m) => m.userId.isNull())).get();
    final byName = {for (final m in existing) m.name: m};
    final publicIds = typeIdByName.values.toSet();
    final now = DateTime.now();
    for (final (name, shortName, category, typeName, region)
        in catalogMerchantSeeds) {
      final typeId = typeIdByName[typeName];
      if (typeId == null) continue;
      final old = byName[name];
      if (old != null) {
        // Repair foreign/missing parents and the two known old seed pairs.
        // Do not rewrite custom merchants, contracts or historical asset scenes.
        final prior = categories
            .where((c) => c.id == old.platformCategoryId)
            .firstOrNull
            ?.name;
        final legacy =
            (name == 'Apple Store' &&
                prior == '零售百货' &&
                old.category == 'shopping') ||
            (name == '美区服务器' && prior == 'AI 服务');
        if (!publicIds.contains(old.platformCategoryId) || legacy) {
          await (update(
            merchants,
          )..where((m) => m.id.equals(old.id) & m.userId.isNull())).write(
            MerchantsCompanion(
              platformCategoryId: Value(typeId),
              category: legacy ? Value(category) : const Value.absent(),
            ),
          );
        }
        continue;
      }
      await into(merchants).insert(
        MerchantsCompanion.insert(
          name: name,
          shortName: Value(shortName),
          category: category,
          platformCategoryId: Value(typeId),
          region: Value(region),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
    }
  }

  Future<void> syncMerchantTypeCatalog() async {
    final existing = await (select(
      platformCategory,
    )..where((c) => c.userId.isNull())).get();
    final byName = {for (final row in existing) row.name: row};
    var sortOrder = existing.isEmpty
        ? 0
        : existing.map((row) => row.sortOrder).reduce((a, b) => a > b ? a : b);
    final now = DateTime.now();
    for (final type in catalogMerchantTypes) {
      if (byName.containsKey(type.name)) continue;
      sortOrder += 1;
      final id = await into(platformCategory).insert(
        PlatformCategoryCompanion.insert(
          name: type.name,
          icon: Value(_merchantTypeIcons[type.name] ?? '📦'),
          sortOrder: Value(sortOrder),
          defaultAssetCategory: Value(type.defaultSceneId),
          subCatKey: Value(type.group),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
      await into(platformCategoryAssetType).insert(
        PlatformCategoryAssetTypeCompanion.insert(
          platformCategoryId: id,
          assetCategoryId: type.defaultSceneId,
        ),
      );
    }
  }

  Future<void> _repairLegacyPoints({required bool freshMigration}) async {
    // Existing v9-v11 zero rows cannot be distinguished from intentional edits:
    // old releases stored no migration provenance. Never auto-restore stale parent
    // quantities over user data; these require explicit reconciliation.
    if (!freshMigration) return;
    final parents = await (select(
      assetBase,
    )..where((a) => a.assetType.equals('points'))).get();
    for (final parent in parents) {
      // Private migration boundary already holds the authoritative parent row,
      // including retained rows; do not route it through a live-session DAO.
      final extension = await (select(
        assetPoints,
      )..where((p) => p.assetId.equals(parent.id))).getSingleOrNull();
      if (extension == null) continue;
      final items =
          await (select(assetItems)..where(
                (i) =>
                    i.assetId.equals(parent.id) &
                    i.userId.equals(parent.userId),
              ))
              .get();
      final points = items.where((i) => i.itemType == 'points').toList();
      if (points.length != 1) continue;
      final original = points.single;
      final batches = await (select(
        pointsBatch,
      )..where((b) => b.assetPointsId.equals(extension.id))).get();
      final active = batches
          .where((b) => b.status == 'active' && b.remainingAmount > 0)
          .toList();
      final sum = active.fold<double>(0, (s, b) => s + b.remainingAmount);
      // Conflicting legacy sources must not be guessed into a new quantity.
      if ((sum - parent.remainingValue).abs() > 0.000001 && active.isNotEmpty) {
        continue;
      }
      await (delete(assetItems)..where(
            (i) =>
                i.id.equals(original.id) &
                i.assetId.equals(parent.id) &
                i.userId.equals(parent.userId),
          ))
          .go();
      if (active.isEmpty) {
        await _insertMigratedPointsItem(
          parent,
          AssetItemsCompanion.insert(
            userId: parent.userId,
            assetId: parent.id,
            itemType: 'points',
            name: '积分',
            unit: const Value('分'),
            baseline: Value(parent.totalValue),
            current: Value(parent.remainingValue),
            expiresAt: Value(parent.effectiveUntil),
            variety: Value(parent.subCategory),
          ),
        );
      } else {
        for (var n = 0; n < active.length; n++) {
          final batch = active[n];
          await _insertMigratedPointsItem(
            parent,
            AssetItemsCompanion.insert(
              userId: parent.userId,
              assetId: parent.id,
              itemType: 'points',
              name: active.length == 1 ? '积分' : '积分批次 ${n + 1}',
              unit: const Value('分'),
              baseline: Value(batch.originalAmount),
              current: Value(batch.remainingAmount),
              expiresAt: Value(batch.expiresAt),
              sortOrder: Value(n),
              variety: Value(parent.subCategory),
            ),
          );
        }
      }
    }
  }

  Future<int> _insertMigratedPointsItem(
    AssetBaseData parent,
    AssetItemsCompanion item,
  ) async {
    // Upgrade owns this parent, including soft-deleted retained data. Public
    // insertItem must still reject retained parents for normal business writes.
    if (parent.userId.isEmpty ||
        !item.assetId.present ||
        item.assetId.value != parent.id ||
        !item.userId.present ||
        item.userId.value != parent.userId) {
      throw StateError('迁移条目与权益必须属于同一账户');
    }
    _validateItemQuantities(item);
    return into(assetItems).insert(item);
  }

  Future<void> _seedData() async {
    final now = DateTime.now();

    // ===== 分类清单锁死：种子来自 catalog_constants（54 个商户类型）=====
    final categoryIds = <String, int>{};
    var sortOrder = 0;
    for (final type in catalogMerchantTypes) {
      sortOrder += 1;
      final id = await into(platformCategory).insert(
        PlatformCategoryCompanion.insert(
          name: type.name,
          icon: Value(_merchantTypeIcons[type.name] ?? '📦'),
          sortOrder: Value(sortOrder),
          defaultAssetCategory: Value(type.defaultSceneId),
          subCatKey: Value(type.group),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
      categoryIds[type.name] = id;
      await into(platformCategoryAssetType).insert(
        PlatformCategoryAssetTypeCompanion.insert(
          platformCategoryId: id,
          assetCategoryId: type.defaultSceneId,
        ),
      );
    }

    // ===== 预置商户：类型只引用清单名称，id 由上面插入结果决定 =====
    // 预置商户清单见 catalog_constants.catalogMerchantSeeds（校正逻辑共用）。

    for (final (name, shortName, category, typeName, region)
        in catalogMerchantSeeds) {
      final typeId = categoryIds[typeName];
      if (typeId == null) continue; // 清单里没有该类型时跳过，不臆造
      await into(merchants).insert(
        MerchantsCompanion.insert(
          name: name,
          shortName: Value(shortName),
          category: category,
          platformCategoryId: Value(typeId),
          region: Value(region),
          createdAt: Value(now),
          updatedAt: Value(now),
        ),
      );
    }
  }

  /// 商户类型图标（种子用；清单本身不关心图标）。
  static const Map<String, String> _merchantTypeIcons = {
    '银行': '🏦',
    '支付工具': '💳',
    '保险': '🛡️',
    '证券基金': '📈',
    '航空公司': '✈️',
    '酒店住宿': '🏨',
    '铁路客运': '🚄',
    '在线旅游平台': '🧳',
    '景区与乐园': '🎡',
    '度假民宿': '🏡',
    '租车公司': '🚗',
    '网约车平台': '🚕',
    '出租车公司': '🚖',
    '公共交通': '🚌',
    '共享汽车/分时租赁': '🛴',
    '代驾服务': '🧑‍✈️',
    '停车服务': '🅿️',
    '加油充电': '⛽',
    '移动运营商': '📱',
    '宽带运营商': '🌐',
    '虚拟运营商/流量卡': '📶',
    '有线电视/IPTV': '📺',
    '物业公司': '🏢',
    '个人房东': '🔑',
    '地产中介/开发商': '🏠',
    '超市便利': '🛒',
    '电商平台': '🛍️',
    '餐饮': '☕',
    '零售百货': '🏬',
    '生活服务': '💅',
    '消费金融': '💰',
    '证券公司': '📊',
    '基金平台': '📉',
    '数字资产平台': '🪙',
    '保险公司': '🛡️',
    '厂商售后': '🔧',
    '健身场馆': '💪',
    '体检机构/医院': '🏥',
    '会籍俱乐部': '🎫',
    '在线影视': '🎬',
    '在线游戏': '🎮',
    '家庭电视': '📺',
    '线下影院': '🍿',
    '网吧电竞': '🖥️',
    '学科培训机构': '📚',
    '兴趣培训机构': '🎨',
    '证书培训机构': '📜',
    '学校/院校': '🏫',
    '云服务商': '☁️',
    'AI 服务': '🤖',
    '办公协作': '💼',
    '开发者平台': '⌨️',
    '素材库': '🖼️',
    '快递物流': '📦',
    '宠物服务': '🐾',
    '其他': '📦',
  };

  // ===== 平台相关 =====
  Future<List<Merchant>> getAllMerchants(String userId) =>
      (select(merchants)
            ..where(
              (m) =>
                  m.isActive.equals(true) &
                  (m.userId.equals(userId) | m.userId.isNull()),
            )
            ..orderBy([(m) => OrderingTerm.asc(m.name)]))
          .get();

  Future<Merchant?> getMerchantById(int id, String userId) =>
      (select(merchants)..where(
            (m) =>
                m.id.equals(id) & (m.userId.equals(userId) | m.userId.isNull()),
          ))
          .getSingleOrNull();

  Future<int> insertMerchant(MerchantsCompanion merchant) =>
      into(merchants).insert(merchant);

  Future<bool> updateMerchant(
    MerchantsCompanion merchant,
    String userId,
  ) async {
    final count =
        await (update(merchants)..where(
              (m) => m.id.equals(merchant.id.value) & m.userId.equals(userId),
            ))
            .write(merchant);
    return count > 0;
  }

  Future<int> softDeleteMerchant(int id, String userId) =>
      (update(merchants)
            ..where((m) => m.id.equals(id) & m.userId.equals(userId)))
          .write(const MerchantsCompanion(isActive: Value(false)));

  // ===== 清空所有数据 =====
  Future<void> clearUserData(String userId) =>
      transaction(() => _clearUserDataRows(userId));

  /// P1（2026-10-28 验收 F1）：带最终 COMMIT 准入的清空。
  ///
  /// 会话租约在 COMMIT 发送前校验；普通切换、同账户重登录、退出都会让写入
  /// 回滚，而不是只在调用开始时比较一次代次就放行。
  Future<void> clearUserDataGuarded(
    String userId,
    CommitAdmissionGuard guard,
  ) async {
    guard.check();
    await transaction(() async {
      await requireCommitAdmission(guard);
      await _clearUserDataRows(userId);
      guard.check();
    });
  }

  Future<void> _clearUserDataRows(String userId) async {
    await (delete(assetCredential)..where((r) => r.userId.equals(userId))).go();
    await (delete(commandReceipt)..where((r) => r.userId.equals(userId))).go();
    await (delete(
      assetTransferReceipts,
    )..where((r) => r.userId.equals(userId))).go();
    await (delete(
      pointsReconciliationOperations,
    )..where((r) => r.userId.equals(userId))).go();
    final ownedAssets = await (select(
      assetBase,
    )..where((a) => a.userId.equals(userId))).get();
    final assetIds = ownedAssets.map((asset) => asset.id).toList();
    final ownedTags = await (select(
      tag,
    )..where((t) => t.userId.equals(userId))).get();
    final tagIds = ownedTags.map((ownedTag) => ownedTag.id).toList();
    // Child-only/orphan rows must be removed even when no parent remains.
    final privateItems = await (select(
      assetItems,
    )..where((i) => i.userId.equals(userId))).get();
    final itemIds = privateItems.map((i) => i.id).toList();
    if (itemIds.isNotEmpty) {
      await (delete(
        transactionLedger,
      )..where((t) => t.itemId.isIn(itemIds))).go();
    }
    await (delete(
      assetItems,
    )..where((i) => i.userId.equals(userId) | i.assetId.isIn(assetIds))).go();
    if (assetIds.isNotEmpty) {
      final pointExtensions = await (select(
        assetPoints,
      )..where((p) => p.assetId.isIn(assetIds))).get();
      final pointExtensionIds = pointExtensions
          .map((extension) => extension.id)
          .toList();

      await (delete(
        transactionLedger,
      )..where((row) => row.assetId.isIn(assetIds))).go();
      if (pointExtensionIds.isNotEmpty) {
        await (delete(
          pointsBatch,
        )..where((batch) => batch.assetPointsId.isIn(pointExtensionIds))).go();
      }
      await (delete(
        assetPoints,
      )..where((row) => row.assetId.isIn(assetIds))).go();
      await (delete(
        assetStoredValue,
      )..where((row) => row.assetId.isIn(assetIds))).go();
      await (delete(
        assetSubscription,
      )..where((row) => row.assetId.isIn(assetIds))).go();
      await (delete(assetTag)..where((row) => row.assetId.isIn(assetIds))).go();
      await (delete(assetBase)..where((row) => row.id.isIn(assetIds))).go();
    }
    if (tagIds.isNotEmpty) {
      await (delete(assetTag)..where((row) => row.tagId.isIn(tagIds))).go();
    }
    await (delete(tag)..where((t) => t.userId.equals(userId))).go();
    // P2（2026-10-27 审计）：账户私有字典也必须清理，否则
    // 行业/商户名称会残留在库与后续整库备份中。
    // 只删非 NULL 归属；userId IS NULL 的系统预设保留。
    // 顺序按依赖：merchant → 适配关系 → 行业。
    await (delete(merchants)..where((m) => m.userId.equals(userId))).go();
    await (delete(
      platformCategoryAssetType,
    )..where((r) => r.userId.equals(userId))).go();
    await (delete(
      platformCategory,
    )..where((c) => c.userId.equals(userId))).go();
  }

  // ===== 平台分类相关 =====
  Future<List<PlatformCategoryData>> getAllPlatformCategories(String userId) =>
      (select(platformCategory)
            ..where(
              (c) =>
                  c.isActive.equals(true) &
                  (c.userId.equals(userId) | c.userId.isNull()),
            )
            ..orderBy([(c) => OrderingTerm.asc(c.sortOrder)]))
          .get();

  Future<PlatformCategoryData?> getPlatformCategoryById(
    int id,
    String userId,
  ) =>
      (select(platformCategory)..where(
            (c) =>
                c.id.equals(id) & (c.userId.equals(userId) | c.userId.isNull()),
          ))
          .getSingleOrNull();

  Future<List<PlatformCategoryData>> getPlatformCategoriesForAssetType(
    String assetCategoryId,
    String userId,
  ) async {
    final links =
        await (select(platformCategoryAssetType)..where(
              (l) =>
                  l.assetCategoryId.equals(assetCategoryId) &
                  (l.userId.equals(userId) | l.userId.isNull()),
            ))
            .get();
    if (links.isEmpty) return [];
    final ids = links.map((l) => l.platformCategoryId).toSet().toList();
    return (select(platformCategory)
          ..where(
            (c) =>
                c.id.isIn(ids) &
                c.isActive.equals(true) &
                (c.userId.equals(userId) | c.userId.isNull()),
          )
          ..orderBy([(c) => OrderingTerm.asc(c.sortOrder)]))
        .get();
  }

  Future<List<Merchant>> getMerchantsByPlatformCategory(
    int platformCategoryId,
    String userId,
  ) =>
      (select(merchants)
            ..where(
              (m) =>
                  m.platformCategoryId.equals(platformCategoryId) &
                  m.isActive.equals(true) &
                  (m.userId.equals(userId) | m.userId.isNull()),
            )
            ..orderBy([(m) => OrderingTerm.asc(m.name)]))
          .get();

  // ===== 权益条目（v9） =====
  Future<List<AssetItem>> getItemsByAsset(
    int assetId, {
    required String userId,
  }) async {
    if (await getAssetById(assetId, userId: userId) == null) return [];
    return (select(assetItems)
          ..where((t) => t.assetId.equals(assetId) & t.userId.equals(userId))
          ..orderBy([(t) => OrderingTerm.asc(t.sortOrder)]))
        .get();
  }

  void _validateItemQuantities(
    AssetItemsCompanion item, [
    AssetItem? existing,
  ]) {
    final type = item.itemType.present
        ? item.itemType.value
        : existing?.itemType;
    final changingType = existing != null && type != existing.itemType;
    final unit = item.unit.present ? item.unit.value : existing?.unit;
    if (type == 'credit' || type == 'credits') {
      final limit = item.baseline.present
          ? item.baseline.value
          : existing?.baseline;
      final available = item.current.present
          ? item.current.value
          : existing?.current;
      // Preserve old imported facts when editing metadata only.
      if (limit != null &&
          available != null &&
          available > limit &&
          (changingType ||
              limit != existing?.baseline ||
              available != existing?.current)) {
        throw ArgumentError('当前可用额度不能超过总授信');
      }
    }
    if (type == 'usage_quota' || existing?.itemType == 'usage_quota') {
      if (changingType || (existing != null && unit != existing.unit)) {
        throw ArgumentError('已有使用额度的类型和单位不可改写');
      }
      final initial = item.baseline.present
          ? item.baseline.value
          : existing?.baseline;
      if (!quotaUnits.contains(unit) ||
          !isValidQuota(
            item.current.present ? item.current.value : existing?.current,
          ) ||
          (initial != null && !isValidQuota(initial))) {
        throw ArgumentError('请确认使用额度的单位、当前值和整数范围');
      }
    }
    final baseline = item.baseline.present
        ? item.baseline.value
        : (changingType ? existing.baseline : null);
    final current = item.current.present
        ? item.current.value
        : (changingType ? existing.current : null);
    if ((baseline != null &&
            !isValidAssetQuantity(baseline, nonNegative: true)) ||
        (current != null &&
            !isValidAssetQuantity(
              current,
              nonNegative: !allowsSignedItemCurrent(type),
            ))) {
      throw ArgumentError('条目基准值或当前值超出允许范围（上限 $maxAssetQuantity）');
    }
  }

  Future<int> insertItem(AssetItemsCompanion item) => transaction(() async {
    _validateItemQuantities(item);
    if (!item.assetId.present ||
        !item.userId.present ||
        await getAssetById(item.assetId.value, userId: item.userId.value) ==
            null) {
      throw StateError('条目与权益必须属于同一账户');
    }
    final id = await into(assetItems).insert(item);
    await _markItemsAuthoritative(item.assetId.value, item.userId.value);
    return id;
  });

  Future<void> _markItemsAuthoritative(int assetId, String userId) async {
    await (update(assetBase)
          ..where((a) => a.id.equals(assetId) & a.userId.equals(userId)))
        .write(const AssetBaseCompanion(itemsAuthoritative: Value(true)));
  }

  Future<int> updateItem(
    int id,
    AssetItemsCompanion item, {
    required String userId,
  }) => transaction(() async {
    final existing = await getItemById(id, userId: userId);
    if (existing == null) throw StateError('条目不存在或不属于当前账户');
    _validateItemQuantities(item, existing);
    if ((item.userId.present && item.userId.value != userId) ||
        (item.id.present && item.id.value != id)) {
      throw StateError('不可变更条目归属');
    }
    if (item.assetId.present &&
        await getAssetById(item.assetId.value, userId: userId) == null) {
      throw StateError('目标权益不属于当前账户');
    }
    if (item.assetId.present && item.assetId.value != existing.assetId) {
      final ledger =
          await (select(transactionLedger)
                ..where((t) => t.itemId.equals(id))
                ..limit(1))
              .getSingleOrNull();
      if (ledger != null) {
        throw StateError('已有流水的条目不可变更所属权益');
      }
    }
    await _markItemsAuthoritative(existing.assetId, userId);
    if (item.assetId.present) {
      await _markItemsAuthoritative(item.assetId.value, userId);
    }
    return (update(
      assetItems,
    )..where((t) => t.id.equals(id) & t.userId.equals(userId))).write(item);
  });

  Future<void> deleteItem(int id, {required String userId}) => transaction(
    () async {
      final item = await getItemById(id, userId: userId);
      if (item == null) {
        throw StateError('条目不存在或不属于当前账户');
      }
      // Preserve both the cash history and whether renewal bought service time
      // when detaching older auxiliary-item rows whose unit was written as 期.
      await customUpdate(
        """
        UPDATE transaction_ledger
        SET item_id = NULL,
            tx_unit = CASE
              WHEN tx_type = 'renewal' AND ? NOT IN ('service', 'membership')
                AND EXISTS (
                  SELECT 1 FROM asset_base a
                  WHERE a.id = transaction_ledger.asset_id
                    AND a.asset_type = 'subscription'
                )
              THEN '次' ELSE tx_unit END
        WHERE item_id = ? AND asset_id = ?
        """,
        variables: [
          Variable.withString(item.itemType),
          Variable.withInt(id),
          Variable.withInt(item.assetId),
        ],
        updates: {transactionLedger},
        updateKind: UpdateKind.update,
      );
      await (delete(
        assetItems,
      )..where((t) => t.id.equals(id) & t.userId.equals(userId))).go();
    },
  );

  Future<AssetItem?> getItemById(int id, {required String userId}) async {
    final item =
        await (select(assetItems)
              ..where((t) => t.id.equals(id) & t.userId.equals(userId)))
            .getSingleOrNull();
    if (item == null ||
        await getAssetById(item.assetId, userId: userId) == null) {
      return null;
    }
    return item;
  }

  // ===== 设备互信（B2） =====
  Future<int> insertDeviceLink(DeviceLinksCompanion link) =>
      into(deviceLinks).insert(link);

  Future<List<DeviceLink>> getActiveDeviceLinks() =>
      (select(deviceLinks)..where((t) => t.status.equals('active'))).get();

  Future<List<DeviceLink>> getAllDeviceLinks() => select(deviceLinks).get();

  Future<void> revokeDeviceLink(String id) =>
      (update(deviceLinks)..where((t) => t.id.equals(id))).write(
        const DeviceLinksCompanion(status: Value('revoked')),
      );

  Future<void> deleteDeviceLink(String id) =>
      (delete(deviceLinks)..where((t) => t.id.equals(id))).go();

  Future<int> insertPlatformCategory(PlatformCategoryCompanion category) =>
      into(platformCategory).insert(category);

  Future<bool> updatePlatformCategory(
    PlatformCategoryCompanion category,
    String userId,
  ) async {
    final count =
        await (update(platformCategory)..where(
              (c) => c.id.equals(category.id.value) & c.userId.equals(userId),
            ))
            .write(category);
    return count > 0;
  }

  Future<int> deletePlatformCategory(int id, String userId) =>
      transaction(() async {
        // 该账户库的商户引用计数（系统预设 + 本账户自建）。
        final inUse =
            await (select(merchants)
                  ..where(
                    (m) =>
                        m.platformCategoryId.equals(id) &
                        (m.userId.equals(userId) | m.userId.isNull()),
                  )
                  ..limit(1))
                .getSingleOrNull();
        if (inUse != null) throw StateError('该分类仍被使用，不能删除');
        await deletePlatformCategoryAssetTypes(id, userId);
        return (delete(
          platformCategory,
        )..where((c) => c.id.equals(id) & c.userId.equals(userId))).go();
      });

  Future<int> insertPlatformCategoryAssetType(
    PlatformCategoryAssetTypeCompanion link,
  ) => into(platformCategoryAssetType).insert(link);

  Future<int> deletePlatformCategoryAssetTypes(
    int platformCategoryId,
    String userId,
  ) =>
      (delete(platformCategoryAssetType)..where(
            (l) =>
                l.platformCategoryId.equals(platformCategoryId) &
                l.userId.equals(userId),
          ))
          .go();

  Future<List<Merchant>> getMerchantsFiltered({
    int? platformCategoryId,
    required String userId,
  }) =>
      (select(merchants)
            ..where((m) {
              Expression<bool> expr =
                  m.isActive.equals(true) &
                  (m.userId.equals(userId) | m.userId.isNull());
              if (platformCategoryId != null) {
                expr = expr & m.platformCategoryId.equals(platformCategoryId);
              }
              return expr;
            })
            ..orderBy([(m) => OrderingTerm.asc(m.name)]))
          .get();

  // ===== 用户相关 =====
  Future<User?> getUserById(String id) =>
      (select(users)..where((u) => u.id.equals(id))).getSingleOrNull();

  Future<User?> getUserByUsername(String username) => (select(
    users,
  )..where((u) => u.username.equals(username))).getSingleOrNull();

  Future<User?> getUserByEmail(String email) =>
      (select(users)..where((u) => u.email.equals(email))).getSingleOrNull();

  /// 现有账户（空间）总数。用于免费版空间数量限制。
  Future<int> countUsers() async {
    final count = users.id.count();
    final row = await (selectOnly(users)..addColumns([count])).getSingle();
    return row.read(count) ?? 0;
  }

  Future<int> insertUser(UsersCompanion user) => into(users).insert(user);

  Future<bool> updateUser(UsersCompanion user) async =>
      (await (update(
        users,
      )..where((u) => u.id.equals(user.id.value))).write(user)) >
      0;

  Future<int> deleteUser(String id) =>
      (delete(users)..where((u) => u.id.equals(id))).go();

  // ===== 权益相关 =====
  Future<List<AssetBaseData>> getAllAssets({required String userId}) => (select(
    assetBase,
  )..where((a) => a.userId.equals(userId) & a.isDeleted.equals(false))).get();

  Future<List<AssetBaseData>> getAssetsByType(
    String type, {
    required String userId,
  }) =>
      (select(assetBase)..where(
            (a) =>
                a.userId.equals(userId) &
                a.assetType.equals(type) &
                a.isDeleted.equals(false),
          ))
          .get();

  Future<AssetBaseData?> getAssetById(int id, {required String userId}) =>
      (select(assetBase)..where(
            (a) =>
                a.id.equals(id) &
                a.userId.equals(userId) &
                a.isDeleted.equals(false),
          ))
          .getSingleOrNull();

  void _validateAssetQuantities(
    AssetBaseCompanion asset, [
    AssetBaseData? existing,
  ]) {
    final type = asset.assetType.present
        ? asset.assetType.value
        : existing?.assetType;
    final changingType = existing != null && type != existing.assetType;
    final total = asset.totalValue.present
        ? asset.totalValue.value
        : (changingType ? existing.totalValue : null);
    final remaining = asset.remainingValue.present
        ? asset.remainingValue.value
        : (changingType ? existing.remainingValue : null);
    if ((total != null && !isValidAssetQuantity(total, nonNegative: true)) ||
        (remaining != null &&
            !isValidAssetQuantity(
              remaining,
              nonNegative: !allowsSignedAssetRemaining(type),
            ))) {
      throw ArgumentError('权益数量超出允许范围（上限 $maxAssetQuantity）');
    }
  }

  Future<int> insertAsset(AssetBaseCompanion asset) async {
    _validateAssetQuantities(asset);
    return into(assetBase).insert(asset);
  }

  Future<int> updateAsset(
    AssetBaseCompanion asset, {
    required String userId,
  }) => transaction(() async {
    if (!asset.id.present) throw StateError('权益 id 必须提供');
    if (asset.userId.present && asset.userId.value != userId) {
      throw StateError('不可变更权益归属');
    }
    if (asset.assetType.present ||
        asset.totalValue.present ||
        asset.remainingValue.present) {
      final existing = await getAssetById(asset.id.value, userId: userId);
      if (existing == null) return 0;
      _validateAssetQuantities(asset, existing);
    }
    // Provenance is monotonic; old/stale companions may contain a default false.
    // Omit false at the write boundary instead of a racy read-then-write check.
    if (asset.itemsAuthoritative.present && !asset.itemsAuthoritative.value) {
      asset = asset.copyWith(itemsAuthoritative: const Value.absent());
    }
    return (update(assetBase)..where(
          (a) =>
              a.id.equals(asset.id.value) &
              a.userId.equals(userId) &
              a.isDeleted.equals(false),
        ))
        .write(asset);
  });

  Future<int> softDeleteAsset(int id, {required String userId}) =>
      (update(assetBase)
            ..where((a) => a.id.equals(id) & a.userId.equals(userId)))
          .write(const AssetBaseCompanion(isDeleted: Value(true)));

  // Missing owner is denied at runtime so old probes remain executable.
  // There is deliberately no default owner, ambient session or trusted bypass.
  String _requirePrivateDaoOwner(String? userId) {
    if (userId == null || userId.isEmpty) throw StateError('私有数据操作必须提供账户');
    return userId;
  }

  Future<void> _requirePrivateAsset(int assetId, String userId) async {
    if (await getAssetById(assetId, userId: userId) == null) {
      throw StateError('权益不存在或不属于当前账户');
    }
  }

  Future<AssetPoint?> getPointsExtension(int assetId, {String? userId}) async {
    final owner = _requirePrivateDaoOwner(userId);
    if (await getAssetById(assetId, userId: owner) == null) return null;
    return (select(
      assetPoints,
    )..where((p) => p.assetId.equals(assetId))).getSingleOrNull();
  }

  Future<int> insertPointsExtension(
    AssetPointsCompanion ext, {
    String? userId,
  }) => transaction(() async {
    final owner = _requirePrivateDaoOwner(userId);
    await _requirePrivateAsset(ext.assetId.value, owner);
    return into(assetPoints).insert(ext);
  });

  Future<bool> _ownsPointsExtension(int id, String owner) async {
    final rows =
        await (select(assetPoints).join([
              innerJoin(assetBase, assetBase.id.equalsExp(assetPoints.assetId)),
            ])..where(
              assetPoints.id.equals(id) &
                  assetBase.userId.equals(owner) &
                  assetBase.isDeleted.equals(false),
            ))
            .get();
    return rows.isNotEmpty;
  }

  Future<List<PointsBatchData>> getPointsBatches(
    int assetPointsId, {
    String? userId,
  }) async {
    final owner = _requirePrivateDaoOwner(userId);
    if (!await _ownsPointsExtension(assetPointsId, owner)) return [];
    return (select(
      pointsBatch,
    )..where((b) => b.assetPointsId.equals(assetPointsId))).get();
  }

  Future<int> insertPointsBatch(PointsBatchCompanion batch, {String? userId}) =>
      transaction(() async {
        final owner = _requirePrivateDaoOwner(userId);
        if (!await _ownsPointsExtension(batch.assetPointsId.value, owner)) {
          throw StateError('批次不属于当前账户');
        }
        return into(pointsBatch).insert(batch);
      });

  Future<PointsBatchData> _requireOwnedBatch(int id, String owner) async {
    final batch = await (select(
      pointsBatch,
    )..where((b) => b.id.equals(id))).getSingleOrNull();
    if (batch == null ||
        !await _ownsPointsExtension(batch.assetPointsId, owner)) {
      throw StateError('批次不属于当前账户');
    }
    return batch;
  }

  Future<bool> updatePointsBatch(
    PointsBatchCompanion batch, {
    String? userId,
  }) => transaction(() async {
    final owner = _requirePrivateDaoOwner(userId);
    if (!batch.id.present) throw StateError('批次 id 必须提供');
    final current = await _requireOwnedBatch(batch.id.value, owner);
    if (batch.assetPointsId.present &&
        batch.assetPointsId.value != current.assetPointsId) {
      throw StateError('不可变更批次归属');
    }
    return (await (update(
          pointsBatch,
        )..where((b) => b.id.equals(current.id))).write(batch)) >
        0;
  });

  Future<void> deductPointsBatch(
    int id, {
    required double remaining,
    required String status,
    String? userId,
  }) => transaction(() async {
    final owner = _requirePrivateDaoOwner(userId);
    await _requireOwnedBatch(id, owner);
    await (update(pointsBatch)..where((b) => b.id.equals(id))).write(
      PointsBatchCompanion(
        remainingAmount: Value(remaining),
        status: Value(status),
      ),
    );
  });

  Future<void> expirePointsBatch(int id, {String? userId}) =>
      transaction(() async {
        final owner = _requirePrivateDaoOwner(userId);
        await _requireOwnedBatch(id, owner);
        await (update(pointsBatch)..where((b) => b.id.equals(id))).write(
          const PointsBatchCompanion(status: Value('expired')),
        );
      });

  Future<void> addPointsExpired(
    int assetPointsId,
    double amount, {
    String? userId,
  }) => transaction(() async {
    final owner = _requirePrivateDaoOwner(userId);
    if (!await _ownsPointsExtension(assetPointsId, owner)) {
      throw StateError('权益不属于当前账户');
    }
    await customStatement(
      'UPDATE asset_points SET total_expired = total_expired + ? WHERE id = ?',
      [amount, assetPointsId],
    );
  });

  Future<AssetStoredValueData?> getStoredValueExtension(
    int assetId, {
    String? userId,
  }) async {
    final owner = _requirePrivateDaoOwner(userId);
    if (await getAssetById(assetId, userId: owner) == null) return null;
    return (select(
      assetStoredValue,
    )..where((s) => s.assetId.equals(assetId))).getSingleOrNull();
  }

  Future<int> insertStoredValueExtension(
    AssetStoredValueCompanion ext, {
    String? userId,
  }) => transaction(() async {
    final owner = _requirePrivateDaoOwner(userId);
    await _requirePrivateAsset(ext.assetId.value, owner);
    return into(assetStoredValue).insert(ext);
  });

  Future<AssetSubscriptionData?> getSubscriptionExtension(
    int assetId, {
    String? userId,
  }) async {
    final owner = _requirePrivateDaoOwner(userId);
    if (await getAssetById(assetId, userId: owner) == null) return null;
    return (select(
      assetSubscription,
    )..where((s) => s.assetId.equals(assetId))).getSingleOrNull();
  }

  Future<int> insertSubscriptionExtension(
    AssetSubscriptionCompanion ext, {
    String? userId,
  }) => transaction(() async {
    final owner = _requirePrivateDaoOwner(userId);
    await _requirePrivateAsset(ext.assetId.value, owner);
    return into(assetSubscription).insert(ext);
  });

  Future<List<TransactionLedgerData>> getTransactionsByAsset(
    int assetId, {
    required String userId,
  }) async {
    if (await getAssetById(assetId, userId: userId) == null) return [];
    return (select(transactionLedger)
          ..where((t) => t.assetId.equals(assetId))
          ..orderBy([(t) => OrderingTerm.desc(t.txTime)]))
        .get();
  }

  Future<int> insertTransaction(
    TransactionLedgerCompanion tx, {
    String? userId,
  }) => transaction(() async {
    final owner = _requirePrivateDaoOwner(userId);
    await _requirePrivateAsset(tx.assetId.value, owner);
    if (tx.itemId.present && tx.itemId.value != null) {
      final item = await getItemById(tx.itemId.value!, userId: owner);
      if (item == null || item.assetId != tx.assetId.value) {
        throw StateError('流水条目与权益不属于同一账户');
      }
    }
    return into(transactionLedger).insert(tx);
  });

  // ===== 标签相关 =====
  Future<List<TagData>> getAllTags({required String userId}) =>
      (select(tag)..where((t) => t.userId.equals(userId))).get();

  Future<int> insertTag(TagCompanion t, {required String userId}) =>
      into(tag).insert(t.copyWith(userId: Value(userId)));

  Future<void> assignTag(
    int assetId,
    int tagId, {
    required String userId,
  }) async {
    final asset = await getAssetById(assetId, userId: userId);
    final ownedTag =
        await (select(tag)
              ..where((t) => t.id.equals(tagId) & t.userId.equals(userId)))
            .getSingleOrNull();
    if (asset == null || ownedTag == null) {
      throw StateError('权益和标签必须属于当前账号');
    }
    await into(
      assetTag,
    ).insert(AssetTagCompanion(assetId: Value(assetId), tagId: Value(tagId)));
  }

  Future<void> removeTag(
    int assetId,
    int tagId, {
    required String userId,
  }) async {
    if (await getAssetById(assetId, userId: userId) == null) return;
    final ownedTag =
        await (select(tag)
              ..where((t) => t.id.equals(tagId) & t.userId.equals(userId)))
            .getSingleOrNull();
    if (ownedTag == null) return;
    await (delete(
      assetTag,
    )..where((at) => at.assetId.equals(assetId) & at.tagId.equals(tagId))).go();
  }

  Future<void> deleteTag(int id, {required String userId}) =>
      transaction(() async {
        final owned =
            await (select(tag)
                  ..where((t) => t.id.equals(id) & t.userId.equals(userId)))
                .getSingleOrNull();
        if (owned == null) throw StateError('标签不存在或不属于当前账户');
        await (delete(assetTag)..where((at) => at.tagId.equals(id))).go();
        await (delete(
          tag,
        )..where((t) => t.id.equals(id) & t.userId.equals(userId))).go();
      });

  Future<List<TagData>> getTagsForAsset(
    int assetId, {
    required String userId,
  }) async {
    if (await getAssetById(assetId, userId: userId) == null) return [];
    final tagIds = await (select(
      assetTag,
    )..where((at) => at.assetId.equals(assetId))).get();
    if (tagIds.isEmpty) return [];
    return (select(tag)..where(
          (t) =>
              t.id.isIn(tagIds.map((at) => at.tagId)) & t.userId.equals(userId),
        ))
        .get();
  }
}

/// 结构版本落后时先留一份库副本，再让 drift 执行 onUpgrade。
///
/// 任何一步失败都只忽略：留档是保险，不能让用户打不开 App。
Future<void> _leavePreMigrationCopy(File file, String encryptionKey) async {
  try {
    await PreMigrationBackup.beforeUpgrade(
      database: file,
      encryptionKey: encryptionKey,
      targetVersion: AppDatabase.schemaVersionValue,
    );
  } catch (_) {
    // 目录不可写、库被子进程占用等都只是少一份留档。
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    // QA 隔离目录（仅非 release 构建生效），避免验证 UI 时打开真实库。
    final override = qaDataDirOverride();
    final File file;
    if (override != null) {
      // QA 隔离目录：不迁移、不读文稿里的真实库。
      final dir = Directory(override)..createSync(recursive: true);
      file = File(p.join(dir.path, 'omnipass.db'));
    } else {
      // 库放系统应用支持目录，不再直接落在「文稿」根上；
      // 老库首次启动会复制过去并留档（见 app_paths.dart）。
      file = await currentDatabaseFile();
    }
    final encryptionKey = await DatabaseEncryptionService.getOrCreateKey();
    await _leavePreMigrationCopy(file, encryptionKey);
    await DatabaseEncryptionService.ensureEncryptedDatabase(
      file,
      encryptionKey,
    );

    return _withCommitAdmission(
      NativeDatabase(
        file,
        setup: (database) =>
            DatabaseEncryptionService.applyKey(database, encryptionKey),
      ),
    );
  });
}
