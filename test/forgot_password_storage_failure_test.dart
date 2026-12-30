import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/app/providers.dart';
import 'package:omnipass/core/security/recovery_code_service.dart';
import 'package:omnipass/core/security/secure_storage_service.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/features/auth/presentation/forgot_password_page.dart';
import 'package:omnipass/services/auth_service.dart';

class _Storage implements SecureStorageBackend {
  final values = <String, String>{};
  bool failRead = false;
  Completer<String?>? delayedRead;
  @override
  Future<String?> read(String key) async {
    if (failRead) throw StateError('test storage unavailable');
    if (delayedRead != null) return delayedRead!.future;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<void> deleteAll() async => values.clear();
}

void main() {
  late AppDatabase db;
  late _Storage storage;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    storage = _Storage();
    SecureStorageService.setBackendForTesting(storage);
    db = AppDatabase.test(NativeDatabase.memory());
    await AuthService(db).register(
      username: 'alice',
      email: 'alice@example.test',
      password: 'test-password',
    );
    await RecoveryCodeService.save('alice', 'ABCD-EFGH-JKLM');
  });
  tearDown(() async {
    SecureStorageService.resetBackendForTesting();
    await db.close();
  });

  Future<void> openRecovery(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: ForgotPasswordPage()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).at(0), 'alice');
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'alice@example.test',
    );
    await tester.tap(find.widgetWithText(ElevatedButton, '核对本地信息'));
    await tester.pumpAndSettle();
    expect(find.text('请输入账户恢复码'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'ABCD-EFGH-JKLM');
  }

  testWidgets(
    'storage failure stays in recovery verification and offers retry',
    (tester) async {
      await openRecovery(tester);
      storage.failRead = true;
      await tester.tap(find.widgetWithText(ElevatedButton, '验证恢复码'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('恢复码验证暂不可用，请稍后重试'), findsOneWidget);
      expect(find.text('请输入新密码'), findsNothing);
      storage.failRead = false;
      await tester.tap(find.widgetWithText(ElevatedButton, '验证恢复码'));
      await tester.pumpAndSettle();
      expect(find.text('请输入新密码'), findsOneWidget);
    },
  );

  testWidgets('leaving recovery page while storage awaits is safe', (
    tester,
  ) async {
    await openRecovery(tester);
    final savedHash = storage.values['recovery_code_hash:alice'];
    storage.delayedRead = Completer<String?>();
    await tester.tap(find.widgetWithText(ElevatedButton, '验证恢复码'));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    storage.delayedRead!.complete(savedHash);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
