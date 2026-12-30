import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'SURF-05 release never uses debug identity and fails before release tasks without controlled config',
    () {
      final gradle = File('android/app/build.gradle.kts').readAsStringSync();
      expect(
        gradle,
        isNot(contains('signingConfig = signingConfigs.getByName("debug")')),
      );
      expect(
        gradle,
        contains('signingConfig = signingConfigs.findByName("release")'),
      );
      expect(gradle, contains('gradle.taskGraph.whenReady'));
      expect(
        gradle,
        contains(
          'it.project == project && it.name.contains("release", ignoreCase = true)',
        ),
      );
      expect(
        gradle,
        contains('releaseSigning == null || releaseSigning.name == "debug"'),
      );
      expect(gradle, contains('throw GradleException('));
      expect(gradle, contains('Release signing is not configured'));
      // No eager exception/config loading can block ordinary debug configuration.
      expect(gradle, isNot(contains('key.properties')));
      expect(gradle, isNot(contains('System.getenv(')));
    },
  );
}
