import 'dart:convert';
import 'dart:typed_data';

import 'package:clikgate_engage/src/trust/bytes.dart';
import 'package:clikgate_engage/src/trust/hash.dart';
import 'package:clikgate_engage/src/trust/keys.dart';

import 'support.dart';

/// Signing, for tests only: what an organisation's signing service does, written a second time with the
/// platform's big integers (which the package itself never uses), so the package's own checks are held to an
/// implementation that shares no code with them.
final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
final BigInt _l = (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
final BigInt _d = (BigInt.from(-121665) * BigInt.from(121666).modInverse(_p)) % _p;

BigInt _little(List<int> bytes) {
  var out = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    out = (out << 8) | BigInt.from(bytes[i]);
  }
  return out;
}

Uint8List _toLittle(BigInt value, int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = ((value >> (8 * i)) & BigInt.from(0xff)).toInt();
  }
  return out;
}

List<BigInt> _edAdd(List<BigInt> a, List<BigInt> b) {
  final t = _d * a[0] * b[0] * a[1] * b[1] % _p;
  return [
    (a[0] * b[1] + b[0] * a[1]) * (BigInt.one + t).modInverse(_p) % _p,
    (a[1] * b[1] + a[0] * b[0]) * (BigInt.one - t).modInverse(_p) % _p,
  ];
}

List<BigInt> _edMul(BigInt k, List<BigInt> point) {
  var out = [BigInt.zero, BigInt.one];
  var p = point;
  while (k > BigInt.zero) {
    if (k.isOdd) out = _edAdd(out, p);
    p = _edAdd(p, p);
    k >>= 1;
  }
  return out;
}

final List<BigInt> _edBase = () {
  final y = BigInt.from(4) * BigInt.from(5).modInverse(_p) % _p;
  final x2 = (y * y - BigInt.one) * (_d * y * y + BigInt.one).modInverse(_p) % _p;
  var x = x2.modPow((_p + BigInt.from(3)) >> 3, _p);
  if ((x * x - x2) % _p != BigInt.zero) x = x * BigInt.two.modPow((_p - BigInt.one) >> 2, _p) % _p;
  if (x.isOdd) x = _p - x;
  return [x, y];
}();

Uint8List _edWrite(List<BigInt> point) => _toLittle(point[1] | ((point[0] & BigInt.one) << 255), 32);

/// A key pair made from a 32-byte seed, as the vectors make theirs.
class TestKey {
  TestKey.ed25519(this.role, this.seed) : algorithm = SigningKeys.ed25519 {
    final h = sha512(seed);
    _scalar = (_little(h.sublist(0, 32)) & ((BigInt.one << 254) - BigInt.from(8))) | (BigInt.one << 254);
    _prefix = h.sublist(32);
    public = _edWrite(_edMul(_scalar, _edBase));
  }

  TestKey.p256(this.role, this.seed) : algorithm = SigningKeys.p256 {
    // The seed is the number itself when it can be one (the vectors' keys), else it is brought into range
    final number = _big(seed);
    _scalar = number > BigInt.zero && number < _n ? number : number % (_n - BigInt.one) + BigInt.one;
    final q = _pMul(_scalar, _g)!;
    public = Uint8List.fromList([..._toBig(q[0]), ..._toBig(q[1])]);
  }

  /// The key the shared vectors call [name] (`ed25519 live key 1`, …), from its seed in keys.json.
  factory TestKey.vector(String name) {
    final entry = listOf(vectors('keys')['keys']).firstWhere((k) => k['name'] == name);
    final seed = unhex(entry['secret_hex'] as String);
    final role = KeyRole.values.byName(entry['role'] as String);
    final key = entry['algorithm'] == 'ed25519' ? TestKey.ed25519(role, seed) : TestKey.p256(role, seed);
    assert(Bytes.hex(key.public) == entry['public_hex']);
    return key;
  }

  final KeyRole role;
  final int algorithm;
  final Uint8List seed;
  late final BigInt _scalar;
  late final Uint8List _prefix;
  late final Uint8List public;

  String get keyId => SigningKeys.keyId(algorithm, public);

  /// `cgpk_<role>_…`, optionally relabelled as another role (with its own right checksum).
  String text([KeyRole? as]) {
    final prefix = 'cgpk_${(as ?? role).name}_';
    final sum = (Sha256()
          ..add(prefix.codeUnits)
          ..add([algorithm])
          ..add(public))
        .close();
    return prefix + Bytes.base32([algorithm, ...public, ...sum.sublist(0, 4)]);
  }

