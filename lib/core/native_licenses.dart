import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The sqlite3 native asset is not represented in Flutter's Dart notices.
Stream<LicenseEntry> nativeLicenses() async* {
  final text = await rootBundle.loadString(
    'assets/licenses/SQLite3MultipleCiphers-LICENSE.txt',
  );
  yield LicenseEntryWithLineBreaks(const ['SQLite3 Multiple Ciphers'], text);
}
