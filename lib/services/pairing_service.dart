import 'dart:async';
import 'dart:io';

import 'package:cryptography/cryptography.dart';

import '../database/app_database.dart';

/// Legacy session type retained for source compatibility only.
/// [PairingService] cannot create a session while device trust is suspended.
class PairingSession {
  PairingSession({
    required this.port,
    required this.token,
    required this.qrPayload,
    required this.publicKeyBase64,
    required this.fp,
    required this.mode,
    required this.server,
    required this.keyPair,
    required this.onPair,
    required this.onUnlock,
    required this.onTimeout,
  });

  final int port;
  final String token;
  final String qrPayload;
  final String publicKeyBase64;
  final String fp;
  final String mode;
  final HttpServer server;
  final SimpleKeyPair keyPair;
  final void Function(DeviceLinksCompanion link) onPair;
  final void Function(String password) onUnlock;
  final void Function() onTimeout;

  Timer? _timer;

  Future<void> close() async {
    _timer?.cancel();
    await server.close(force: true);
  }

  void armTimeout(Duration d) {
    _timer?.cancel();
    _timer = Timer(d, () async {
      await close();
      onTimeout();
    });
  }
}

/// Device trust is unconditionally suspended, not protected by a feature flag.
/// The retired protocol lacks authenticated device identity and owner isolation.
/// No legacy handler, HTTP listener or secret transfer remains reachable here.
/// Historical database rows and phone-held secrets are intentionally untouched.
class PairingService {
  PairingService(AppDatabase db, {required this.currentUsername});

  final String currentUsername;
  static const Duration sessionTtl = Duration(minutes: 5);
  static const String pausedMessage = '设备互信已暂停：旧协议不安全，需完成安全协议重建后才能恢复。';
  static const String pausedDetails =
      '扫码配对、手机解锁和设备管理均已停用。不会开启网络服务、请求相机或主密码，'
      '也不会读取托管凭据。历史设备记录和托管数据保留但不展示、不使用、不清除。'
      '请使用密码登录；忘记密码时按本地账户恢复策略处理。';

  /// Compatibility-only input; never read, transmitted or used to enable trust.
  String? unlockSecret;

  Future<PairingSession> startSession({
    required bool unlockOnly,
    required String desktopName,
    required void Function(DeviceLinksCompanion link) onPair,
    required void Function(String password) onUnlock,
    required void Function() onTimeout,
    String? localIpOverride,
  }) async {
    throw UnsupportedError(pausedMessage);
  }

  /// Legacy rows have no reliable owner; do not leak a global device list.
  Future<List<DeviceLink>> listDeviceLinks() async {
    throw UnsupportedError(pausedMessage);
  }

  Future<void> revokeLink(String id) async {
    throw UnsupportedError(pausedMessage);
  }

  Future<void> deleteLink(String id) async {
    throw UnsupportedError(pausedMessage);
  }
}
