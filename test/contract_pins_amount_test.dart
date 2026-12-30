// 契约 4.x（金额输入）专项钉扎：三态、格式边界、上限。
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/money/amount_input.dart';

void main() {
  group('4.1 三态', () {
    test('空白 = empty，不等于 0', () {
      expect(AmountInput.parse('').status, AmountStatus.empty);
      expect(AmountInput.parse('   ').status, AmountStatus.empty);
      expect(AmountInput.parse('').cents, isNull);
    });

    test('格式错 = invalid，携带可直接展示的原因', () {
      final r = AmountInput.parse('abc');
      expect(r.status, AmountStatus.invalid);
      expect(r.cents, isNull, reason: 'invalid 不能冒充 0');
      expect(r.error, isNotNull);
    });

    test('有效 = valid，携带整数分', () {
      final r = AmountInput.parse('12.34');
      expect(r.status, AmountStatus.valid);
      expect(r.cents, 1234);
    });
  });

  group('4.2 invalid 必须报错而不是被当成清空', () {
    for (final bad in ['abc', '1.2.3', '--1', '1,5']) {
      test('「$bad」不返回 empty', () {
        final r = AmountInput.parse(bad);
        expect(r.isEmpty, isFalse, reason: '不能被当作“未填”');
        expect(r.isInvalid, isTrue);
      });
    }
  });

  group('4.3 只接受普通十进制，整数或最多两位小数', () {
    test('整数与一位/两位小数', () {
      expect(AmountInput.parse('12').cents, 1200);
      expect(AmountInput.parse('12.3').cents, 1230);
      expect(AmountInput.parse('12.34').cents, 1234);
      expect(AmountInput.parse('007').cents, 700);
    });

    test('三位小数与残缺格式被拒，不静默补齐', () {
      for (final bad in ['1.234', '1.', '.5', '1.']) {
        expect(AmountInput.parse(bad).isInvalid, isTrue, reason: bad);
      }
    });
  });

  group('4.4 拒绝科学计数法 / 千分位 / 货币符号', () {
    test('科学计数法', () {
      expect(AmountInput.parse('1e3').isInvalid, isTrue);
      expect(AmountInput.parse('1E3').isInvalid, isTrue);
    });

    test('千分位不盲删', () {
      final r = AmountInput.parse('1,234.56');
      expect(r.isInvalid, isTrue);
      expect(r.error, contains('千分位'));
    });

    test('货币符号', () {
      for (final bad in ['¥12', '\$12', '€12', '£12', '￥12']) {
        expect(AmountInput.parse(bad).isInvalid, isTrue, reason: bad);
      }
    });
  });

  group('4.5 超精度必须报错，不静默舍入成 0', () {
    test('0.004 被拒', () {
      final r = AmountInput.parse('0.004');
      expect(r.isInvalid, isTrue);
      expect(r.cents, isNull);
    });
  });

  group('4.6 / 4.7 零与空是两件事', () {
    test('0 与 0.00 合法，等于确认零金额', () {
      expect(AmountInput.parse('0').cents, 0);
      expect(AmountInput.parse('0.00').cents, 0);
      expect(AmountInput.parse('0.0').cents, 0);
    });

    test('空 ≠ 0', () {
      expect(AmountInput.parse('').status, AmountStatus.empty);
      expect(AmountInput.parse('0').status, AmountStatus.valid);
    });
  });

  group('4.8 单笔上限 1,000,000,000 元', () {
    test('边界值合法，超出被拒', () {
      expect(AmountInput.parse('1000000000').cents, kAmountMaxCents);
      expect(AmountInput.parse('1000000000.00').cents, kAmountMaxCents);
      expect(AmountInput.parse('1000000000.01').isInvalid, isTrue);
      expect(AmountInput.parse('9999999999').isInvalid, isTrue);
    });
  });

  group('4.9 币种不默认填充', () {
    test('解析结果不含币种，空金额时调用方必须传 null', () {
      // 解析器只产出“分”，币种由调用方按契约 3.8 决定：
      // 金额为空 → 币种必须为空；0 → CNY。这里只钉住“不产出币种”。
      final r = AmountInput.parse('10');
      expect(r.cents, 1000);
      expect(r.error, isNull);
    });
  });

  group('4.11 全角数字暂不支持', () {
    test('全角数字被拒', () {
      expect(AmountInput.parse('１２').isInvalid, isTrue);
      expect(AmountInput.parse('１２．３４').isInvalid, isTrue);
    });
  });
}
