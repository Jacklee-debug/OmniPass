/// 购买通道接口：把「怎么付钱」与「解锁状态」分开。
///
/// 现在没有任何商店对接（应用宝先发免费版，iOS 需要开发者账号），
/// 所以默认实现是 [UnavailableProStore]——它只会返回 unavailable，
/// 不会伪造购买成功。等 StoreKit 2 / 支付渠道就绪时，实现这个接口即可，
/// 上层 UI 和 [ProEntitlement] 不用改。
library;

/// 一次购买尝试的结果。
enum ProPurchaseOutcome {
  /// 购买成功，权益已写入本地。
  purchased,

  /// 用户在系统支付面板里取消。
  cancelled,

  /// 交易已发起但未完成（如等待家长批准、银行处理中）。
  pending,

  /// 当前构建没有可用的购买通道。
  unavailable,

  /// 失败（网络、商店错误、校验不通过等）。
  failed,
}

abstract class ProStore {
  /// 当前构建/平台/地区是否存在可用购买通道。
  bool get isAvailable;

  /// 发起购买。实现方负责验签，成功后返回 [ProPurchaseOutcome.purchased]。
  Future<ProPurchaseOutcome> purchase();

  /// 恢复已购（换机、重装后）。true 表示确实恢复到了有效权益。
  Future<bool> restore();
}

/// 没有购买通道时的实现：明确返回 unavailable，绝不假装成功。
class UnavailableProStore implements ProStore {
  const UnavailableProStore();

  @override
  bool get isAvailable => false;

  @override
  Future<ProPurchaseOutcome> purchase() async => ProPurchaseOutcome.unavailable;

  @override
  Future<bool> restore() async => false;
}
