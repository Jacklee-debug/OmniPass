import 'dart:io';

/// Isolated test files only. CI may override this path; the default lives in
/// Flutter's ignored cache, never beside the application's real database.
Future<Directory> createTestDirectory(String prefix) async {
  final root = Directory(
    Platform.environment['OMNIPASS_TEST_TMPDIR'] ??
        '${Directory.current.path}/.dart_tool/test-scratch',
  );
  await root.create(recursive: true);
  return root.createTemp(prefix);
}
