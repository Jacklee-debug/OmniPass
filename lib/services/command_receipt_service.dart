import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../database/app_database.dart';

/// 同一 `operationId` 携带了不同 payload（或不同 commandType）。
///
/// 契约：同 ID 同 payload 返回原结果；同 ID 异 payload 拒绝，不得覆盖。
class CommandConflictException implements Exception {
  CommandConflictException(this.operationId, {this.reason = ''});

  final String operationId;
  final String reason;

  @override
  String toString() =>
      '操作 $operationId 已用于另一条命令${reason.isEmpty ? '' : '（$reason）'}，本次请求被拒绝';
}

/// 命令回执：把「业务写入」与「回执写入」绑在调用方同一事务里。
///
/// 使用约束：
/// - 必须在 `AppDatabase.transaction` 内调用（业务与回执同事务）；
/// - `operationId` 由命令构造层生成一次，UI 重试沿用同一个；
/// - 回执只信任持久层：同 ID 但 payload 不同时拒绝，不覆盖原结果。
class CommandReceiptService {
  CommandReceiptService(this._db);

  final AppDatabase _db;

  /// 无 `operationId` 时直接执行，保持旧调用路径不变。
  Future<T> runOrWrite<T>({
    required String userId,
    required String? operationId,
    required String commandType,
    required Map<String, Object?> payload,
    required Future<T> Function() action,
    required String Function(T value) encode,
    required T Function(String resultJson) decode,
  }) {
    if (operationId == null) return action();
    return run(
      userId: userId,
      operationId: operationId,
      commandType: commandType,
      payload: payload,
      action: action,
      encode: encode,
      decode: decode,
    );
  }

  Future<T> run<T>({
    required String userId,
    required String operationId,
    required String commandType,
    required Map<String, Object?> payload,
    required Future<T> Function() action,
    required String Function(T value) encode,
    required T Function(String resultJson) decode,
  }) async {
    _validateOperationId(operationId);
    final hash = hashPayload(payload);

    final existing = await findReceipt(userId, operationId);
    if (existing != null) {
      return _replay(existing, commandType, hash, decode);
    }

    final result = await action();
    try {
      await _db
          .into(_db.commandReceipt)
          .insert(
            CommandReceiptCompanion.insert(
              userId: userId,
              operationId: operationId,
              commandType: commandType,
              payloadHash: hash,
              resultJson: Value(encode(result)),
            ),
          );
    } on Exception {
      // 并发：另一个事务先写入同一 (user_id, operation_id)。
      // 收敛规则与顺序执行一致——同 payload 返回原结果，异 payload 拒绝。
      final raced = await findReceipt(userId, operationId);
      if (raced == null) rethrow;
      return _replay(raced, commandType, hash, decode);
    }
    return result;
  }

  Future<CommandReceiptData?> findReceipt(String userId, String operationId) {
    return (_db.select(_db.commandReceipt)..where(
          (r) => r.userId.equals(userId) & r.operationId.equals(operationId),
        ))
        .getSingleOrNull();
  }

  T _replay<T>(
    CommandReceiptData receipt,
    String commandType,
    String payloadHash,
    T Function(String resultJson) decode,
  ) {
    if (receipt.commandType != commandType) {
      throw CommandConflictException(receipt.operationId, reason: '命令类型不一致');
    }
    if (receipt.payloadHash != payloadHash) {
      throw CommandConflictException(receipt.operationId, reason: 'payload 不一致');
    }
    final json = receipt.resultJson;
    if (json == null) {
      throw StateError('回执 ${receipt.operationId} 缺少结果，无法安全重放');
    }
    return decode(json);
  }

  static void _validateOperationId(String operationId) {
    if (operationId.isEmpty || operationId.length > 128) {
      throw ArgumentError('operationId 必须为 1..128 字符');
    }
  }

  /// 规范 payload 的 SHA-256。
  ///
  /// 键排序 + 固定数字/布尔/字符串编码，避免 Map 迭代顺序或 JSON 序列化差异
  /// 造成「同一命令算出不同摘要」。
  static String hashPayload(Map<String, Object?> payload) {
    return sha256.convert(utf8.encode(canonicalJson(payload))).toString();
  }

  static String canonicalJson(Object? value) {
    if (value == null) return 'null';
    if (value is bool) return value ? 'true' : 'false';
    if (value is int) return '$value';
    if (value is double) {
      if (!value.isFinite) throw ArgumentError('payload 不能包含非有限数字');
      // 整数值的 double 归一成整数形态，避免 1.0 与 1 摘要不同。
      if (value == value.truncateToDouble() && value.abs() < 1e15) {
        return '${value.toInt()}';
      }
      return value.toString();
    }
    if (value is String) return jsonEncode(value);
    if (value is DateTime) return jsonEncode(value.toUtc().toIso8601String());
    if (value is List) {
      return '[${value.map(canonicalJson).join(',')}]';
    }
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      final parts = keys.map((k) {
        final raw = value.containsKey(k)
            ? value[k]
            : value[value.keys.firstWhere((e) => e.toString() == k)];
        return '${jsonEncode(k)}:${canonicalJson(raw)}';
      });
      return '{${parts.join(',')}}';
    }
    throw ArgumentError('payload 只能包含 JSON 标量、List、Map');
  }
}
