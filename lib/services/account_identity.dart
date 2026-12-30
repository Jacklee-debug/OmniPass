import '../database/app_database.dart' show User;

extension AccountIdentity on User {
  String get accountLabel {
    final name = displayName?.trim() ?? '';
    return name.isEmpty ? username : name;
  }
}
