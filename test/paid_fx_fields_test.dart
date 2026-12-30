// 外币折算控件的换算：真机点出来的 bug——199 USD 按 7.25 曾显示 0.0014 元。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/features/asset/presentation/paid_fx_fields.dart';

void main() {
  test('199 美元按 7.25 折算 = 1442.75 元（不是 0.0014）', () {
    final base = fxBaseYuanFromRate(19900, 7.25);
    expect(base, closeTo(1442.75, 0.001));
  });

  test('折算额反算汇率与正算互逆', () {
    const cents = 19900;
    final base = fxBaseYuanFromRate(cents, 7.25);
    final rate = fxRateFromBaseYuan(cents, base);
    expect(rate, closeTo(7.25, 0.0001));
  });

  test('港币 4500 分按 0.92 = 41.40 元', () {
    expect(fxBaseYuanFromRate(4500, 0.92), closeTo(41.40, 0.001));
  });

  testWidgets('输入汇率后折算框自动填正确金额', (tester) async {
    final rateCtrl = TextEditingController();
    final baseCtrl = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PaidFxFields(
            currency: 'USD',
            amountCents: () => 19900,
            rateController: rateCtrl,
            baseController: baseCtrl,
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '7.25');
    await tester.pump();
    expect(baseCtrl.text, '1442.75');

    await tester.enterText(find.byType(TextField).last, '1500');
    await tester.pump();
    expect(rateCtrl.text, isNot('7.25'));
    expect(double.parse(rateCtrl.text), closeTo(7.5377, 0.001),
        reason: '1500 元 / 199 美元 = 7.5377');
  });
}
