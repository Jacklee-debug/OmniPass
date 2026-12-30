part of 'asset_service.dart';

/// Immutable entry lease shared with settings' asynchronous file/clipboard work.
final class AssetTransferLease {
  AssetTransferLease._(this._generation, this._owner);
  final int _generation;
  final String _owner;
}

final class _TransferBudgetExceeded extends FormatException {
  const _TransferBudgetExceeded(super.message);
}

final class _LegacyExportCleanup {
  int payments = 0;
  int prices = 0;
  int archives = 0;

  TransferCleanupCounts get counts =>
      (payments: payments, prices: prices, archives: archives);
}

/// CSV/JSON 导入导出。
extension AssetServiceIo on AssetService {
  static const maxImportBytes = 2 * 1024 * 1024;
  static const maxImportRows = 10000;
  static const maxImportDepth = 32;

  // Archive evidence embeds historical rows. Give it a separate bounded wire
  // budget without lifting the normal row or whole clipboard limits.
  static const _maxArchiveEvidenceBytes = 8 * 1024 * 1024;
  static const _maxArchiveWireBytes = 16 * 1024 * 1024;
  static const _archiveTable = 'points_reconciliation_operations';

  static int _rowByteLimit(String table) =>
      table == _archiveTable ? _maxArchiveWireBytes : maxImportBytes;

  /// Linear, allocation-bounded preflight, before JSON/CSV builds any objects.
  /// Counts UTF-8 bytes directly (including surrogate pairs) without encoding
  /// a second full copy of an already oversized clipboard string.
  void _checkImportBudget(
    String input, {
    required bool json,
    int byteLimit = maxImportBytes,
  }) {
    Never tooLarge() => throw _TransferBudgetExceeded(
      '导入内容超过 ${byteLimit ~/ (1024 * 1024)} MiB，请拆分后重试',
    );
    if (input.length > byteLimit) tooLarge();
    var bytes = 0;
    for (var i = 0; i < input.length; i++) {
      final c = input.codeUnitAt(i);
      if (c <= 0x7f) {
        bytes++;
      } else if (c <= 0x7ff) {
        bytes += 2;
      } else if (c >= 0xd800 &&
          c <= 0xdbff &&
          i + 1 < input.length &&
          input.codeUnitAt(i + 1) >= 0xdc00 &&
          input.codeUnitAt(i + 1) <= 0xdfff) {
        bytes += 4;
        i++;
      } else {
        bytes += 3;
      }
      if (bytes > byteLimit) tooLarge();
    }
    var quoted = false, escaped = false;
    var fieldStart = true, fieldClosed = false;
    var rows = 0, columns = 1;
    var rowStart = 0;
    final stack = <int>[];
    final expectingArrayValue = <bool>[];
    for (var i = 0; i < input.length; i++) {
      final c = input.codeUnitAt(i);
      if (json) {
        if (quoted) {
          if (escaped) {
            escaped = false;
          } else if (c == 92) {
            escaped = true;
          } else if (c == 34) {
            quoted = false;
          }
          continue;
        }
        if (c == 32 || c == 9 || c == 10 || c == 13) continue;
        if (c == 93 || c == 125) {
          if (stack.isNotEmpty) {
            stack.removeLast();
            expectingArrayValue.removeLast();
          }
          continue;
        }
        if (c == 44) {
          if (stack.isNotEmpty && stack.last == 91) {
            expectingArrayValue[stack.length - 1] = true;
          }
          continue;
        }
        if (stack.isNotEmpty && stack.last == 91 && expectingArrayValue.last) {
          expectingArrayValue[stack.length - 1] = false;
          if (++rows > maxImportRows) {
            throw const _TransferBudgetExceeded('导入记录超过 10000 行，请拆分后重试');
          }
        }
        if (c == 34) quoted = true;
        if (c == 91 || c == 123) {
          stack.add(c);
          expectingArrayValue.add(c == 91);
          if (stack.length > maxImportDepth) {
            throw const FormatException('JSON 嵌套超过 32 层');
          }
        }
      } else {
        if (quoted) {
          if (c == 34) {
            if (i + 1 < input.length && input.codeUnitAt(i + 1) == 34) {
              i++;
            } else {
              quoted = false;
              fieldClosed = true;
            }
          }
          continue;
        }
        if (c == 34) {
          if (!fieldStart) throw const FormatException('CSV 引号格式无效');
          quoted = true;
          fieldStart = false;
          continue;
        }
        if (c == 44) {
          if (++columns > 64) throw const FormatException('CSV 超过 64 列');
          fieldStart = true;
          fieldClosed = false;
        } else if (c == 10 || c == 13) {
          if (++rows > maxImportRows + 1) {
            throw const FormatException('导入记录超过 10000 行，请拆分后重试');
          }
          if (c == 13 &&
              i + 1 < input.length &&
              input.codeUnitAt(i + 1) == 10) {
            i++;
          }
          rowStart = i + 1;
          columns = 1;
          fieldStart = true;
          fieldClosed = false;
        } else {
          if (fieldClosed) throw const FormatException('CSV 引号格式无效');
          fieldStart = false;
        }
      }
    }
    if (!json && quoted) throw const FormatException('CSV 引号未闭合');
    if (!json && rowStart < input.length && ++rows > maxImportRows + 1) {
      throw const FormatException('导入记录超过 10000 行，请拆分后重试');
    }
  }

  Future<AssetTransferLease> captureTransferLease() async {
    final generation = SessionNotificationAction.commitEpoch.value;
    final owner = await _requireCurrentUserId();
    final lease = AssetTransferLease._(generation, owner);
    _checkTransferEpoch(lease);
    return lease;
  }

  void _checkTransferEpoch(AssetTransferLease lease) {
    if (lease._generation != SessionNotificationAction.commitEpoch.value) {
      throw StateError('迁移期间会话已失效，请重新登录后重试');
    }
  }

  /// Last synchronous check at a sensitive return/file/clipboard dispatch.
  /// Unlike the owner resolver this invokes no external callback or await.
  void assertTransferLeaseCurrent(AssetTransferLease lease) =>
      _checkTransferEpoch(lease);

  Future<void> validateTransferLease(AssetTransferLease lease) async {
    _checkTransferEpoch(lease);
    final owner = await _requireCurrentUserId();
    _checkTransferEpoch(lease);
    if (owner != lease._owner) throw StateError('迁移期间账户已切换');
  }

  Future<void> _guardTransferCommit(AssetTransferLease lease) async {
    _checkTransferEpoch(lease);
    await _db.requireCommitAdmission(
      CommitAdmissionGuard(
        leases: [
          SessionNotificationAction.commitEpoch.capture(lease._generation),
        ],
        ranges: const [],
        invalidLease: StateError('迁移期间会话已失效，已回滚'),
        invalidTime: StateError('迁移期间会话已失效，已回滚'),
      ),
    );
    _checkTransferEpoch(lease);
  }

