import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'support/authenticated_fixture.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/session_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'stale user sessions are cleared when the account no longer exists',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.test(NativeDatabase.memory());
      addTearDown(db.close);
      final session = SessionManager(db);
      await session.saveFixtureSession(db, 'deleted-user');
      await db.customStatement('DELETE FROM users WHERE id = ?', [
        'deleted-user',
      ]);

      expect(await session.getCurrentUser(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('current_user_id'), isNull);
    },
  );
}