  /// The 64 bytes of this key's signature of [input].
  Uint8List signBytes(List<int> input) {
    if (algorithm == SigningKeys.ed25519) {
      final r = _little(sha512([..._prefix, ...input])) % _l;
      final big = _edWrite(_edMul(r, _edBase));
      final h = _little(sha512([...big, ...public, ...input])) % _l;
      return Uint8List.fromList([...big, ..._toLittle((r + h * _scalar) % _l, 32)]);
    }
    final e = _big(Sha256.of(input));
    // A nonce made from the key and the message: the same signature every time, which is all a test needs
    final k = _big(Sha256.of([...seed, ...Sha256.of(input)])) % (_n - BigInt.one) + BigInt.one;
    final r = _pMul(k, _g)![0] % _n;
    var s = k.modInverse(_n) * (e + r * _scalar) % _n;
    if (s > _n >> 1) s = _n - s;
    return Uint8List.fromList([..._toBig(r), ..._toBig(s)]);
  }

  /// The signature of the document [text] for [purpose], as a manifest carries it.
  Map<String, Object?> sign(String text, {String purpose = 'inapp-message', String? kid}) {
    final digest = Bytes.hex(Sha256.of(utf8.encode(text)));
    final bytes = signBytes(SigningKeys.signingInput(purpose, kid ?? keyId, digest));
    return {'kid': kid ?? keyId, 'sig': base64Url.encode(bytes).replaceAll('=', '')};
  }
}

// P-256, the plain way
final BigInt _pp = BigInt.parse('ffffffff00000001000000000000000000000000ffffffffffffffffffffffff', radix: 16);
final BigInt _n = BigInt.parse('ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551', radix: 16);
final List<BigInt> _g = [
  BigInt.parse('6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296', radix: 16),
  BigInt.parse('4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5', radix: 16),
];

BigInt _big(List<int> bytes) => _little(bytes.reversed.toList());

Uint8List _toBig(BigInt value) => Uint8List.fromList(_toLittle(value, 32).reversed.toList());

List<BigInt>? _pAdd(List<BigInt>? a, List<BigInt>? b) {
  if (a == null) return b;
  if (b == null) return a;
  BigInt m;
  if (a[0] == b[0]) {
    if ((a[1] + b[1]) % _pp == BigInt.zero) return null;
    m = (BigInt.from(3) * a[0] * a[0] - BigInt.from(3)) * (BigInt.two * a[1]).modInverse(_pp) % _pp;
  } else {
    m = (b[1] - a[1]) * ((b[0] - a[0]) % _pp).modInverse(_pp) % _pp;
  }
  final x = (m * m - a[0] - b[0]) % _pp;
  return [x, (m * (a[0] - x) - a[1]) % _pp];
}

List<BigInt>? _pMul(BigInt k, List<BigInt> point) {
  List<BigInt>? out;
  List<BigInt>? p = point;
  while (k > BigInt.zero) {
    if (k.isOdd) out = _pAdd(out, p);
    p = _pAdd(p, p);
    k >>= 1;
  }
  return out;
}

/// The canonical text of [value]: keys in order, no white space, the five escapes. Enough of a writer for the
/// documents tests make.
String canonical(Object? value) {
  if (value is Map) {
    // How the vector files write a number with a decimal point
    if (value.length == 1 && value.containsKey(r'$decimal')) return value[r'$decimal'] as String;
    final keys = value.keys.cast<String>().toList()..sort();
    return '{${keys.map((k) => '${canonical(k)}:${canonical(value[k])}').join(',')}}';
  }
  if (value is List) return '[${value.map(canonical).join(',')}]';
  if (value is String) {
    final out = StringBuffer('"');
    for (final rune in value.runes) {
      switch (rune) {
        case 0x22:
          out.write(r'\"');
        case 0x5c:
          out.write(r'\\');
        case 0x0a:
          out.write(r'\n');
        case 0x0d:
          out.write(r'\r');
        case 0x09:
          out.write(r'\t');
        default:
          out.writeCharCode(rune);
      }
    }
    return '$out"';
  }
  return '$value';
}

/// A message document with the smallest message there is, changed by [change].
Map<String, Object?> document({
  String id = 'iam_01JE0000000000000000000010',
  int version = 1,
  String mode = 'live',
  Object? apps = 'all',
  Object? preview = false,
  int? notBefore,
  int? notAfter,
  String? variant,
  Map<String, Object?>? message,
}) =>
    {
      'v': 1,
      'type': 'inapp_message',
      'org': 'org_01JE0000000000000000000000',
      'mode': mode,
      'apps': apps,
      'message_id': id,
      'version': version,
      'variant': variant,
      'preview': preview,
      'not_before': notBefore,
      'not_after': notAfter,
      'message': message ??
          {
            'schema_version': 1,
            'content': {
              'schema_version': 1,
              'root': {'id': 'root', 'type': 'container', 'children': <Object?>[]},
            },
            'translations': <String, Object?>{},
            'assets': <String, Object?>{},
            'links': <String, Object?>{},
          },
    };

/// The manifest entry for [doc], signed by [signers].
Map<String, Object?> entry(Map<String, Object?> doc, List<TestKey> signers, {String? text}) {
  final signed = text ?? canonical(doc);
  return {
    'id': doc['message_id'],
    'version': doc['version'],
    'variant': doc['variant'],
    'signed': signed,
    'signatures': [for (final key in signers) key.sign(signed)],
  };
}
