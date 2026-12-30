import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnipass/core/security/trust_signature_profile.dart';

Uint8List unhex(String s) => Uint8List.fromList([
  for (var i = 0; i < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
]);
void main() {
  final vectors =
      (jsonDecode(
                File(
                  'test/fixtures/trust_cose_vectors.json',
                ).readAsStringSync(),
              )
              as List)
          .cast<Map<String, dynamic>>();
  for (final v in vectors) {
    test(
      'independent OpenSSL/Python COSE kind ${v['kind']} exact acceptance',
      () async {
        expect(
          await TrustSignatureProfile.verify(
            unhex(v['envelope']),
            kind: v['kind'],
            publicKey: unhex(v['publicKey']),
          ),
          isTrue,
        );
      },
    );
  }
  test(
    'bounded canonical parser rejects alternate algorithms, maps, framing and malformed CBOR',
    () async {
      final v = vectors[2],
          original = unhex(vectors[2]['envelope']),
          payload = unhex(vectors[2]['payload']);
      final key = unhex(v['publicKey']);
      final sig = Uint8List.fromList(original.sublist(original.length - 64));
      final invalid = <Uint8List>[
        TrustSignatureProfile.encode([
          Uint8List.fromList([0xa1, 1, 0x27]),
          <Object, Object>{},
          payload,
          sig,
        ]),
        TrustSignatureProfile.encode([
          Uint8List.fromList([0xa2, 1, 0x32, 1, 0x32]),
          <Object, Object>{},
          payload,
          sig,
        ]),
        Uint8List.fromList([0xd2, ...original]),
        Uint8List.fromList([...original, 0]),
        Uint8List.fromList([0x98, 0x04, ...original.sublist(1)]),
        Uint8List.fromList([0x9f, ...original.sublist(1), 0xff]),
        Uint8List(2049),
        Uint8List.fromList([
          0x84,
          0x5b,
          0xff,
          0xff,
          0xff,
          0xff,
          0xff,
          0xff,
          0xff,
          0xff,
        ]),
        TrustSignatureProfile.encode([
          Uint8List.fromList([0xa1, 1, 0x32]),
          <Object, Object>{},
          null,
          sig,
        ]),
        TrustSignatureProfile.encode([
          Uint8List.fromList([0xa1, 1, 0x32]),
          <Object, Object>{},
          payload,
          Uint8List(63),
        ]),
        Uint8List.fromList([0x84, 0x43, 0xa1, 1, 0x32, 0xa1, 1, 0x32]),
        Uint8List.fromList([0x84, 0x63, 0xff, 0xff, 0xff]),
      ];
      for (var i = 0; i < original.length; i++) {
        final changed = Uint8List.fromList(original);
        changed[i] ^= 1;
        invalid.add(changed);
      }
      for (final bytes in invalid) {
        expect(
          await TrustSignatureProfile.verify(bytes, kind: 3, publicKey: key),
          isFalse,
        );
      }
      expect(
        await TrustSignatureProfile.verify(original, kind: 1, publicKey: key),
        isFalse,
      );
      expect(
        await TrustSignatureProfile.verify(
          original,
          kind: 3,
          publicKey: Uint8List(32),
        ),
        isFalse,
      );
    },
  );
}
