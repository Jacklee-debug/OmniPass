// 开源许可入口：关于页可见、可点开、文案说明 MIT 与第三方组件。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omnipass/core/native_licenses.dart';
import 'package:omnipass/features/settings/presentation/about_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('原生加密库授权随应用保留', () async {
    final license = await nativeLicenses().single;
    expect(license.packages, ['SQLite3 Multiple Ciphers']);
    final text = license.paragraphs.map((p) => p.text).join(' ');
    expect(text, contains('MIT License'));
    expect(text, contains('Ulrich Telle'));
  });

  testWidgets('关于页有「开源许可」入口，点开是许可证页', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: AboutPage()));
    await tester.pumpAndSettle();

    final entry = find.text('开源许可');
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    expect(entry, findsOneWidget);
    expect(find.textContaining('MIT 许可'), findsOneWidget);

    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(LicensePage), findsOneWidget);
  });
}