  static const _csvHeaders = [
    'ID',
    '名称',
    '平台',
    '分类',
    '类型',
    '卡号',
    '绑定手机',
    '绑定邮箱',
    '余额',
    '单位',
    '状态',
    '到期日期',
    '备注',
    '订阅周期',
    '订阅价格',
    '下次续费',
    '创建时间',
    '条目摘要（有损）',
    '实付金额',
    '实付币种',
    '现金方向',
  ];

  String _formatDate(DateTime? value) =>
      value == null ? '' : DateFormat('yyyy-MM-dd').format(value);

  bool _csvNeedsEscape(String value) =>
      RegExp(r"^[\x00-\x20\x7f-\x9f\uFEFF]*[=+@-]").hasMatch(value) ||
      RegExp(r'^[\x00-\x20]*[\x00-\x1f\x7f-\x9f\uFEFF]').hasMatch(value);

  String _csvEscape(String value) =>
      value.startsWith("'") || _csvNeedsEscape(value) ? "'$value" : value;

  String _csvUnescape(String value) {
    if (value.startsWith("'")) {
      final rest = value.substring(1);
      if (rest.startsWith("'") || _csvNeedsEscape(rest)) return rest;
    }
    return value.trim();
  }

  String _normalizeCsvNewlines(String value) {
    final result = StringBuffer();
    var quoted = false;
    for (var i = 0; i < value.length; i++) {
      final c = value.codeUnitAt(i);
      if (c == 34) quoted = !quoted;
      if (c == 13 && !quoted) {
        result.write('\n');
        if (i + 1 < value.length && value.codeUnitAt(i + 1) == 10) i++;
      } else {
        result.writeCharCode(c);
      }
    }
    return result.toString();
  }

  /// CSV 金额列：导出折算成人民币的合计（v20 起外币也按用户填的折算额计入；
  /// 未折算的历史外币行不参与，避免伪造汇率）。
  Future<String> _csvPaidAmount({required int assetId}) async {
    final total = await _sumPaidBaseCents(
      _db,
      'FROM transaction_ledger l WHERE l.asset_id = ? AND l.cash_direction = ?',
      [Variable.withInt(assetId), Variable.withString('out')],
    );
    return total == null ? '' : formatExactCents(total);
  }

  Future<String> _csvPaidCurrency({required int assetId}) async {
    final amount = await _csvPaidAmount(assetId: assetId);
    return amount.isEmpty ? '' : 'CNY';
  }

  Future<String> _csvPaidDirection({required int assetId}) async {
    final amount = await _csvPaidAmount(assetId: assetId);
    return amount.isEmpty ? '' : 'out';
  }

  // ===== 数据导出 =====

  /// Human-readable lossy summary. It cannot restore items or history.
  Future<String> exportToCsv() async {
    final lease = await captureTransferLease();
    final userId = lease._owner;
    final result = await _db.transaction(() async {
      await _guardTransferCommit(lease);
      final assets = <AssetWithPlatform>[];
      for (final asset in await _db.getAllAssets(userId: userId)) {
        assets.add(
          AssetWithPlatform(
            asset: asset,
            merchant: await _db.getMerchantById(asset.platformId, userId),
          ),
        );
      }
      final rows = <List<dynamic>>[_csvHeaders];

      for (final item in assets) {
        final asset = item.asset;
        final items = await _db.getItemsByAsset(asset.id, userId: userId);
        final facts = AssetFactProjection(asset: asset, items: items);
        final quantities = [
          for (final type in facts.currentByTypeAndUnit.entries)
            for (final unit in type.value.entries) (unit.key, unit.value),
        ];
        // A mixed-unit summary has no single numeric balance. Never sum unlike
        // quantities; the explicitly lossy item summary below retains each fact.
        final Object balance =
            quantities.isEmpty && items.any((i) => i.itemType == 'usage_quota')
            ? ''
            : quantities.isEmpty
            ? 0
            : quantities.length == 1
            ? quantities.single.$2
            : '';
        final unit = quantities.length == 1 ? quantities.single.$1 : '';
        final subscription = asset.assetType == 'subscription'
            ? await _db.getSubscriptionExtension(asset.id, userId: userId)
            : null;
        // The legacy CSV price column carries a historical reference.
        final subscriptionPrice =
            subscription?.renewPrice ??
            subscription?.actualPrice ??
            subscription?.originalPrice;
        rows.add([
          asset.id,
          asset.name ?? '',
          item.merchant?.name ?? '未知',
          assetCategoryDisplayName(asset.categoryId),
          asset.assetType,
          asset.cardNumber ?? '',
          asset.bindingPhone ?? '',
          asset.bindingEmail ?? '',
          balance,
          unit,
          asset.status,
          _formatDate(facts.effectiveUntil),
          asset.remark ?? '',
          subscription?.billingCycle ?? '',
          subscriptionPrice?.toString() ?? '',
          _formatDate(subscription?.nextRenewDate),
          DateFormat('yyyy-MM-dd HH:mm').format(asset.createdAt),
          items
              .map(
                (item) =>
                    '${item.name} [${item.itemType}]: 当前 ${item.current} ${item.unit}; '
                    '基准 ${item.baseline ?? '未记录'}; 到期 ${_formatDate(item.expiresAt)}; '
                    '周期 ${item.renewCycle ?? '无'}; 自动续费 ${item.autoRenew ? '是' : '否'}',
              )
              .join('\n'),
          await _csvPaidAmount(assetId: asset.id),
          await _csvPaidCurrency(assetId: asset.id),
          await _csvPaidDirection(assetId: asset.id),
        ]);
      }

      await validateTransferLease(lease);
      return const ListToCsvConverter(eol: '\r\n').convert([
        rows.first,
        for (final row in rows.skip(1))
          [
            for (var i = 0; i < row.length; i++)
              // ID, numeric quantity/price and ISO dates are data, not text formulas.
              if (const {0, 8, 11, 14, 15, 16}.contains(i))
                row[i]
              else
                _csvEscape(row[i].toString()),
          ],
      ]);
    });
    await validateTransferLease(lease);
    _checkTransferEpoch(lease);
    return result;
  }

  static const _jsonFormat = 'omnipass-assets';
  static const _jsonVersion = 1;
  static const _portableJsonVersion = 2;
  static const _supportedImportVersions = {_jsonVersion, _portableJsonVersion};
  static const _supportedSourceSchemas = {
    12,
    13,
    14,
    15,
    16,
    17,
    18,
    19,
    20,
    21,
    22,
    23,
  };

  // Additive business columns. Validate the source shape before supplying
  // defaults. The same defaults are used for old nested A10 snapshots.
  static const _sourceColumns = <String, Map<String, (int, Object?)>>{
    'asset_base': {'items_authoritative': (13, 0)},
    'asset_points': {'legacy_source': (23, 1)},
    'asset_items': {'term_inherited': (21, 0)},
    'merchants': {
      'region': (22, '未限定/通用'),
      'contact_name': (19, null),
      'contact_email': (19, null),
      'address': (19, null),
      'service_hours': (19, null),
    },
    'asset_subscription': {
      'agreed_price_cents': (18, null),
      'agreed_currency': (23, null),
    },
    'transaction_ledger': {
      'paid_amount_cents': (18, null),
      'paid_currency': (18, null),
      'cash_direction': (18, null),
      'paid_base_cents': (20, null),
      'fx_rate_micros': (20, null),
    },
  };

