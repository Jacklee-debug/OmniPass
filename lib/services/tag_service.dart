import 'package:drift/drift.dart' show Value;

import '../database/app_database.dart';
import 'asset_service.dart' show CurrentUserIdResolver;

/// 标签服务：标签管理与权益打标（按当前账户隔离）。
class TagService {
  TagService(this._db, {required CurrentUserIdResolver currentUserId})
    : _currentUserId = currentUserId;

  final AppDatabase _db;
  final CurrentUserIdResolver _currentUserId;

  Future<String> _requireCurrentUserId() async {
    final userId = await _currentUserId();
    if (userId == null || userId.isEmpty) {
      throw Exception('用户未登录');
    }
    return userId;
  }

  /// 当前账户的全部标签。
  Future<List<TagData>> listTags() async =>
      _db.getAllTags(userId: await _requireCurrentUserId());

  /// 新建标签（名称去重按原样保存，颜色默认蓝）。
  Future<int> createTag(String name, {String color = '#4A90D9'}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw Exception('标签名不能为空');
    final userId = await _requireCurrentUserId();
    return _db.insertTag(
      TagCompanion.insert(name: trimmed, color: Value(color), userId: userId),
      userId: userId,
    );
  }

  /// 删除标签（连带解除所有权益关联）。
  Future<void> deleteTag(int tagId) async =>
      _db.deleteTag(tagId, userId: await _requireCurrentUserId());

  /// 权益当前的标签。
  Future<List<TagData>> getTagsForAsset(int assetId) async =>
      _db.getTagsForAsset(assetId, userId: await _requireCurrentUserId());

  /// 打标（幂等：已关联不重复插入）。
  Future<void> assignTag(int assetId, int tagId) async {
    final userId = await _requireCurrentUserId();
    final existing = await _db.getTagsForAsset(assetId, userId: userId);
    if (existing.any((t) => t.id == tagId)) return;
    await _db.assignTag(assetId, tagId, userId: userId);
  }

  /// 取消打标。
  Future<void> removeTag(int assetId, int tagId) async =>
      _db.removeTag(assetId, tagId, userId: await _requireCurrentUserId());
}
