import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/database/app_database.dart';
import 'package:omnipass/services/pairing_crypto.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PairingCrypto 端到端封装', () {
    test('封装→解封往返一致', () async {
      final algo = X25519();
      final phone = await algo.newKeyPair();
      final desktop = await algo.newKeyPair();
      final phonePub = await phone.extractPublicKey();
      final desktopPub = await desktop.extractPublicKey();

      final plain = utf8.encode('master-password-示例');
      final sealed = await PairingCrypto.seal(phone, desktopPub, plain);
      final opened = await PairingCrypto.open(desktop, phonePub, sealed);
      expect(utf8.decode(opened!), 'master-password-示例');
    });

    test('第三方公钥解不开（前向隔离）', () async {
      final algo = X25519();
      final phone = await algo.newKeyPair();
      final desktop = await algo.newKeyPair();
      final eve = await algo.newKeyPair();
      final desktopPub = await desktop.extractPublicKey();
      final evePub = await eve.extractPublicKey();

      final sealed =
          await PairingCrypto.seal(phone, desktopPub, utf8.encode('secret'));
      expect(await PairingCrypto.open(eve, evePub, sealed), isNull);
    });

    test('密文被篡改则解封失败', () async {
      final algo = X25519();
      final phone = await algo.newKeyPair();
      final desktop = await algo.newKeyPair();
      final phonePub = await phone.extractPublicKey();
      final desktopPub = await desktop.extractPublicKey();

      final sealed =
          await PairingCrypto.seal(phone, desktopPub, utf8.encode('secret'));
      sealed[20] ^= 0xff;
      expect(await PairingCrypto.open(desktop, phonePub, sealed), isNull);
    });
  });

  group('DeviceLinks 配对登记', () {
    late AppDatabase db;
    setUp(() {
      db = AppDatabase.test(NativeDatabase.memory());
    });
    tearDown(() async {
      await db.close();
    });

    test('登记/列表/解绑/删除', () async {
      await db.insertDeviceLink(DeviceLinksCompanion.insert(
        id: 'link-1',
        deviceName: '测试手机',
        deviceType: const Value('android'),
        devicePubkey: 'pk',
        wrappedUnlockKey: 'wk',
        tokenHash: 'th',
      ));
      var links = await db.getActiveDeviceLinks();
      expect(links, hasLength(1));
      expect(links.single.deviceName, '测试手机');

      await db.revokeDeviceLink('link-1');
      expect(await db.getActiveDeviceLinks(), isEmpty);
      expect(await db.getAllDeviceLinks(), hasLength(1));

      await db.deleteDeviceLink('link-1');
      expect(await db.getAllDeviceLinks(), isEmpty);
    });
  });
}