  static bool _normalizeSourceRow(
    String table,
    Map<String, dynamic> row,
    int version,
  ) {
    final columns = _sourceColumns[table];
    if (columns == null) return false;
    var changed = false;
    for (final column in columns.entries) {
      final (introduced, value) = column.value;
      if (version >= introduced) continue;
      if (row.containsKey(column.key)) {
        throw FormatException('$table.${column.key} 不属于源数据库版本');
      }
      row[column.key] = value;
      changed = true;
    }
    return changed;
  }

  // Evidence schema 14 identifies the archive envelope. Its rows can come
  // from different business schemas, but each archive must have one coherent
  // shape. Validate the digest before normalizing copies of those rows.
  static int _evidenceSourceSchema(
    Map<String, List<Map<String, dynamic>>> nested,
  ) {
    final candidates = _supportedSourceSchemas.where(
      (version) => version >= 14,
    );
    for (final version in candidates.toList().reversed) {
      final matches = _sourceColumns.entries.every(
        (table) => nested[table.key]!.every(
          (row) => table.value.entries.every(
            (field) =>
                row.containsKey(field.key) == (version >= field.value.$1),
          ),
        ),
      );
      if (matches) return version;
    }
    throw const FormatException('对账历史快照字段版本不一致');
  }

  // All owner-bearing portable rows bind to the importing account, including
  // dictionaries whose NULL owner would otherwise mean globally shared.
  static const _jsonOwnerTables = {
    'platform_category',
    'platform_category_asset_type',
    'merchants',
    'asset_base',
    'asset_items',
    'tag',
    'points_reconciliation_operations',
  };

  // Explicit allow-list: neither identities nor device/key material is portable.
  // Order is also the insertion order for the dependency graph.
  static const _jsonTables = [
    'platform_category',
    'platform_category_asset_type',
    'merchants',
    'asset_base',
    'asset_items',
    'asset_points',
    'points_batch',
    'asset_stored_value',
    'asset_subscription',
    'transaction_ledger',
    'tag',
    'asset_tag',
    'points_reconciliation_operations',
  ];

  /// Account-scoped SQL filters for the 13-table migration allowlist. Shared by
  /// the bounded file export and the legacy string export so both read exactly
  /// the same rows; the owner is bound as repeated string parameters.
  static Map<String, String> _accountFilters() {
    const owned = 'SELECT id FROM asset_base WHERE user_id = ?';
    const platforms = 'SELECT platform_id FROM asset_base WHERE user_id = ?';
    const categories =
        'SELECT platform_category_id FROM merchants WHERE id IN ($platforms)';
    return <String, String>{
      // A foreign reference never authorizes another owner's dictionary. A
      // missing parent then fails full-graph validation before any delivery.
      'platform_category':
          'id IN ($categories) AND (user_id = ? OR user_id IS NULL)',
      'platform_category_asset_type':
          'platform_category_id IN ($categories) '
          'AND (user_id = ? OR user_id IS NULL)',
      'merchants': 'id IN ($platforms) AND (user_id = ? OR user_id IS NULL)',
      'asset_base': 'user_id = ?',
      'asset_items': 'asset_id IN ($owned) AND user_id = ?',
      'asset_points': 'asset_id IN ($owned)',
      'points_batch':
          'asset_points_id IN '
          '(SELECT id FROM asset_points WHERE asset_id IN ($owned))',
      'asset_stored_value': 'asset_id IN ($owned)',
      'asset_subscription': 'asset_id IN ($owned)',
      'transaction_ledger': 'asset_id IN ($owned)',
      'tag': 'user_id = ?',
      'points_reconciliation_operations': 'user_id = ?',
      'asset_tag':
          'asset_id IN ($owned) AND tag_id IN '
          '(SELECT id FROM tag WHERE user_id = ?)',
    };
  }

  /// Complete account transfer, including deleted assets and their history.
  /// v2 stores SQL columns with ownerless structured reconciliation evidence;
  /// dates are Unix seconds and booleans are 0/1. v1 remains import-only.
  /// Plaintext: card/contact/remarks remain personal data, not an encrypted backup.
  Future<String> exportToJson({bool cleanLegacy = false}) async {
    final cleanup = cleanLegacy ? _LegacyExportCleanup() : null;
    final lease = await captureTransferLease();
    final userId = lease._owner;
    final result = await _db.transaction(() async {
      await _guardTransferCommit(lease);
      final filters = _accountFilters();
      final tables = <String, List<Map<String, dynamic>>>{};
      for (final table in _jsonTables) {
        final filter = filters[table]!;
        final rows = await _db
            .customSelect(
              'SELECT * FROM "$table" WHERE $filter ORDER BY rowid',
              variables: [
                for (var i = 0; i < '?'.allMatches(filter).length; i++)
                  Variable.withString(userId),
              ],
            )
            .get();
        final exported = tables[table] = <Map<String, dynamic>>[];
        for (final row in rows) {
          final data = Map<String, dynamic>.from(row.data)..remove('user_id');
          if (cleanup == null ||
              await _keepLegacyExportRow(table, data, cleanup)) {
            exported.add(data);
          }
        }
      }
      // Validate stored owner-bound evidence first: portability must never
      // repair an invalid stored digest, schema, graph or nested budget.
      await _validateJsonTables(tables);
      for (final row in tables['points_reconciliation_operations']!) {
        final evidence =
            jsonDecode(row['evidence_json'] as String) as Map<String, dynamic>;
        evidence.remove('owner');
        row['evidence_json'] = canonicalReconciliationJson(evidence);
        final plan =
            jsonDecode(row['plan_json'] as String) as Map<String, dynamic>;
        plan['digest'] = sha256
            .convert(utf8.encode(row['evidence_json'] as String))
            .toString();
        row['plan_json'] = canonicalReconciliationJson(plan);
      }
      await _validateJsonTables(tables, portableArchive: true);
      await validateTransferLease(lease);
      return jsonEncode({
        'format': _jsonFormat,
        'version': _portableJsonVersion,
        'schemaVersion': _db.schemaVersion,
        'catalogVersion': catalogVersion,
        'timestampEncoding': 'unix-seconds',
        'tables': tables,
      });
    });
    await validateTransferLease(lease);
    _checkTransferEpoch(lease);
    return result;
  }

  static const _jsonLinks = {
    'platform_category_id': 'platform_category',
    'platform_id': 'merchants',
    'asset_id': 'asset_base',
    'item_id': 'asset_items',
    'asset_points_id': 'asset_points',
    'tag_id': 'tag',
    // v1: the replacement card is identified by asset_base.id.
    'replaced_by': 'asset_base',
  };

