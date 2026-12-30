import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';

/// Fixed COSE -19 application profile. This verifies signatures, NOT initial
/// peer authentication, enrollment, consent, revocation or session eligibility.
abstract final class TrustSignatureProfile {
  static const maxEnvelope = 2048;
  static final _protected = Uint8List.fromList([0xa1, 1, 0x32]);
  static final _aad = Uint8List.fromList(utf8.encode('OmniPass.Trust.v2'));

  static Future<bool> verify(
    Uint8List envelope, {
    required int kind,
    required Uint8List publicKey,
  }) async {
    if (publicKey.length != 32 ||
        envelope.isEmpty ||
        envelope.length > maxEnvelope) {
      return false;
    }
    // Copy before the first await: callers cannot swap bytes during verification.
    final bytes = Uint8List.fromList(envelope);
    final key = Uint8List.fromList(publicKey);
    try {
      final frame = _parse(bytes, kind);
      return await Ed25519().verify(
        encode(['Signature1', _protected, _aad, frame[2]]),
        signature: Signature(
          frame[3] as Uint8List,
          publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
        ),
      );
    } on FormatException {
      return false;
    } on ArgumentError {
      return false;
    }
  }

  /// Parsing is structural only. Returning fields never authorizes anything.
  /// Returned blobs belong to a defensive copy, not the caller's envelope.
  static List<Object> payload(Uint8List envelope, {required int kind}) {
    if (envelope.isEmpty || envelope.length > maxEnvelope) {
      throw const FormatException('envelope size');
    }
    final frame = _parse(Uint8List.fromList(envelope), kind);
    return List<Object>.unmodifiable(
      _Reader(frame[2] as Uint8List).readAll() as List<Object>,
    );
  }

  static List<Object> _parse(Uint8List bytes, int kind) {
    if (bytes.isEmpty || bytes.length > maxEnvelope) {
      throw const FormatException('envelope size');
    }
    final decoded = _Reader(bytes).readAll();
    if (decoded is! List<Object> ||
        decoded.length != 4 ||
        decoded[0] is! Uint8List ||
        !_equal(decoded[0] as Uint8List, _protected) ||
        decoded[1] is! Map ||
        (decoded[1] as Map).isNotEmpty ||
        decoded[2] is! Uint8List ||
        decoded[3] is! Uint8List ||
        (decoded[3] as Uint8List).length != 64) {
      throw const FormatException('COSE profile');
    }
    final p = _Reader(decoded[2] as Uint8List).readAll();
    final length = switch (kind) {
      1 => 17,
      2 => 18,
      3 => 21,
      _ => 0,
    };
    if (p is! List<Object> ||
        p.length != length ||
        length == 0 ||
        p[0] != 2 ||
        p[1] != kind) {
      throw const FormatException('payload profile');
    }
    final blobs = switch (kind) {
      1 => [2, 3, 5, 6, 7, 11, 13, 16],
      2 => [2, 3, 6, 8, 10, 11, 14, 15, 16],
      _ => [2, 3, 6, 7, 11, 12, 13, 14, 17, 18, 19],
    };
    for (final i in blobs) {
      if (p[i] is! Uint8List || (p[i] as Uint8List).length != 32) {
        throw const FormatException('blob32');
      }
    }
    for (var i = 2; i < p.length; i++) {
      if (blobs.contains(i) || (kind == 1 && (i == 14 || i == 15))) continue;
      if (p[i] is! int || (p[i] as int) < 1 || (p[i] as int) > 9007199254740991) {
        throw const FormatException('positive counter');
      }
    }
    if (kind == 1) {
      final role = p[8];
      if ((role != 1 && role != 2) ||
          !_equal(p[5] as Uint8List, p[6] as Uint8List) ||
          p[14] is! List<Object> ||
          (p[14] as List).length != 1 ||
          (p[14] as List).single != role ||
          p[15] is! Uint8List ||
          (p[15] as Uint8List).length != (role == 1 ? 0 : 32) ||
          (_equal(p[7] as Uint8List, p[6] as Uint8List) != (role == 1))) {
        throw const FormatException('certificate role');
      }
    } else {
      final issued = p[kind == 2 ? 12 : 15] as int;
      final expires = p[kind == 2 ? 13 : 16] as int;
      if (expires <= issued || expires - issued > 60000 || p.last != 2) {
        throw const FormatException('login scope/time');
      }
    }
    return decoded;
  }

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// Deterministic CBOR for the restricted profile and fixed state projection.
  /// No generic map writer: only the exact empty/unprotected map is emitted.
  static Uint8List encode(Object? value) {
    final out = BytesBuilder(copy: false);
    void head(int major, int n) {
      if (n < 0 || n > 9007199254740991) {
        throw const FormatException('integer bound');
      }
      if (n < 24) {
        out.addByte(major * 32 + n);
        return;
      }
      final width = n <= 255
          ? 1
          : n <= 65535
          ? 2
          : n <= 4294967295
          ? 4
          : 8;
      out.addByte(major * 32 + ({1: 24, 2: 25, 4: 26, 8: 27}[width]!));
      for (var i = width - 1; i >= 0; i--) {
        out.addByte((n >> (i * 8)) & 255);
      }
    }

    void put(Object? x, int depth) {
      if (depth > 6) throw const FormatException('depth');
      if (x == null) {
        out.addByte(0xf6);
      } else if (x is int) {
        head(x >= 0 ? 0 : 1, x >= 0 ? x : -1 - x);
      } else if (x is Uint8List) {
        head(2, x.length);
        out.add(x);
      } else if (x is String) {
        final b = utf8.encode(x);
        head(3, b.length);
        out.add(b);
      } else if (x is List) {
        head(4, x.length);
        for (final e in x) {
          put(e, depth + 1);
        }
      } else if (x is Map && x.isEmpty) {
        out.addByte(0xa0);
      } else {
        throw const FormatException('unsupported CBOR value');
      }
    }

    put(value, 0);
    return out.takeBytes();
  }
}

