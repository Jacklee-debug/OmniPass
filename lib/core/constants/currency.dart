/// 支持的实付币种（只做记账分组，不做汇率换算）。
///
/// 契约：金额只记录用户真实支付的货币，不折算成人民币；
/// 统计按币种分别汇总，跨币种不合并成一个「总花费」。
abstract final class PaidCurrency {
  static const cny = 'CNY';
  static const hkd = 'HKD';
  static const usd = 'USD';
  static const eur = 'EUR';
  static const jpy = 'JPY';

  static const List<String> all = [cny, hkd, usd, eur, jpy];

  static const Map<String, String> labels = {
    cny: '人民币 CNY',
    hkd: '港币 HKD',
    usd: '美元 USD',
    eur: '欧元 EUR',
    jpy: '日元 JPY',
  };

  static bool isSupported(String? currency) =>
      currency != null && all.contains(currency);

  static String label(String? currency) =>
      labels[currency] ?? (currency ?? '未标注');
}
