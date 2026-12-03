import 'dart:typed_data';

import 'big.dart';
import 'bytes.dart';
import 'hash.dart';

/// Checking a signature of each of the two kinds the signing format has: Ed25519 (RFC 8032) and ECDSA on the
/// P-256 curve with SHA-256. Checking only: no key is made and nothing is signed here, and everything handled is
/// public, so the code is written to be short and right rather than to hide what it computes.
///
/// A point is three or four numbers in Montgomery form (see [Mod]).
class _Point {
  _Point(this.x, this.y, this.z, this.t);

  final Uint32List x;
  final Uint32List y;
  final Uint32List z;

  /// Ed25519 only: X times Y over Z.
  final Uint32List t;
}

abstract class _Curve {
  _Curve(String prime, String constants) : f = Mod(prime) {
    for (var at = 0; at < constants.length; at += 64) {
      c.add(f.enter(limbsOfHex(constants.substring(at, at + 64))));
    }
  }

  /// Arithmetic of the curve's coordinates.
  final Mod f;

  /// The curve's own numbers, in Montgomery form.
  final List<Uint32List> c = [];
  final Uint32List none = Uint32List(limbCount);

  _Point add(_Point p, _Point q);

  _Point twice(_Point p) => add(p, p);

  /// The point that adds nothing.
  _Point get zero;

  /// [k1] times [p1] plus [k2] times [p2] (the two numbers are plain, [bits] long at most).
  _Point both(Uint32List k1, _Point p1, Uint32List k2, _Point p2, int bits) {
    final sum = add(p1, p2);
    var out = zero;
    for (var i = bits - 1; i >= 0; i--) {
      out = twice(out);
      final one = bitOf(k1, i) != 0;
      final two = bitOf(k2, i) != 0;
      if (one || two) out = add(out, one ? (two ? sum : p1) : p2);
    }
    return out;
  }
}

/// The curve of Ed25519: -x² + y² = 1 + d x² y², over 2²⁵⁵ - 19. Points are (X, Y, Z, T) with x = X/Z, y = Y/Z
/// and T = XY/Z.
class _Ed25519 extends _Curve {
  // The prime; then d, a square root of -1, and the base point's x and y
  _Ed25519()
      : super(
          '7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffed',
          '52036cee2b6ffe738cc740797779e89800700a4d4141d8ab75eb4dca135978a3'
              '2b8324804fc1df0b2b4d00993dfbd7a72f431806ad2fe478c4ee1b274a0ea0b0'
              '216936d3cd6e53fec0a4e231fdd6dc5c692cc7609525a7b2c9562d608f25d51a'
              '6666666666666666666666666666666666666666666666666666666666666658',
        );

  late final Uint32List d2 = f.add(c[0], c[0]);
  late final _Point base = _Point(c[2], c[3], f.one, f.mul(c[2], c[3]));

  /// The order of the group the base point makes.
  final Mod order = Mod('1000000000000000000000000000000014def9dea2f79cd65812631a5cf5d3ed');

  // (p - 5) / 8 and p - 2
  final Uint32List _rootPower = limbsOfHex('0ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffd');
  final Uint32List _inversePower = limbsOfHex('7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffeb');

  @override
  _Point get zero => _Point(none, f.one, f.one, none);

  /// The addition every pair of points takes, the same point twice and the zero point included.
  @override
  _Point add(_Point p, _Point q) {
    final f = this.f;
    final a = f.mul(f.sub(p.y, p.x), f.sub(q.y, q.x));
    final b = f.mul(f.add(p.y, p.x), f.add(q.y, q.x));
    final c = f.mul(f.mul(p.t, d2), q.t);
    final zz = f.mul(p.z, q.z);
    final dd = f.add(zz, zz);
    final e = f.sub(b, a);
    final ff = f.sub(dd, c);
    final g = f.add(dd, c);
    final h = f.add(b, a);
    return _Point(f.mul(e, ff), f.mul(g, h), f.mul(ff, g), f.mul(e, h));
  }

