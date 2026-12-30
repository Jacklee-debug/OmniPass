import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/session_manager.dart';

/// Fixture data is not authentication. Insert an isolated memory/scratch account
/// if absent, then exercise the production credential-checked commit. Never use
/// this in cold-start/credential rejection probes or against platform stores.
extension AuthenticatedFixture on SessionManager {
  Future<bool> saveFixtureSession(AppDatabase db, String id) async {
    const password = 'fixture-password';
    final existing = await authService.getUserById(id);
    if (existing == null) {
      await db
          .into(db.users)
          .insert(
            UsersCompanion.insert(
              id: id,
              username: 'fixture-$id',
              email: '$id@example.test',
              passwordHash: authService.hashPassword(password),
            ),
          );
    }
    return saveUserSession(id, password: password);
  }
}