  static const _cashDirections = {'out', 'in', 'none'};

  bool _validPortableCash(Map<String, dynamic> row) {
    final amount = row['paid_amount_cents'];
    final currency = row['paid_currency'];
    final direction = row['cash_direction'];
    if ((amount != null && amount is! int) ||
        (currency != null && currency is! String) ||
        (direction != null && direction is! String)) {
      return false;
    }
    try {
      AssetService._validateCashEvent(direction as String?, amount as int?);
      return AssetService._resolvePaidCurrency(currency as String?, amount) ==
          currency;
    } on ArgumentError {
      return false;
    }
  }

  bool _validPortableFx(
    Map<String, dynamic> row, {
    required bool archiveEvidence,
  }) {
    final base = row['paid_base_cents'];
    final rate = row['fx_rate_micros'];
    if (base == null || rate == null) return base == null && rate == null;
    final amount = row['paid_amount_cents'];
    final currency = row['paid_currency'];
    if (amount is! int ||
        base is! int ||
        rate is! int ||
        base < 0 ||
        base > kPortableIntegerLimit ||
        rate <= 0 ||
        rate > kPortableIntegerLimit) {
      return false;
    }
    if (currency == PaidCurrency.cny) {
      return base == amount && rate == AssetService.kFxRateOne;
    }
    return base > 0 &&
        (archiveEvidence ||
            isConsistentFxPair(
              amount,
              base,
              rate,
              acceptLegacyRatePrecision: true,
            ));
  }

  /// Changes only the detached export/validation row. A recognized direction
  /// survives loss of its amount, and a valid original payment survives loss
  /// of its conversion.
  bool _clearUnportablePayment(
    Map<String, dynamic> row, {
    bool archiveEvidence = false,
  }) {
    final cashValid = _validPortableCash(row);
    final fxValid =
        cashValid && _validPortableFx(row, archiveEvidence: archiveEvidence);
    if (cashValid && fxValid) return false;
    if (!cashValid) {
      row['paid_amount_cents'] = null;
      row['paid_currency'] = null;
      if (!_cashDirections.contains(row['cash_direction'])) {
        row['cash_direction'] = null;
      }
    }
    if (!fxValid) {
      row['paid_base_cents'] = null;
      row['fx_rate_micros'] = null;
    }
    return true;
  }

  Future<bool> _keepLegacyExportRow(
    String table,
    Map<String, dynamic> row,
    _LegacyExportCleanup cleanup,
  ) async {
    if (table == 'transaction_ledger' && _clearUnportablePayment(row)) {
      cleanup.payments++;
    } else if (table == 'asset_subscription') {
      final agreed = row['agreed_price_cents'];
      if (agreed != null &&
          (agreed is! int || agreed < 0 || agreed > kAmountMaxCents)) {
        row['agreed_price_cents'] = null;
        cleanup.prices++;
      }
    } else if (table == _archiveTable) {
      try {
        // Check a bounded original before encoding the enclosing row. Invalid
        // digests and other non-budget defects still fail closed.
        _checkReconciliationArchiveBudget(row);
        _checkImportBudget(
          jsonEncode(row),
          json: true,
          byteLimit: _maxArchiveWireBytes,
        );
        if (!await _validateReconciliationArchive(
          row,
          inspectLegacyPayments: true,
        )) {
          return true;
        }
      } on _TransferBudgetExceeded {
        // This legacy archive cannot fit either portable representation.
      }
      cleanup.archives++;
      return false;
    }
    return true;
  }

  /// Validate the exact full schema before interpolation or insertion. SQLite's
  /// permissive affinity is not a validator; no defaults may conceal lost fields.
  Future<void> _validateJsonTables(
    Map<String, List<Map<String, dynamic>>> tables, {
    bool archiveEvidence = false,
    bool portableArchive = false,
  }) async {
    return _validateTransferGraph(
      _MemoryTransferGraph(tables),
      archiveEvidence: archiveEvidence,
      portableArchive: portableArchive,
    );
  }