  /// The point its 32 bytes stand for, or null when they aren't a point written the standard way.
  _Point? read(List<int> bytes) {
    final f = this.f;
    final copy = Uint8List.fromList(bytes);
    final sign = copy[31] >> 7;
    copy[31] &= 0x7f;
    final plain = limbsOf(copy, little: true);
    if (compareLimbs(plain, f.m) >= 0) return null;
    final y = f.enter(plain);
    final yy = f.mul(y, y);
    final u = f.sub(yy, f.one);
    final v = f.add(f.mul(c[0], yy), f.one);
    // x = u v³ (u v⁷)^((p - 5) / 8): a square root of u / v, when there is one
    final v3 = f.mul(f.mul(v, v), v);
    var x = f.mul(f.mul(u, v3), f.pow(f.mul(u, f.mul(f.mul(v3, v3), v)), _rootPower));
    final check = f.mul(v, f.mul(x, x));
    if (compareLimbs(check, u) != 0) {
      if (compareLimbs(check, f.sub(none, u)) != 0) return null;
      x = f.mul(x, c[1]);
    }
    if (zeroLimbs(x)) {
      if (sign != 0) return null;
    } else if (f.leave(x)[0] & 1 != sign) {
      x = f.sub(none, x);
    }
    return _Point(x, y, f.one, f.mul(x, y));
  }

  bool verify(Uint8List key, List<int> message, Uint8List signature) {
    final f = this.f;
    final s = limbsOf(Uint8List.sublistView(signature, 32), little: true);
    final a = read(key);
    // The second half is a number below the group's order: one spelling only
    if (a == null || compareLimbs(s, order.m) >= 0) return false;
    final h = order.reduce(sha512([...Uint8List.sublistView(signature, 0, 32), ...key, ...message]));
    // s B - h A must be the point the first half of the signature is, written the standard way
    final p = both(s, base, h, _Point(f.sub(none, a.x), a.y, a.z, f.sub(none, a.t)), 253);
    final inverse = f.pow(p.z, _inversePower);
    final r = bytesOf(f.leave(f.mul(p.y, inverse)), little: true);
    r[31] |= (f.leave(f.mul(p.x, inverse))[0] & 1) << 7;
    return Bytes.same(r, Uint8List.sublistView(signature, 0, 32));
  }
}

/// The curve P-256: y² = x³ - 3x + b. Points are (X, Y, Z) with x = X/Z² and y = Y/Z³; Z is zero for the point
/// that adds nothing.
class _P256 extends _Curve {
  // The prime; then b, and the base point's x and y
  _P256()
      : super(
          'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
          '5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b'
              '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296'
              '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
        );

  late final _Point base = _Point(c[1], c[2], f.one, none);
  final Mod order = Mod('ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551');
  // The order less two: what a number is raised to for its inverse
  final Uint32List _inversePower = limbsOfHex('ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc63254f');

  @override
  _Point get zero => _Point(f.one, f.one, none, none);

  @override
  _Point twice(_Point p) {
    final f = this.f;
    final delta = f.mul(p.z, p.z);
    final gamma = f.mul(p.y, p.y);
    final beta = f.mul(p.x, gamma);
    final t = f.mul(f.sub(p.x, delta), f.add(p.x, delta));
    final alpha = f.add(f.add(t, t), t);
    final beta4 = _times4(beta);
    final x = f.sub(f.mul(alpha, alpha), f.add(beta4, beta4));
    final yz = f.add(p.y, p.z);
    final gg = _times4(f.mul(gamma, gamma));
    return _Point(x, f.sub(f.mul(alpha, f.sub(beta4, x)), f.add(gg, gg)), f.sub(f.sub(f.mul(yz, yz), gamma), delta), none);
  }

  Uint32List _times4(Uint32List a) {
    final twice = f.add(a, a);
    return f.add(twice, twice);
  }

