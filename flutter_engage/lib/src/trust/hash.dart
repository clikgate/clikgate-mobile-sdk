import 'dart:typed_data';

/// SHA-256 and SHA-512 (FIPS 180-4), written for 64-bit integers (Android and iOS). Checksums of images, the
/// digest a signature is made over, key IDs and Ed25519 all rest on these two; nothing else in the package hashes.
///
/// The round constants are kept as hexadecimal text and read once.
Uint32List? _k256;
Int64List? _k512;

const String _k256Hex = '428a2f9871374491b5c0fbcfe9b5dba53956c25b59f111f1923f82a4ab1c5ed5d807aa9812835b01243185be550c7dc3'
    '72be5d7480deb1fe9bdc06a7c19bf174e49b69c1efbe47860fc19dc6240ca1cc2de92c6f4a7484aa5cb0a9dc76f988da'
    '983e5152a831c66db00327c8bf597fc7c6e00bf3d5a7914706ca63511429296727b70a852e1b21384d2c6dfc53380d13'
    '650a7354766a0abb81c2c92e92722c85a2bfe8a1a81a664bc24b8b70c76c51a3d192e819d6990624f40e3585106aa070'
    '19a4c1161e376c082748774c34b0bcb5391c0cb34ed8aa4a5b9cca4f682e6ff3748f82ee78a5636f84c878148cc70208'
    '90befffaa4506cebbef9a3f7c67178f2';

const String _k512Hex = '428a2f98d728ae227137449123ef65cdb5c0fbcfec4d3b2fe9b5dba58189dbbc3956c25bf348b53859f111f1b605d019'
    '923f82a4af194f9bab1c5ed5da6d8118d807aa98a303024212835b0145706fbe243185be4ee4b28c550c7dc3d5ffb4e2'
    '72be5d74f27b896f80deb1fe3b1696b19bdc06a725c71235c19bf174cf692694e49b69c19ef14ad2efbe4786384f25e3'
    '0fc19dc68b8cd5b5240ca1cc77ac9c652de92c6f592b02754a7484aa6ea6e4835cb0a9dcbd41fbd476f988da831153b5'
    '983e5152ee66dfaba831c66d2db43210b00327c898fb213fbf597fc7beef0ee4c6e00bf33da88fc2d5a79147930aa725'
    '06ca6351e003826f142929670a0e6e7027b70a8546d22ffc2e1b21385c26c9264d2c6dfc5ac42aed53380d139d95b3df'
    '650a73548baf63de766a0abb3c77b2a881c2c92e47edaee692722c851482353ba2bfe8a14cf10364a81a664bbc423001'
    'c24b8b70d0f89791c76c51a30654be30d192e819d6ef5218d69906245565a910f40e35855771202a106aa07032bbd1b8'
    '19a4c116b8d2d0c81e376c085141ab532748774cdf8eeb9934b0bcb5e19b48a8391c0cb3c5c95a634ed8aa4ae3418acb'
    '5b9cca4f7763e373682e6ff3d6b2b8a3748f82ee5defb2fc78a5636f43172f6084c87814a1f0ab728cc702081a6439ec'
    '90befffa23631e28a4506cebde82bde9bef9a3f7b2c67915c67178f2e372532bca273eceea26619cd186b8c721c0c207'
    'eada7dd6cde0eb1ef57d4f7fee6ed17806f067aa72176fba0a637dc5a2c898a6113f9804bef90dae1b710b35131c471b'
    '28db77f523047d8432caab7b40c724933c9ebe0a15c9bebc431d67c49c100d4c4cc5d4becb3e42b6597f299cfc657e2a'
    '5fcb6fab3ad6faec6c44198c4a475817';

/// The numbers of [hex], [digits] hexadecimal digits each.
List<int> _words(String hex, int digits, List<int> out) {
  for (var i = 0; i < out.length; i++) {
    var word = 0;
    for (var j = 0; j < digits; j++) {
      final c = hex.codeUnitAt(i * digits + j);
      word = (word << 4) | (c <= 0x39 ? c - 0x30 : c - 0x57);
    }
    out[i] = word;
  }
  return out;
}

/// SHA-256, fed in pieces: `add` as often as needed, then `close`.
class Sha256 {
  final Uint32List _h = Uint32List.fromList(
    const [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19],
  );
  final Uint8List _block = Uint8List(64);
  final Uint32List _w = Uint32List(64);
  int _fill = 0;
  int _length = 0;

  /// The SHA-256 of [bytes]: 32 bytes.
  static Uint8List of(List<int> bytes) => (Sha256()..add(bytes)).close();

  void add(List<int> bytes) {
    // Bytes of a known kind are read several times faster than a list of numbers
    final from = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    _length += from.length;
    for (var i = 0; i < from.length; i++) {
      _block[_fill++] = from[i];
      if (_fill == 64) {
        _compress();
        _fill = 0;
      }
    }
  }

