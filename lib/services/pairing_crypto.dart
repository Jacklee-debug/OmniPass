import 'dart:math';

import 'package:cryptography/cryptography.dart';

/// 设备互信密码学：X25519 ECDH + HKDF-SHA256 + AES-256-GCM（标准构件组合）。
/// 双端共用（Mac 封装托管物 / 手机解封与回传）。
class PairingCrypto {
  PairingCrypto._();

  static const List<int> info = [
    /* "omnipass-pair-v1" */
    111, 109, 110, 105, 112, 97, 115, 115, 45, 112, 97, 105, 114, 45, 118, 49,
  ];

  /// 用 [mine]（自己的 X25519 密钥）与 [theirs] 公钥封装 [plain]。
  /// 输出 = nonce(12) + cipherText + mac(16)。
  static Future<List<int>> seal(
      SimpleKeyPair mine, SimplePublicKey theirs, List<int> plain) async {
    final shared = await X25519().sharedSecretKey(
      keyPair: mine,
      remotePublicKey: theirs,
    );
    final nonce = randomBytes(12);
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32)
        .deriveKey(secretKey: shared, info: info, nonce: nonce);
    final box =
        await AesGcm.with256bits().encrypt(plain, secretKey: key, nonce: nonce);
    return [...nonce, ...box.cipherText, ...box.mac.bytes];
  }

  /// 解封 [sealed]；失败返回 null。
  static Future<List<int>?> open(
      SimpleKeyPair mine, SimplePublicKey theirs, List<int> sealed) async {
    if (sealed.length < 28) return null;
    final nonce = sealed.sublist(0, 12);
    final mac = sealed.sublist(sealed.length - 16);
    final cipherText = sealed.sublist(12, sealed.length - 16);
    final shared = await X25519().sharedSecretKey(
      keyPair: mine,
      remotePublicKey: theirs,
    );
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32)
        .deriveKey(secretKey: shared, info: info, nonce: nonce);
    try {
      return await AesGcm.with256bits().decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
        secretKey: key,
      );
    } catch (_) {
      return null;
    }
  }

  static List<int> randomBytes(int n) {
    final r = Random.secure();
    return List<int>.generate(n, (_) => r.nextInt(256));
  }
}