  Future<void> _validateTransferGraph(
    _TransferGraph graph, {
    bool archiveEvidence = false,
    bool portableArchive = false,
  }) async {
    const booleans = {
      'is_active',
      'is_real_name',
      'is_transferable',
      'is_deleted',
      'items_authoritative',
      'auto_renew',
      'cancel_at_period_end',
      'is_trial',
      'term_inherited',
    };
    const dates = {
      'created_at',
      'updated_at',
      'inserted_at',
      'acquired_at',
      'activated_at',
      'effective_from',
      'effective_until',
      'last_used_at',
      'expires_at',
      'start_at',
      'lost_at',
      'current_period_start',
      'current_period_end',
      'next_renew_date',
      'trial_end',
      'tx_time',
    };
    for (final table in _jsonTables) {
      final columns = await _db
          .customSelect('PRAGMA table_info("$table")')
          .get();
      final schema = {
        for (final column in columns)
          if (column.read<String>('name') != 'user_id')
            column.read<String>('name'): column.data,
      };
      for (final row in graph.rows(table)) {
        if (row.length != schema.length ||
            row.keys.any((key) => !schema.containsKey(key))) {
          throw FormatException('$table 字段不完整或包含不允许的字段');
        }
        for (final field in schema.entries) {
          final key = field.key;
          final value = row[key];
          final column = field.value;
          if (value == null) {
            if (column['notnull'] == 1 || column['pk'] == 1) {
              throw FormatException('$table.$key 不能为空');
            }
            continue;
          }
          final type = (column['type'] as String).toUpperCase();
          if (type == 'REAL') {
            if (value is! num || !value.isFinite) {
              throw FormatException('$table.$key 必须是有限数值');
            }
            final signed =
                (table == 'asset_items' &&
                    key == 'current' &&
                    allowsSignedItemCurrent(row['item_type'])) ||
                (table == 'asset_base' &&
                    key == 'remaining_value' &&
                    allowsSignedAssetRemaining(row['asset_type'])) ||
                (table == 'transaction_ledger' && key == 'balance_after') ||
                (table == 'transaction_ledger' &&
                    key == 'tx_amount' &&
                    row['tx_type'] == 'adjust');
            if (value < 0 && !signed) {
              throw FormatException('$table.$key 不能为负数');
            }
            final isQuantity =
                (table == 'asset_items' &&
                    (key == 'current' || key == 'baseline')) ||
                (table == 'asset_base' &&
                    (key == 'total_value' || key == 'remaining_value')) ||
                (table == 'points_batch' &&
                    (key == 'original_amount' || key == 'remaining_amount'));
            if (!archiveEvidence &&
                isQuantity &&
                !isValidAssetQuantity(value)) {
              throw FormatException(
                '$table.$key 超出数量上限 $maxAssetQuantity，请先在源设备核对并修正该数值',
              );
            }
          } else if (type == 'INTEGER') {
            if (value is! int ||
                value < -kPortableIntegerLimit ||
                value > kPortableIntegerLimit) {
              throw FormatException('$table.$key 必须是安全范围内的整数');
            }
            if ((key == 'id' || _jsonLinks.containsKey(key)) && value <= 0) {
              throw FormatException('$table.$key ID 必须为正整数');
            }
            if (booleans.contains(key) && value != 0 && value != 1) {
              throw FormatException('$table.$key 必须为 0 或 1');
            }
            if (dates.contains(key) &&
                (value < -62135596800 || value > 253402300799)) {
              throw FormatException('$table.$key 日期必须在公元 1–9999 年内');
            }
            if (const {'billing_day', 'due_day'}.contains(key) &&
                (value < 1 || value > 31)) {
              throw FormatException('$table.$key 必须在 1–31 范围内');
            }
            if (const {'rolling_months', 'total_paid_periods'}.contains(key) &&
                value < 0) {
              throw FormatException('$table.$key 不能为负数');
            }
          } else if (type == 'TEXT') {
            final textLimit = table == _archiveTable && key == 'evidence_json'
                ? _maxArchiveEvidenceBytes
                : 1000000;
            if (value is! String || value.length > textLimit) {
              throw FormatException('$table.$key 必须是长度受限的文本');
            }
            final maxLength = switch ('$table.$key') {
              'platform_category.name' ||
              'merchants.category' ||
              'tag.name' => 50,
              'merchants.name' => 100,
              'asset_base.asset_type' => 20,
              'asset_base.category_id' ||
              'platform_category_asset_type.asset_category_id' => 30,
              _ => null,
            };
            if (maxLength != null &&
                (value.trim().isEmpty || value.length > maxLength)) {
              throw FormatException('$table.$key 长度无效');
            }
          } else {
            throw FormatException('$table.$key 不支持的列类型 $type');
          }
        }
        void enumValue(String key, Set<String> values) {
          if (row[key] != null && !values.contains(row[key])) {
            throw FormatException('$table.$key 不支持的值');
          }
        }

        if (table == 'asset_base') {
          enumValue('asset_type', {
            'points',
            'stored_value',
            'subscription',
            'credit',
            'mileage',
            'debt',
            'other',
          });
        } else if (table == 'asset_items') {
          // membership is an actual frozen v9 type; preserve, do not fabricate.
          enumValue('item_type', {
            'balance',
            'times',
            'points',
            'miles',
            'mileage', // Current creation UI; historical `miles` remains unchanged.
            'service',
            'credit',
            'debt',
            'duration',
            'ticket',
            'membership', 'credits', 'usage_quota',
          });
          if (row['item_type'] == 'usage_quota' &&
              (!quotaUnits.contains(row['unit']) ||
                  !isValidQuota(row['current']) ||
                  (row['baseline'] != null &&
                      !isValidQuota(row['baseline'])))) {
            throw const FormatException('使用额度的单位或数量无效');
          }
          enumValue('renew_cycle', itemRenewalCycles.keys.toSet());
        } else if (table == 'asset_subscription') {
          final currency = row['agreed_currency'];
          if (currency != null &&
              !PaidCurrency.isSupported(currency as String)) {
            throw const FormatException('订阅约定币种不受支持');
          }
          try {
            AssetService._validateAgreedPrice(
              row['agreed_price_cents'] as int?,
            );
          } on ArgumentError {
            throw const FormatException('订阅约定价超出单笔允许范围');
          }
          if (SubscriptionBillingCycle.fromId(
                row['billing_cycle'] as String?,
              ) ==
              null) {
            throw const FormatException(
              'asset_subscription.billing_cycle 不支持的值',
            );
          }
        } else if (table == 'transaction_ledger') {
          enumValue('tx_type', {
            'recharge',
            'consume',
            'refund',
            'earn',
            'redeem',
            'repay',
            'bill',
            'adjust',
            'expire',
            // 实际写入路径用的两个值：开通/购买与续费。
            // 白名单漏了它们，导致「记过花钱」的账号根本导不出迁移文件。
            'purchase',
            'renewal',
          });
          enumValue('tx_direction', {'in', 'out'});
          if (!_validPortableCash(row)) {
            throw const FormatException('流水实付金额、币种或现金方向无效');
          }
          if (!_validPortableFx(row, archiveEvidence: archiveEvidence)) {
            throw const FormatException('流水实付金额、币种或折算字段组合无效');
          }
        } else if (table == 'points_batch') {
          enumValue('status', {'active', 'consumed', 'expired'});
          if ((row['remaining_amount'] as num) >
              (row['original_amount'] as num)) {
            throw const FormatException('积分批次剩余不能大于初始数量');
          }
        }
        graph.index(table, row, schema);
      }
    }
    for (final table in _jsonTables) {
      for (final row in graph.rows(table)) {
        if (table == 'points_reconciliation_operations') {
          await _validateReconciliationArchive(row, portable: portableArchive);
        }
        for (final link in _jsonLinks.entries) {
          if (archiveEvidence && link.key == 'platform_id') continue;
          final value = row[link.key];
          if (value != null && graph.find(link.value, value as int) == null) {
            throw FormatException('$table.${link.key} 引用了文件之外的记录');
          }
        }
        if (table == 'transaction_ledger' &&
            row['item_id'] != null &&
            graph.find('asset_items', row['item_id'] as int)!['asset_id'] !=
                row['asset_id']) {
          throw const FormatException('流水与条目必须属于同一权益');
        }
      }
    }
  }

