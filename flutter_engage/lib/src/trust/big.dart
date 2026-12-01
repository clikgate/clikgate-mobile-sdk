import 'dart:typed_data';

/// Whole numbers of up to 256 bits, as the two signature checks need them: nine limbs of 30 bits each, least
/// significant first, in a `Uint32List`. Only what checking a signature takes is here (no secret is ever
/// handled, so nothing has to run in constant time), and nothing brings in the platform's big integers, which
/// would cost an app far more code than this file.
const int limbBits = 30;
const int limbCount = 9;
const int _mask = (1 << limbBits) - 1;

/// The number in [bytes] (at most 32 of them), most significant byte first unless [little].
Uint32List limbsOf(List<int> bytes, {bool little = false}) {
  final out = Uint32List(limbCount);
  var acc = 0;
  var bits = 0;
  var at = 0;
  for (var i = 0; i < bytes.length; i++) {
    acc |= bytes[little ? i : bytes.length - 1 - i] << bits;
    bits += 8;
    if (bits >= limbBits) {
      out[at++] = acc & _mask;
      acc >>= limbBits;
      bits -= limbBits;
    }
  }
  if (at < limbCount) out[at] = acc;
  return out;
}

/// The number written as hexadecimal text, most significant digit first (an even number of digits).
Uint32List limbsOfHex(String hex) {
  final bytes = Uint8List(hex.length >> 1);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return limbsOf(bytes);
}

/// The low 256 bits of [x] as 32 bytes, most significant first unless [little].
Uint8List bytesOf(Uint32List x, {bool little = false}) {
  final out = Uint8List(32);
  var acc = 0;
  var bits = 0;
  var at = 0;
  for (var i = 0; i < 32; i++) {
    if (bits < 8 && at < limbCount) {
      acc |= x[at++] << bits;
      bits += limbBits;
    }
    out[little ? i : 31 - i] = acc & 0xff;
    acc >>= 8;
    bits -= 8;
  }
  return out;
}

/// Below zero, zero or above zero as [a] is smaller than, equal to or larger than [b].
int compareLimbs(Uint32List a, Uint32List b) {
  for (var i = limbCount - 1; i >= 0; i--) {
    if (a[i] != b[i]) return a[i] - b[i];
  }
  return 0;
}

bool zeroLimbs(Uint32List a) {
  for (var i = 0; i < limbCount; i++) {
    if (a[i] != 0) return false;
  }
  return true;
}

/// Bit [i] of [a].
int bitOf(Uint32List a, int i) => (a[i ~/ limbBits] >> (i % limbBits)) & 1;

/// [a] plus [sign] times [b], in place; what doesn't fit the limbs is dropped. Returns the carry out of the top
/// limb (-1, 0 or 1).
int shiftLimbs(Uint32List a, Uint32List b, int sign) {
  var carry = 0;
  for (var i = 0; i < limbCount; i++) {
    final x = a[i] + sign * b[i] + carry;
    a[i] = x & _mask;
    carry = x >> limbBits;
  }
  return carry;
}

/// Arithmetic modulo one odd number [m]. Numbers that are multiplied are kept in Montgomery form (`enter`
/// turns a plain number into it, `leave` turns it back); `add`, `sub`, `mul` and `pow` take and give that form.
class Mod {
  Mod(String hex) : m = limbsOfHex(hex) {
    // -1/m modulo 2^30, by Newton's steps (each doubles the number of right bits)
    var x = 1;
    for (var i = 0; i < 5; i++) {
      x = (x * (2 - m[0] * x)) & _mask;
    }
    _inverse = (-x) & _mask;
    one = _power(limbBits * limbCount);
    _square = _power(2 * limbBits * limbCount);
  }

  /// The modulus.
  final Uint32List m;
  late final int _inverse;

  /// The number 1 in Montgomery form.
  late final Uint32List one;
  late final Uint32List _square;
  final Uint32List _t = Uint32List(limbCount + 2);
  static final Uint32List _plainOne = Uint32List(limbCount)..[0] = 1;

  /// 2 to the power [bits], modulo [m], by doubling.
  Uint32List _power(int bits) {
    final out = Uint32List(limbCount)..[0] = 1;
    for (var i = 0; i < bits; i++) {
      _double(out, 0);
    }
    return out;
  }

  /// [r] becomes 2 [r] + [bit], modulo [m] ([r] below [m]).
  void _double(Uint32List r, int bit) {
    var carry = bit;
    for (var i = 0; i < limbCount; i++) {
      final x = (r[i] << 1) | carry;
      r[i] = x & _mask;
      carry = x >> limbBits;
    }
    if (carry != 0 || compareLimbs(r, m) >= 0) shiftLimbs(r, m, -1);
  }

  /// The plain number in [bytes] (least significant byte first, any length) modulo [m], as a plain number.
  Uint32List reduce(List<int> bytes) {
    final out = Uint32List(limbCount);
    for (var i = bytes.length * 8 - 1; i >= 0; i--) {
      _double(out, (bytes[i >> 3] >> (i & 7)) & 1);
    }
    return out;
  }

  Uint32List add(Uint32List a, Uint32List b) {
    final out = Uint32List.fromList(a);
    if (shiftLimbs(out, b, 1) != 0 || compareLimbs(out, m) >= 0) shiftLimbs(out, m, -1);
    return out;
  }

  Uint32List sub(Uint32List a, Uint32List b) {
    final out = Uint32List.fromList(a);
    if (shiftLimbs(out, b, -1) != 0) shiftLimbs(out, m, 1);
    return out;
  }

  /// The product of [a] and [b], both in Montgomery form (and below [m]; [a] may be any number that fits the
  /// limbs, which is what lets `enter` take a number that is not yet reduced).
  Uint32List mul(Uint32List a, Uint32List b) {
    final t = _t..fillRange(0, limbCount + 2, 0);
    final m = this.m;
    for (var i = 0; i < limbCount; i++) {
      final ai = a[i];
      var carry = 0;
      for (var j = 0; j < limbCount; j++) {
        final x = t[j] + ai * b[j] + carry;
        t[j] = x & _mask;
        carry = x >> limbBits;
      }
      var x = t[limbCount] + carry;
      t[limbCount] = x & _mask;
      t[limbCount + 1] = x >> limbBits;
      final q = (t[0] * _inverse) & _mask;
      carry = (t[0] + q * m[0]) >> limbBits;
      for (var j = 1; j < limbCount; j++) {
        x = t[j] + q * m[j] + carry;
        t[j - 1] = x & _mask;
        carry = x >> limbBits;
      }
      x = t[limbCount] + carry;
      t[limbCount - 1] = x & _mask;
      t[limbCount] = t[limbCount + 1] + (x >> limbBits);
    }
    final out = Uint32List.sublistView(t, 0, limbCount);
    final over = t[limbCount] != 0 || compareLimbs(out, m) >= 0;
    final result = Uint32List.fromList(out);
    if (over) shiftLimbs(result, m, -1);
    return result;
  }

  /// A plain number (anything that fits the limbs) in Montgomery form, reduced modulo [m].
  Uint32List enter(Uint32List plain) => mul(plain, _square);

  /// The plain number, below [m], of one in Montgomery form.
  Uint32List leave(Uint32List x) => mul(x, _plainOne);

  /// [base] (Montgomery form) to the power of the plain number [exponent].
  Uint32List pow(Uint32List base, Uint32List exponent) {
    var out = one;
    for (var i = limbBits * limbCount - 1; i >= 0; i--) {
      out = mul(out, out);
      if (bitOf(exponent, i) != 0) out = mul(out, base);
    }
    return out;
  }
}
