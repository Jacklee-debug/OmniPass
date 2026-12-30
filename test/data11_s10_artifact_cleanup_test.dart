import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/features/settings/transfer_file_adapter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cleanupStaleArtifacts removes stale staging artifacts at startup', () async {
    final tmp = await Directory.systemTemp.createTemp('omnipass-mf4-');
    addTearDown(() => tmp.delete(recursive: true));
    // Mock path_provider 的 getTemporaryDirectory。
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getTemporaryDirectory') return tmp.path;
      return null;
    });
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance
        .defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    final stageRoot = Directory('${tmp.path}/omnipass_transfer_stage');
    final artifactDir = Directory('${stageRoot.path}/asset-export-123');
    await artifactDir.create(recursive: true);
    await File('${artifactDir.path}/export.json')
        .writeAsString('{"card_number":"4111111111111111"}');
    expect(await stageRoot.exists(), isTrue);
    expect(await artifactDir.exists(), isTrue);

    await SettingsTransferAdapter.cleanupStaleArtifacts();

    expect(await stageRoot.exists(), isFalse);
    expect(await artifactDir.exists(), isFalse);
  });
}