  /// Append a complete v1/v2 transfer to the active account; return asset count.
  /// Every identifier is newly allocated. Ledger rows are restored as history,
  /// never replayed against `current`. No existing account/dictionary is updated.
  /// Old unversioned JSON arrays were lossy summaries and are rejected explicitly.
  Future<int> importFromJson(String jsonContent) async {
    _requireTopLevelImport();
    _checkImportBudget(jsonContent, json: true);
    final lease = await captureTransferLease();
    final userId = lease._owner;
    final dynamic document = jsonDecode(jsonContent);
    if (document is List) {
      throw const FormatException(
        '旧版 JSON 是有损摘要，不包含完整条目、标签和流水，不能用于完整迁移；请重新导出版本化 JSON',
      );
    }
    if (document is! Map<String, dynamic> ||
        document.keys.toSet().difference(const {
          'format',
          'version',
          'schemaVersion',
          'timestampEncoding',
          'catalogVersion',
          'tables',
        }).isNotEmpty ||
        document['format'] != _jsonFormat ||
        document['version'] is! int ||
        !_supportedImportVersions.contains(document['version']) ||
        document['schemaVersion'] is! int ||
        !_supportedSourceSchemas.contains(document['schemaVersion']) ||
        document['timestampEncoding'] != 'unix-seconds' ||
        (document.containsKey('catalogVersion') &&
            document['catalogVersion'] is! String) ||
        document['tables'] is! Map<String, dynamic>) {
      throw const FormatException('不支持的 JSON 格式或版本');
    }
    final tables = <String, List<Map<String, dynamic>>>{};
    final payload = document['tables'] as Map<String, dynamic>;
    if ((document['schemaVersion'] as int) < 14) {
      if (payload.containsKey('points_reconciliation_operations')) {
        throw const FormatException('Schema12/13 不支持对账记录表');
      }
      payload['points_reconciliation_operations'] = <dynamic>[];
    }
    if (payload.keys.toSet().difference(_jsonTables.toSet()).isNotEmpty ||
        _jsonTables.any((table) => payload[table] is! List)) {
      throw const FormatException('JSON 表集合不完整或包含不允许导入的表');
    }
    for (final table in _jsonTables) {
      tables[table] = [
        for (final row in payload[table] as List)
          if (row is Map<String, dynamic>)
            Map<String, dynamic>.from(row)
          else
            throw FormatException('$table 行格式无效'),
      ];
    }
    final sourceSchema = document['schemaVersion'] as int;
    for (final table in tables.entries) {
      for (final row in table.value) {
        _normalizeSourceRow(table.key, row, sourceSchema);
      }
    }
    final portable = (document['version'] as int) == _portableJsonVersion;
    // Validate original wire structure, nested budgets and digest before
    // binding an owner or canonicalizing away any malformed input.
    await _validateJsonTables(tables, portableArchive: portable);
    if (portable) {
      for (final row in tables['points_reconciliation_operations']!) {
        _bindPortableReconciliationOwner(row, userId);
      }
    }
    final typedParents = tables['asset_items']!
        .map((item) => item['asset_id'])
        .toSet();
    for (final row in tables['asset_base']!) {
      if (typedParents.contains(row['id'])) row['items_authoritative'] = 1;
    }
    final sourceDigest = sha256.convert(utf8.encode(jsonContent)).toString();
    var assetCount = tables['asset_base']!.length;
    final operation = _newImportOperation();
    await _serializeImport(
      lease,
      () => _db.transaction(() async {
        await _guardTransferCommit(lease);
        final previous = await _completedImport(userId, sourceDigest);
        if (previous != null) {
          assetCount = previous.assetCount;
          await validateTransferLease(lease);
          return;
        }
        await _requireEmptyImportTarget(userId);
        final ids = <String, Map<int, int>>{};
        for (final table in _jsonTables) {
          ids[table] = {};
          for (final source in tables[table]!) {
            final row = Map<String, dynamic>.from(source);
            final sourceId = row.remove('id');
            for (final link in _jsonLinks.entries) {
              final value = row[link.key];
              if (value == null) continue;
              final mapped = ids[link.value]?[value];
              if (mapped == null) {
                throw FormatException('$table.${link.key} 引用了文件之外的记录');
              }
              row[link.key] = mapped;
            }
            if (table == 'points_reconciliation_operations') {
              _remapReconciliationArchive(row, userId);
            }
            if (_jsonOwnerTables.contains(table)) {
              row['user_id'] = userId;
            }
            await _db.customStatement(
              'INSERT INTO "$table" '
              '(${row.keys.map((key) => '"$key"').join(', ')}) '
              'VALUES (${row.keys.map((_) => '?').join(', ')})',
              row.values.toList(),
            );
            if (sourceId != null) {
              final inserted = await _db
                  .customSelect('SELECT last_insert_rowid() AS id')
                  .getSingle();
              ids[table]![sourceId as int] = inserted.read<int>('id');
            }
          }
        }
        await _db.customStatement(
          'INSERT INTO asset_transfer_receipts(operation_id,user_id,source_version,source_schema,source_digest,counts_json) VALUES(?,?,?,?,?,?)',
          [
            operation,
            userId,
            document['version'],
            document['schemaVersion'],
            sourceDigest,
            jsonEncode({
              for (final table in _jsonTables) table: tables[table]!.length,
            }),
          ],
        );
        await validateTransferLease(lease);
      }),
    );
    _db.markTablesUpdated(
      _db.allTables.where(
        (table) => _jsonTables.contains(table.actualTableName),
      ),
    );
    await validateTransferLease(lease);
    _checkTransferEpoch(lease);
    return assetCount;
  }