  @override
  _Point add(_Point p, _Point q) {
    final f = this.f;
    if (zeroLimbs(p.z)) return q;
    if (zeroLimbs(q.z)) return p;
    final z1z1 = f.mul(p.z, p.z);
    final z2z2 = f.mul(q.z, q.z);
    final u1 = f.mul(p.x, z2z2);
    final s1 = f.mul(f.mul(p.y, q.z), z2z2);
    final h = f.sub(f.mul(q.x, z1z1), u1);
    final r = f.sub(f.mul(f.mul(q.y, p.z), z1z1), s1);
    if (zeroLimbs(h)) return zeroLimbs(r) ? twice(p) : zero;
    final hh = f.mul(h, h);
    final hhh = f.mul(h, hh);
    final v = f.mul(u1, hh);
    final x = f.sub(f.sub(f.mul(r, r), hhh), f.add(v, v));
    return _Point(x, f.sub(f.mul(r, f.sub(v, x)), f.mul(s1, hhh)), f.mul(f.mul(p.z, q.z), h), none);
  }

  /// The point with the plain coordinates in [key] (X then Y, 32 bytes each), or null when it isn't on the curve.
  _Point? read(List<int> key) {
    final f = this.f;
    final px = limbsOf(key.sublist(0, 32));
    final py = limbsOf(key.sublist(32));
    if (compareLimbs(px, f.m) >= 0 || compareLimbs(py, f.m) >= 0) return null;
    final x = f.enter(px);
    final y = f.enter(py);
    final right = f.add(f.sub(f.mul(f.mul(x, x), x), f.add(f.add(x, x), x)), c[0]);
    return compareLimbs(f.mul(y, y), right) == 0 ? _Point(x, y, f.one, none) : null;
  }

  /// [signature] is R then S, 32 bytes each; [digest] is the SHA-256 of what was signed. Both forms of S are
  /// taken.
  bool verify(_Point key, Uint8List digest, Uint8List signature) {
    final n = order;
    final r = limbsOf(Uint8List.sublistView(signature, 0, 32));
    final s = limbsOf(Uint8List.sublistView(signature, 32));
    if (zeroLimbs(r) || zeroLimbs(s) || compareLimbs(r, n.m) >= 0 || compareLimbs(s, n.m) >= 0) return false;
    final w = n.pow(n.enter(s), _inversePower);
    final p = both(n.leave(n.mul(n.enter(limbsOf(digest)), w)), base, n.leave(n.mul(n.enter(r), w)), key, 256);
    if (zeroLimbs(p.z)) return false;
    // x = X / Z² must be r modulo the order: r itself, or r plus the order when that is still below the prime
    final zz = f.mul(p.z, p.z);
    do {
      if (compareLimbs(f.mul(f.enter(r), zz), p.x) == 0) return true;
      shiftLimbs(r, n.m, 1);
    } while (compareLimbs(r, f.m) < 0);
    return false;
  }
}

final _Ed25519 _ed25519 = _Ed25519();
final _P256 _p256 = _P256();

/// True only when [signature] (64 bytes) is the Ed25519 signature of [message] under the 32-byte [key].
bool ed25519Verify(Uint8List key, List<int> message, Uint8List signature) =>
    key.length == 32 && signature.length == 64 && _ed25519.verify(key, message, signature);

/// True when [key] (X then Y, 64 bytes) is a point of P-256.
bool p256OnCurve(List<int> key) => key.length == 64 && _p256.read(key) != null;

/// True only when [signature] (R then S, 64 bytes) is the ECDSA signature of [message] under the P-256 [key]
/// (X then Y, 64 bytes), over the SHA-256 of [message].
bool p256Verify(Uint8List key, List<int> message, Uint8List signature) {
  if (key.length != 64 || signature.length != 64) return false;
  final point = _p256.read(key);
  return point != null && _p256.verify(point, Sha256.of(message), signature);
}
