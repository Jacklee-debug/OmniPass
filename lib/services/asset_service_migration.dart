part of 'asset_service.dart';

/// 一次旧数据类型改判的记录（便于测试与日志）。
class LegacyAssetTypeChange {
  const LegacyAssetTypeChange({
    required this.assetId,
    required this.from,
    required this.to,
  });

  final int assetId;
  final String from;
  final String to;
}

/// C-1 延伸：按当前账号的条目证据改判旧的兜底类型。已改判的权益在
/// 下次检查时自然跳过，同一账号恢复旧数据后仍可检查新出现的记录。
extension AssetServiceLegacyAssetTypes on AssetService {
  Future<List<LegacyAssetTypeChange>> reclassifyLegacyAssetTypes({
    bool dryRun = false,
  }) {
    Future<List<LegacyAssetTypeChange>> reclassify(String userId) async {
      final epoch = SessionNotificationAction.commitEpoch;
      final generation = epoch.value;
      final assets = await _db.getAllAssets(userId: userId);
      final changes = <LegacyAssetTypeChange>[];

      for (final asset in assets) {
        if (asset.assetType != AssetTypes.points &&
            asset.assetType != AssetTypes.other) {
          continue;
        }
        if (asset.assetType == AssetTypes.points &&
            (asset.totalValue != 0 ||
                asset.usedValue != 0 ||
                asset.remainingValue != 0)) {
          continue;
        }
        final items = await _db.getItemsByAsset(asset.id, userId: userId);
        final types = items
            .map((item) => item.itemType == 'miles' ? 'mileage' : item.itemType)
            .toSet();
        // Credit and its associated debt can belong to the same card.
        // Other mixed quantities are insufficient evidence to rewrite a type.
        final String derived;
        if (types.contains('credit') &&
            types.every((type) => type == 'credit' || type == 'debt')) {
          derived = AssetTypes.credit;
        } else if (types.length == 1 &&
            (types.single == 'mileage' || types.single == 'debt')) {
          derived = types.single;
        } else {
          continue;
        }
        changes.add(
          LegacyAssetTypeChange(
            assetId: asset.id,
            from: asset.assetType,
            to: derived,
          ),
        );
        if (dryRun) continue;
        await _db.updateAsset(
          AssetBaseCompanion(
            id: Value(asset.id),
            assetType: Value(derived),
            updatedAt: Value(DateTime.now()),
          ),
          userId: userId,
        );
      }
      if (epoch.value != generation ||
          await _currentUserId() != userId ||
          epoch.value != generation) {
        throw const ExpiredBusinessIntent();
      }
      return changes;
    }

    return dryRun
        ? _readForCurrentSession(
            (userId) => _db.transaction(() => reclassify(userId)),
          )
        : _mutate(reclassify);
  }
}