  /// Imports the app's CSV export format. Source IDs are ignored, new assets
  /// belong to the active account, and a malformed file is rolled back atomically.
  Future<int> importFromCsv(String csvContent) async {
    _checkImportBudget(csvContent, json: false);
    if (csvContent.trim().isEmpty) {
      throw const FormatException('CSV 内容为空');
    }

    final rows = const CsvToListConverter(
      eol: '\n',
      shouldParseNumbers: false,
    ).convert(_normalizeCsvNewlines(csvContent));
    if (rows.isEmpty) throw const FormatException('CSV 文件没有表头');

    final headers = rows.first.map((cell) => cell.toString().trim()).toList();
    if (headers.toSet().length != headers.length) {
      throw const FormatException('CSV 列名重复');
    }
    const requiredHeaders = ['名称', '平台', '分类', '类型', '余额', '单位'];
    final missingHeaders = requiredHeaders.where(
      (header) => !headers.contains(header),
    );
    if (missingHeaders.isNotEmpty) {
      throw FormatException('CSV 缺少必需列：${missingHeaders.join('、')}');
    }
    final lease = await captureTransferLease();
    if (rows.length == 1) return 0;

    final userId = lease._owner;
    final merchantIds = <String, int>{
      for (final merchant in await _db.getAllMerchants(userId))
        merchant.name: merchant.id,
    };
    final columnIndex = {
      for (var i = 0; i < headers.length; i++) headers[i]: i,
    };
    var importedCount = 0;

    final sourceDigest = sha256.convert(utf8.encode(csvContent)).toString();
    await _serializeImport(
      lease,
      () => _db.transaction(() async {
        await _guardTransferCommit(lease);
        // 与 JSON 导入共用回执表：同一份 CSV 重试只落一次，不产生重复资产。
        final previous = await _completedImport(userId, sourceDigest);
        if (previous != null) {
          importedCount = previous.assetCount;
          await validateTransferLease(lease);
          return;
        }
        for (var rowIndex = 1; rowIndex < rows.length; rowIndex++) {
          final row = rows[rowIndex];
          if (row.every((cell) => cell.toString().trim().isEmpty)) continue;
          if (row.length != headers.length) {
            throw FormatException('CSV 第 ${rowIndex + 1} 行字段数量与表头不一致');
          }
          String cell(String name) =>
              _csvUnescape(row[columnIndex[name]!].toString());
          String optionalCell(String name) => columnIndex.containsKey(name)
              ? _csvUnescape(row[columnIndex[name]!].toString())
              : '';

          final name = cell('名称');
          final platformName = cell('平台');
          if (platformName.isEmpty) {
            throw FormatException('CSV 第 ${rowIndex + 1} 行的平台名称为空');
          }
          final assetType = cell('类型');
          if (!const {
            'points',
            'stored_value',
            'subscription',
            'other',
          }.contains(assetType)) {
            throw FormatException('CSV 第 ${rowIndex + 1} 行的条目类型无效');
          }
          final balance = double.tryParse(cell('余额'));
          if (balance == null ||
              !balance.isFinite ||
              (balance < 0 && assetType != 'stored_value')) {
            throw FormatException('CSV 第 ${rowIndex + 1} 行的余额无效');
          }
          // Signed balance is a typed fact, not a negative legacy recharge total.
          final legacyBalance = balance < 0 ? 0.0 : balance;
          final expiryText = optionalCell('到期日期');
          final expiry = expiryText.isEmpty
              ? null
              : DateTime.tryParse(expiryText);
          if (expiryText.isNotEmpty && expiry == null) {
            throw FormatException('CSV 第 ${rowIndex + 1} 行的到期日期无效');
          }
          final createdAtText = optionalCell('创建时间');
          final createdAt = createdAtText.isEmpty
              ? DateTime.now()
              : DateTime.tryParse(createdAtText);
          if (createdAt == null) {
            throw FormatException('CSV 第 ${rowIndex + 1} 行的创建时间无效');
          }
          final platformId = merchantIds[platformName] ??= await _db
              .insertMerchant(
                MerchantsCompanion.insert(
                  name: platformName,
                  category: 'custom',
                  userId: Value(userId),
                ),
              );
          final now = DateTime.now();
          final assetId = await _db.insertAsset(
            AssetBaseCompanion(
              userId: Value(userId),
              name: Value(name.isEmpty ? platformName : name),
              platformId: Value(platformId),
              assetType: Value(assetType),
              categoryId: Value(assetCategoryIdFromInput(cell('分类'))),
              cardNumber: Value(
                optionalCell('卡号').isEmpty ? null : optionalCell('卡号'),
              ),
              bindingPhone: Value(
                optionalCell('绑定手机').isEmpty ? null : optionalCell('绑定手机'),
              ),
              bindingEmail: Value(
                optionalCell('绑定邮箱').isEmpty ? null : optionalCell('绑定邮箱'),
              ),
              totalValue: Value(legacyBalance),
              remainingValue: Value(legacyBalance),
              valueUnit: Value(cell('单位').isEmpty ? '元' : cell('单位')),
              status: Value(
                optionalCell('状态').isEmpty ? 'active' : optionalCell('状态'),
              ),
              effectiveUntil: Value(expiry),
              remark: Value(
                optionalCell('备注').isEmpty ? null : optionalCell('备注'),
              ),
              createdAt: Value(createdAt),
              updatedAt: Value(now),
            ),
          );

          switch (assetType) {
            case 'points':
              final pointsUnit = cell('单位').isEmpty ? '积分' : cell('单位');
              final pointsId = await _db.insertPointsExtension(
                AssetPointsCompanion(
                  assetId: Value(assetId),
                  pointsUnit: Value(pointsUnit),
                  createdAt: Value(createdAt),
                  updatedAt: Value(now),
                ),
                userId: userId,
              );
              if (balance > 0) {
                await _db.insertPointsBatch(
                  PointsBatchCompanion(
                    assetPointsId: Value(pointsId),
                    source: const Value('CSV 导入'),
                    originalAmount: Value(balance),
                    remainingAmount: Value(balance),
                    expiresAt: Value(expiry),
                    createdAt: Value(createdAt),
                  ),
                  userId: userId,
                );
              }
              break;
            case 'stored_value':
              await _db.insertStoredValueExtension(
                AssetStoredValueCompanion(
                  assetId: Value(assetId),
                  totalRecharged: Value(legacyBalance),
                  createdAt: Value(createdAt),
                  updatedAt: Value(now),
                ),
                userId: userId,
              );
              break;
            case 'subscription':
              final cycleText = optionalCell('订阅周期');
              final cycle = cycleText.isEmpty ? 'monthly' : cycleText;
              if (SubscriptionBillingCycle.fromId(cycle) == null) {
                throw FormatException('CSV 第 ${rowIndex + 1} 行的订阅周期无效');
              }
              final priceText = optionalCell('订阅价格');
              final price = priceText.isEmpty
                  ? null
                  : double.tryParse(priceText);
              if (priceText.isNotEmpty &&
                  (price == null || !price.isFinite || price < 0)) {
                throw FormatException('CSV 第 ${rowIndex + 1} 行的订阅价格无效');
              }
              final nextRenewText = optionalCell('下次续费');
              final nextRenew = nextRenewText.isEmpty
                  ? null
                  : DateTime.tryParse(nextRenewText);
              if (nextRenewText.isNotEmpty && nextRenew == null) {
                throw FormatException('CSV 第 ${rowIndex + 1} 行的续费日期无效');
              }
              await _db.insertSubscriptionExtension(
                AssetSubscriptionCompanion(
                  assetId: Value(assetId),
                  billingCycle: Value(cycle),
                  currentPeriodEnd: Value(expiry),
                  originalPrice: Value(price),
                  actualPrice: Value(price),
                  renewPrice: Value(price),
                  autoRenew: Value(nextRenew != null),
                  nextRenewDate: Value(nextRenew),
                  createdAt: Value(createdAt),
                  updatedAt: Value(now),
                ),
                userId: userId,
              );
              break;
          }
          if (balance < 0) {
            await _db.insertItem(
              AssetItemsCompanion.insert(
                assetId: assetId,
                userId: userId,
                itemType: 'balance',
                name: 'CSV 导入余额',
                current: Value(balance),
                unit: Value(cell('单位').isEmpty ? '元' : cell('单位')),
                expiresAt: Value(expiry),
              ),
            );
          }
          // 金额列（可选）：把导出带回来的已知 CNY 实付落成一条可追溯的汇总流水。
          final paidText = optionalCell('实付金额').trim();
          if (paidText.isNotEmpty) {
            final yuan = double.tryParse(paidText);
            if (yuan == null || !yuan.isFinite || yuan < 0) {
              throw FormatException('CSV 第 ${rowIndex + 1} 行的实付金额无效');
            }
            final cents = (yuan * 100).round();
            if (cents > 0) {
              final currency = optionalCell('实付币种').trim();
              final resolved = currency.isEmpty ? 'CNY' : currency;
              if (!PaidCurrency.isSupported(resolved)) {
                throw FormatException('CSV 第 ${rowIndex + 1} 行的实付币种不支持');
              }
              final direction = optionalCell('现金方向').trim();
              if (direction.isNotEmpty && direction != 'out') {
                throw FormatException('CSV 第 ${rowIndex + 1} 行的现金方向无效');
              }
              // v20：外币需要折算额；旧文件没有折算列时留空，统计里单列「未折算」。
              int? baseCents;
              int? rateMicros;
              final baseText = optionalCell('折算人民币').trim();
              final rateText = optionalCell('汇率').trim();
              if (resolved == 'CNY') {
                baseCents = cents;
                rateMicros = AssetService.kFxRateOne;
              } else if (baseText.isNotEmpty || rateText.isNotEmpty) {
                final baseField = baseText.isEmpty
                    ? null
                    : (double.tryParse(baseText) != null
                          ? (double.parse(baseText) * 100).round()
                          : null);
                final rateField = rateText.isEmpty
                    ? null
                    : (double.tryParse(rateText) != null
                          ? (double.parse(rateText) * AssetService.kFxRateOne)
                                .round()
                          : null);
                if ((baseText.isNotEmpty && baseField == null) ||
                    (rateText.isNotEmpty && rateField == null)) {
                  throw FormatException('CSV 第 ${rowIndex + 1} 行的折算金额或汇率无效');
                }
                final money = AssetService._resolvePaidMoney(
                  currency: resolved,
                  paidAmountCents: cents,
                  baseCents: baseField,
                  rateMicros: rateField,
                );
                baseCents = money.baseCents;
                rateMicros = money.rateMicros;
              }
              await _db.insertTransaction(
                TransactionLedgerCompanion(
                  assetId: Value(assetId),
                  txType: const Value('purchase'),
                  txDirection: const Value('in'),
                  txAmount: const Value(0),
                  cashDirection: const Value('out'),
                  paidAmountCents: Value(cents),
                  paidCurrency: Value(resolved),
                  paidBaseCents: Value(baseCents),
                  fxRateMicros: Value(rateMicros),
                  remark: const Value('CSV 导入（实付金额列）'),
                ),
                userId: userId,
              );
            }
          }
          importedCount++;
        }
        await _db.customStatement(
          'INSERT INTO asset_transfer_receipts(operation_id,user_id,source_version,source_schema,source_digest,counts_json) VALUES(?,?,?,?,?,?)',
          [
            _newImportOperation(),
            userId,
            1,
            _db.schemaVersion,
            sourceDigest,
            jsonEncode({'asset_base': importedCount}),
          ],
        );
        await validateTransferLease(lease);
      }),
    );

    await validateTransferLease(lease);
    _checkTransferEpoch(lease);
    return importedCount;
  }

