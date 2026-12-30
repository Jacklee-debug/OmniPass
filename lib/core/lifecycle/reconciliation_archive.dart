import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'reconciliation_expiry.dart';

const reconciliationSnapshotTables = {
  'parent': 'asset_base',
  'items': 'asset_items',
  'extensions': 'asset_points',
  'batches': 'points_batch',
  'ledger': 'transaction_ledger',
};

Map<String, Map<int, Map>> _indexSnapshot(Map<String, dynamic> evidence) {
  final snapshot = <String, Map<int, Map>>{};
  for (final table in reconciliationSnapshotTables.entries) {
    final rows = evidence[table.key];
    if (rows is! List) throw const FormatException('对账记录结构无效');
    final indexed = <int, Map>{};
    for (final row in rows) {
      if (row is! Map) throw const FormatException('对账记录结构无效');
      final id = row['id'];
      if (id is! int || id <= 0 || indexed.containsKey(id)) {
        throw FormatException('${table.value}.id 无效或重复');
      }
      indexed[id] = row;
    }
    snapshot[table.key] = indexed;
  }
  return snapshot;
}

void _verifySnapshotLinks(Map<String, Map<int, Map>> snapshot, int parentId) {
  void requireLink(String field) {
    throw FormatException('$field 引用了快照之外的记录');
  }

  if (snapshot['extensions']!.length > 1) {
    throw const FormatException('asset_points 重复积分扩展');
  }
  for (final section in ['items', 'extensions', 'ledger']) {
    for (final row in snapshot[section]!.values) {
      final id = row['asset_id'];
      if (id is! int || id != parentId) {
        requireLink('${reconciliationSnapshotTables[section]}.asset_id');
      }
    }
  }
  for (final row in snapshot['batches']!.values) {
    final id = row['asset_points_id'];
    if (id is! int || !snapshot['extensions']!.containsKey(id)) {
      requireLink('points_batch.asset_points_id');
    }
  }
  for (final row in snapshot['ledger']!.values) {
    final id = row['item_id'];
    if (!row.containsKey('item_id') ||
        (id != null && (id is! int || !snapshot['items']!.containsKey(id)))) {
      requireLink('transaction_ledger.item_id');
    }
  }
}

Map<int, Map> verifyReconciliationSnapshot(
  Map<String, dynamic> evidence,
  Object? parentId,
) {
  final snapshot = _indexSnapshot(evidence);
  final parents = snapshot['parent']!;
  if (parents.length != 1 ||
      parentId is! int ||
      parents[parentId]?['asset_type'] != 'points') {
    throw const FormatException('对账权益无效');
  }
  _verifySnapshotLinks(snapshot, parentId);
  return snapshot['items']!;
}

String canonicalReconciliationJson(Object? value) {
  Object? sorted(Object? v) {
    if (v is Map) {
      final keys = v.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: sorted(v[key])};
    }
    if (v is List) return v.map(sorted).toList();
    return v;
  }

  return jsonEncode(sorted(value));
}

/// Check the archive shared by encrypted backups and JSON exchange. Wire
/// budgets and supported table representations belong to the exchange layer.
Map<String, dynamic> verifyReconciliationArchive({
  required String operationId,
  required String evidenceJson,
  required String planJson,
  required String resultJson,
  bool portable = false,
  String? expectedOwner,
}) {
  const invalidSnapshot = FormatException('对账快照或摘要无效');
  const invalidStructure = FormatException('对账记录结构无效');
  bool hasKeys(Map data, Set<String> keys) =>
      data.length == keys.length && keys.every(data.containsKey);

  if (operationId.trim().isEmpty || operationId.length > 200) {
    throw const FormatException('无效对账 operationId');
  }
  final evidence = jsonDecode(evidenceJson);
  final plan = jsonDecode(planJson);
  final result = jsonDecode(resultJson);
  if (evidence is! Map<String, dynamic> || plan is! Map || result is! Map) {
    throw invalidStructure;
  }

  final owner = evidence['owner'];
  if (!hasKeys(evidence, {
        'schemaVersion',
        if (!portable) 'owner',
        ...reconciliationSnapshotTables.keys,
        'expiry',
      }) ||
      evidence['schemaVersion'] != 14 ||
      (!portable && (owner is! String || owner.isEmpty)) ||
      (expectedOwner != null && owner != expectedOwner) ||
      !hasKeys(plan, {'assetId', 'digest', 'changes'}) ||
      !hasKeys(result, {'status', 'changes'}) ||
      result['status'] != 'applied' ||
      plan['digest'] !=
          sha256
              .convert(utf8.encode(canonicalReconciliationJson(evidence)))
              .toString()) {
    throw invalidSnapshot;
  }

  final items = verifyReconciliationSnapshot(evidence, plan['assetId']);
  final changes = plan['changes'];
  if (changes is! List ||
      changes.isEmpty ||
      canonicalReconciliationJson(changes) !=
          canonicalReconciliationJson(result['changes'])) {
    throw const FormatException('对账结果无效');
  }
  final seen = <int>{};
  for (final change in changes) {
    if (change is! Map ||
        !hasKeys(change, {
          'itemId',
          'current',
          'confirmBaseline',
          'baseline',
        })) {
      throw const FormatException('对账计划无效');
    }
    final item = change['itemId'];
    final current = change['current'];
    final confirmBaseline = change['confirmBaseline'];
    final baseline = change['baseline'];
    if (item is! int ||
        !seen.add(item) ||
        items[item]?['item_type'] != 'points' ||
        current is! num ||
        !current.isFinite ||
        current < 0 ||
        confirmBaseline is! bool ||
        (!confirmBaseline && baseline != null) ||
        (baseline != null &&
            (baseline is! num || !baseline.isFinite || baseline < 0))) {
      throw const FormatException('对账计划无效');
    }
  }
  verifyReconciliationExpiry(evidence);
  return evidence;
}
