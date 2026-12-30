import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'pro_store.dart';

/// 是否为商店构建。默认 false = 开源/自编译构建，功能全部解锁。
/// 商店包用 `--dart-define=OMNIPASS_STORE=true` 构建。
const bool kStoreBuild = bool.fromEnvironment('OMNIPASS_STORE');

/// Pro 解锁状态的唯一判定入口。
///
/// 规则：
/// - 开源构建（[kStoreBuild] 为 false）恒为全功能，任何限制都不生效；
/// - 商店构建读取本地已购标记，未购买时受 [maxFreeSpaces] 等限制；
/// - 状态存在设备级 prefs 里（不按空间命名空间），切库不丢。
class ProEntitlement {
  ProEntitlement({
    bool? storeBuild,
    bool purchased = false,
    Future<SharedPreferences> Function()? prefsLoader,
    ProStore? store,
  }) : _storeBuild = storeBuild ?? kStoreBuild,
       _purchased = purchased,
       _prefsLoader = prefsLoader ?? SharedPreferences.getInstance,
       _store = store ?? const UnavailableProStore();

  /// 免费版可用空间（账户库）数量。
  static const int maxFreeSpaces = 1;

  static const String prefsKey = 'omnipass.pro_lifetime';

  final bool _storeBuild;
  final Future<SharedPreferences> Function() _prefsLoader;
  final ProStore _store;
  bool _purchased;

  /// 当前构建是否有可用购买通道（无通道时 UI 不展示购买入口）。
  bool get canPurchase => _storeBuild && _store.isAvailable;
  int _revision = 0;
  bool _disposed = false;
  final _changes = ValueNotifier<int>(0);

  VoidCallback addStatusListener(VoidCallback listener) {
    _changes.addListener(listener);
    return () => _changes.removeListener(listener);
  }

  void dispose() {
    _disposed = true;
    _changes.dispose();
  }

  void _updatePurchased(bool value) {
    if (_disposed || _purchased == value) return;
    _purchased = value;
    _changes.value++;
  }

  bool get isStoreBuild => _storeBuild;

  /// 是否已解锁全部功能。
  bool get isPro => !_storeBuild || _purchased;

  /// 免费版是否还能再建一个空间。[existingSpaces] 为当前已有空间数。
  bool canCreateSpace(int existingSpaces) =>
      isPro || existingSpaces < maxFreeSpaces;

  /// 读取本地已购标记。失败时保持未购买（失败关闭，不白送 Pro）。
  Future<void> load() async {
    if (!_storeBuild || _disposed) return;
    final revision = _revision;
    var purchased = false;
    try {
      final prefs = await _prefsLoader();
      purchased = prefs.getBool(prefsKey) ?? false;
    } catch (_) {
      // 读取失败保持关闭。
    }
    if (revision == _revision) _updatePurchased(purchased);
  }

  /// 通过已接入的购买通道发起购买；没有通道时返回 unavailable，不伪造成功。
  Future<ProPurchaseOutcome> purchase() async {
    if (!_storeBuild) return ProPurchaseOutcome.unavailable;
    if (!_store.isAvailable) return ProPurchaseOutcome.unavailable;
    final outcome = await _store.purchase();
    if (outcome == ProPurchaseOutcome.purchased) {
      await setPurchased(true);
    }
    return outcome;
  }

  /// 恢复已购；只有商店确认有效时才落本地标记。
  Future<bool> restorePurchase() async {
    if (!_storeBuild || !_store.isAvailable) return false;
    final restored = await _store.restore();
    if (restored) await setPurchased(true);
    return restored;
  }

  /// 购买/恢复成功后写入本地标记（后续接 StoreKit 离线验签结果）。
  Future<void> setPurchased(bool value) async {
    if (!_storeBuild || _disposed) return;
    final revision = ++_revision;
    _updatePurchased(value);
    try {
      final prefs = await _prefsLoader();
      if (revision != _revision) return;
      if (value) {
        await prefs.setBool(prefsKey, true);
      } else {
        await prefs.remove(prefsKey);
      }
    } catch (_) {
      // 本地写失败不影响本次会话的解锁状态，下次启动按未购买处理。
    }
  }
}