  /// v2 archives bind their evidence to the importing account instead of
  /// carrying the source account identifier across the transfer boundary.
  void _bindPortableReconciliationOwner(
    Map<String, dynamic> row,
    String owner,
  ) {
    try {
      final evidence =
          jsonDecode(row['evidence_json'] as String) as Map<String, dynamic>;
      if (evidence.containsKey('owner')) {
        throw const FormatException('迁移 v2 对账快照不得携带源账户标识');
      }
      evidence['owner'] = owner;
      row['evidence_json'] = canonicalReconciliationJson(evidence);
      final plan =
          jsonDecode(row['plan_json'] as String) as Map<String, dynamic>;
      plan['digest'] = sha256
          .convert(utf8.encode(row['evidence_json'] as String))
          .toString();
      row['plan_json'] = canonicalReconciliationJson(plan);
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('迁移 v2 对账记录结构无效');
    }
  }

  void _checkReconciliationArchiveBudget(Map<String, dynamic> row) {
    _checkImportBudget(
      row['evidence_json'] as String,
      json: true,
      byteLimit: _maxArchiveEvidenceBytes,
    );
    for (final field in ['plan_json', 'result_json']) {
      final raw = row[field] as String;
      if (raw.length > 1000000) {
        throw _TransferBudgetExceeded('对账记录 $field 超过文本预算');
      }
      _checkImportBudget(raw, json: true);
    }
  }

  Future<bool> _validateReconciliationArchive(
    Map<String, dynamic> row, {
    bool portable = false,
    bool inspectLegacyPayments = false,
  }) async {
    try {
      _checkReconciliationArchiveBudget(row);
      final evidence = verifyReconciliationArchive(
        operationId: row['operation_id'] as String,
        evidenceJson: row['evidence_json'] as String,
        planJson: row['plan_json'] as String,
        resultJson: row['result_json'] as String,
        portable: portable,
      );
      final nested = <String, List<Map<String, dynamic>>>{
        for (final t in _jsonTables) t: [],
      };
      for (final link in reconciliationSnapshotTables.entries) {
        nested[link.value] = (evidence[link.key] as List)
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
      }
      final sourceSchema = _evidenceSourceSchema(nested);
      for (final table in nested.entries) {
        for (final nestedRow in table.value) {
          _normalizeSourceRow(table.key, nestedRow, sourceSchema);
        }
      }
      var unportablePayment = false;
      if (inspectLegacyPayments) {
        for (final ledgerRow in nested['transaction_ledger']!) {
          if (_clearUnportablePayment(ledgerRow, archiveEvidence: true)) {
            unportablePayment = true;
          }
        }
      }
      await _validateJsonTables(nested, archiveEvidence: true);
      return unportablePayment;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('对账记录结构无效');
    }
  }

  /// Archive identifiers are snapshot-local, not references to live mutable rows.
  /// Allocate an independent namespace on transfer; never resolve deleted IDs
  /// against destination rows. operationId stays unchanged to prevent reuse.
  void _remapReconciliationArchive(Map<String, dynamic> row, String owner) {
    final evidence =
        jsonDecode(row['evidence_json'] as String) as Map<String, dynamic>;
    final plan = jsonDecode(row['plan_json'] as String) as Map<String, dynamic>;
    final result =
        jsonDecode(row['result_json'] as String) as Map<String, dynamic>;
    final maps = <String, Map<int, int>>{};
    for (final key in ['parent', 'items', 'extensions', 'batches', 'ledger']) {
      final entries = evidence[key] as List;
      maps[key] = {
        for (var i = 0; i < entries.length; i++) entries[i]['id'] as int: i + 1,
      };
    }
    final parentId = maps['parent']!;
    final items = maps['items']!;
    plan['assetId'] = parentId[plan['assetId']];
    for (final key in maps.keys) {
      for (final entry in evidence[key] as List) {
        entry['id'] = maps[key]![entry['id']];
        if (entry.containsKey('asset_id')) {
          entry['asset_id'] = parentId[entry['asset_id']];
        }
        if (entry['item_id'] != null) {
          entry['item_id'] = items[entry['item_id']];
        }
        if (entry.containsKey('asset_points_id')) {
          entry['asset_points_id'] =
              maps['extensions']![entry['asset_points_id']];
        }
      }
    }
    for (final changes in [plan['changes'], result['changes']]) {
      for (final change in changes as List) {
        change['itemId'] = items[change['itemId']];
      }
    }
    final expiry = evidence['expiry'] as Map;
    for (final key in ['items', 'batches']) {
      for (final entry in expiry[key] as List) {
        entry[0] = maps[key]![entry[0]];
      }
    }
    evidence['owner'] = owner;
    row['evidence_json'] = canonicalReconciliationJson(evidence);
    plan['digest'] = sha256
        .convert(utf8.encode(row['evidence_json'] as String))
        .toString();
    row['plan_json'] = canonicalReconciliationJson(plan);
    row['result_json'] = canonicalReconciliationJson(result);
    _checkReconciliationArchiveBudget(row);
    _checkImportBudget(
      jsonEncode(row),
      json: true,
      byteLimit: _maxArchiveWireBytes,
    );
  }

  // ===== 数据验证 =====
}
