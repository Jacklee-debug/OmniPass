import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// 重现条目行各列高度（最小复刻：SizedBox(56) + InputDecorator 组合）。
void main() {
  testWidgets('框高诊断', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          Expanded(
            child: SizedBox(
              height: 56,
              child: TextFormField(
                decoration: const InputDecoration(
                  labelText: '',
                  hintText: '初始总量',
                  isDense: true,
                  suffix: Text('元', style: TextStyle(fontSize: 13)),
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(10))),
                ),
              ),
            ),
          ),
          Expanded(
            child: SizedBox(
              height: 56,
              child: TextFormField(
                decoration: const InputDecoration(
                  labelText: '',
                  hintText: '当前剩余',
                  isDense: true,
                  suffix: Text('元', style: TextStyle(fontSize: 13)),
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(10))),
                ),
              ),
            ),
          ),
        ]),
      ),
    ));
    await tester.pumpAndSettle();
    final fields = find.byType(TextFormField);
    for (var i = 0; i < fields.evaluate().length; i++) {
      final size = tester.getSize(fields.at(i));
      // ignore: avoid_print
      print('列${i + 1} 高度: ${size.height}');
    }
  });
}
