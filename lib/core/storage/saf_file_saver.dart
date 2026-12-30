import 'package:flutter/services.dart';

/// 移动端系统文件交付，以及 Android 上直接读取所选文档的分块通道。
/// Android 使用 SAF 授权，无需存储权限，也无需先复制整个导入文件。
class SafFileSaver {
  const SafFileSaver();

  static const MethodChannel _channel = MethodChannel('omnipass/saf');

  /// 先选择位置，不向平台交付文件内容。
  Future<String?> chooseDestination(String name) =>
      _channel.invokeMethod<String>('chooseDestination', {'name': name});

  /// 通过会话校验后，平台流式复制应用暂存文件。
  Future<void> writeFile(String destination, String source) =>
      _channel.invokeMethod<void>('writeFile', {
        'destination': destination,
        'source': source,
      });

  Future<void> finishDestination(String destination) => _channel
      .invokeMethod<void>('finishDestination', {'destination': destination});

  Future<void> discardDestination(String destination) => _channel
      .invokeMethod<void>('discardDestination', {'destination': destination});

  Future<String?> chooseImport() =>
      _channel.invokeMethod<String>('chooseImport');

  Stream<List<int>> readImport(String source) async* {
    while (true) {
      final data = await _channel.invokeMethod<Uint8List>('readImportChunk', {
        'source': source,
      });
      if (data == null || data.isEmpty) return;
      yield data;
    }
  }

  Future<void> closeImport(String source) =>
      _channel.invokeMethod<void>('closeImport', {'source': source});
}
