import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/features/asset/presentation/add_asset_page.dart';

/// 保存前的日期顺序约束：到期不能早于开始（同一天允许）。
void main() {
  test('到期早于开始 → 拦下', () {
    expect(
      isExpiryBeforeStart(
        permanent: false,
        start: DateTime(2026, 11, 4),
        expiry: DateTime(2026, 11, 3),
      ),
      isTrue,
    );
  });

  test('同一天 / 晚于开始 → 放行', () {
    expect(
      isExpiryBeforeStart(
        permanent: false,
        start: DateTime(2026, 11, 4),
        expiry: DateTime(2026, 11, 4),
      ),
      isFalse,
    );
    expect(
      isExpiryBeforeStart(
        permanent: false,
        start: DateTime(2026, 11, 4),
        expiry: DateTime(2027, 1, 1),
      ),
      isFalse,
    );
  });

  test('永久有效或未填写 → 不校验', () {
    expect(
      isExpiryBeforeStart(
        permanent: true,
        start: DateTime(2026, 11, 4),
        expiry: DateTime(2020, 1, 1),
      ),
      isFalse,
    );
    expect(
      isExpiryBeforeStart(
        permanent: false,
        start: DateTime(2026, 11, 4),
        expiry: null,
      ),
      isFalse,
    );
  });

  test('只比较日期，忽略同一天的时间差', () {
    expect(
      isExpiryBeforeStart(
        permanent: false,
        start: DateTime(2026, 11, 4, 23, 59),
        expiry: DateTime(2026, 11, 4, 0, 1),
      ),
      isFalse,
    );
  });
}