  /// The digest. The object is finished after this.
  Uint8List close() {
    final bits = _length * 8;
    _block[_fill++] = 0x80;
    if (_fill > 56) {
      _block.fillRange(_fill, 64, 0);
      _compress();
      _fill = 0;
    }
    _block.fillRange(_fill, 56, 0);
    for (var i = 0; i < 8; i++) {
      _block[63 - i] = (bits >> (8 * i)) & 0xff;
    }
    _compress();
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = (_h[i >> 2] >> (24 - 8 * (i & 3))) & 0xff;
    }
    return out;
  }

  void _compress() {
    final k = _k256 ??= _words(_k256Hex, 8, Uint32List(64)) as Uint32List;
    final w = _w;
    final b = _block;
    for (var i = 0; i < 16; i++) {
      final at = i * 4;
      w[i] = (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3];
    }
    for (var i = 16; i < 64; i++) {
      final x = w[i - 15];
      final y = w[i - 2];
      w[i] = w[i - 16] +
          (((x >> 7) | (x << 25)) ^ ((x >> 18) | (x << 14)) ^ (x >> 3)) +
          w[i - 7] +
          (((y >> 17) | (y << 15)) ^ ((y >> 19) | (y << 13)) ^ (y >> 10));
    }
    final h = _h;
    var a = h[0], bb = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var i = 0; i < 64; i++) {
      final t1 = (hh +
              (((e >> 6) | (e << 26)) ^ ((e >> 11) | (e << 21)) ^ ((e >> 25) | (e << 7))) +
              ((e & f) ^ (~e & g)) +
              k[i] +
              w[i]) &
          0xffffffff;
      final t2 = ((((a >> 2) | (a << 30)) ^ ((a >> 13) | (a << 19)) ^ ((a >> 22) | (a << 10))) +
              ((a & bb) ^ (a & c) ^ (bb & c))) &
          0xffffffff;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = bb;
      bb = a;
      a = (t1 + t2) & 0xffffffff;
    }
    h[0] += a;
    h[1] += bb;
    h[2] += c;
    h[3] += d;
    h[4] += e;
    h[5] += f;
    h[6] += g;
    h[7] += hh;
  }
}

int _rotr(int x, int n) => (x >>> n) | (x << (64 - n));

/// The SHA-512 of [bytes]: 64 bytes. For short inputs (what Ed25519 hashes), all at once.
Uint8List sha512(List<int> bytes) {
  final k = _k512 ??= _words(_k512Hex, 16, Int64List(80)) as Int64List;
  // The text, a 1 bit, zeros, and the length in bits in the last 16 bytes: a whole number of 128-byte blocks
  final padded = Uint8List(((bytes.length + 17 + 127) >> 7) << 7);
  padded.setRange(0, bytes.length, bytes);
  padded[bytes.length] = 0x80;
  final bits = bytes.length * 8;
  for (var i = 0; i < 8; i++) {
    padded[padded.length - 1 - i] = (bits >> (8 * i)) & 0xff;
  }
  final h = Int64List.fromList(const [
    0x6a09e667f3bcc908, 0xbb67ae8584caa73b, 0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1, //
    0x510e527fade682d1, 0x9b05688c2b3e6c1f, 0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
  ]);
  final w = Int64List(80);
  for (var at = 0; at < padded.length; at += 128) {
    for (var i = 0; i < 16; i++) {
      var word = 0;
      for (var j = 0; j < 8; j++) {
        word = (word << 8) | padded[at + i * 8 + j];
      }
      w[i] = word;
    }
    for (var i = 16; i < 80; i++) {
      final x = w[i - 15];
      final y = w[i - 2];
      w[i] = w[i - 16] + (_rotr(x, 1) ^ _rotr(x, 8) ^ (x >>> 7)) + w[i - 7] + (_rotr(y, 19) ^ _rotr(y, 61) ^ (y >>> 6));
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var i = 0; i < 80; i++) {
      final t1 = hh + (_rotr(e, 14) ^ _rotr(e, 18) ^ _rotr(e, 41)) + ((e & f) ^ (~e & g)) + k[i] + w[i];
      final t2 = (_rotr(a, 28) ^ _rotr(a, 34) ^ _rotr(a, 39)) + ((a & b) ^ (a & c) ^ (b & c));
      hh = g;
      g = f;
      f = e;
      e = d + t1;
      d = c;
      c = b;
      b = a;
      a = t1 + t2;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
    h[5] += f;
    h[6] += g;
    h[7] += hh;
  }
  final out = Uint8List(64);
  for (var i = 0; i < 64; i++) {
    out[i] = (h[i >> 3] >>> (56 - 8 * (i & 7))) & 0xff;
  }
  return out;
}