class _Reader {
  _Reader(this.bytes);
  final Uint8List bytes;
  int at = 0, nodes = 0;
  Object readAll() {
    final value = read(0);
    if (at != bytes.length) throw const FormatException('trailing');
    return value;
  }

  int byte() {
    if (at >= bytes.length) throw const FormatException('truncated');
    return bytes[at++];
  }

  Object read(int depth) {
    if (depth > 6 || ++nodes > 256) {
      throw const FormatException('resource bound');
    }
    final initial = byte(), major = initial >> 5, ai = initial & 31;
    if (major > 5 || ai >= 28) throw const FormatException('unsupported CBOR');
    var n = ai;
    if (ai >= 24) {
      final width = 1 << (ai - 24);
      n = 0;
      for (var i = 0; i < width; i++) {
        n = (n << 8) | byte();
        if (n > 9007199254740991) throw const FormatException('integer bound');
      }
      final min = {1: 24, 2: 256, 4: 65536, 8: 4294967296}[width]!;
      if (n < min) throw const FormatException('nonminimal');
    }
    if (major == 0) return n;
    if (major == 1) return -1 - n;
    if (major == 2 || major == 3) {
      if (n > 2048 || n > bytes.length - at) {
        throw const FormatException('string bound');
      }
      final data = Uint8List.fromList(bytes.sublist(at, at + n));
      at += n;
      return major == 2 ? data : utf8.decode(data, allowMalformed: false);
    }
    if (n > 32) throw const FormatException('container bound');
    if (major == 4) {
      return <Object>[for (var i = 0; i < n; i++) read(depth + 1)];
    }
    // Maps in the envelope can only be empty. Protected is checked as raw
    // exact bytes, so duplicate keys, alternate ordering and algs never decode.
    if (major == 5 && n == 0) return <Object, Object>{};
    throw const FormatException('map not allowed');
  }
}
