import 'dart:typed_data';

/// The text forms of bytes the signing format uses. Every one of them has exactly one spelling, so a key or a
/// signature that reads here is written the way everybody else writes it.
abstract final class Bytes {
  static const String _hex = '0123456789abcdef';
  static const String _base32 = 'abcdefghijklmnopqrstuvwxyz234567';
  static const String _base64Url = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

  /// Lowercase hexadecimal.
  static String hex(List<int> bytes) => _encode(bytes, 4, _hex);

  /// RFC 4648 base32 in lowercase, without padding.
  static String base32(List<int> bytes) => _encode(bytes, 5, _base32);

  /// The bytes of [text] in base32, strictly: lowercase letters and 2 to 7 only, no padding, a length an encoder
  /// produces, and unused bits zero. Null for anything else.
  static Uint8List? fromBase32(String text) => _decode(text, 5, _base32);

  /// The 64 bytes of a signature as it travels: base64url without padding, 86 characters, unused bits zero. Null
  /// for anything else (padding, plain base64, another length).
  static Uint8List? signature(String text) => text.length == 86 ? _decode(text, 6, _base64Url) : null;

  /// [bytes] as digits of [width] bits each, the digits taken from [digits]. Bits that don't fill a last digit
  /// are followed by zeros.
  static String _encode(List<int> bytes, int width, String digits) {
    final out = StringBuffer();
    var buffer = 0;
    var bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | (b & 0xff);
      bits += 8;
      while (bits >= width) {
        bits -= width;
        out.writeCharCode(digits.codeUnitAt((buffer >> bits) & ((1 << width) - 1)));
      }
      buffer &= (1 << bits) - 1;
    }
    if (bits > 0) out.writeCharCode(digits.codeUnitAt((buffer << (width - bits)) & ((1 << width) - 1)));
    return out.toString();
  }

  /// Reads [text] as digits of [width] bits each, a digit being its place in [digits], into whole bytes. Bits
  /// left over must be fewer than a digit and zero.
  static Uint8List? _decode(String text, int width, String digits) {
    final total = text.length * width;
    if (total % 8 >= width) return null;
    final out = Uint8List(total >> 3);
    var buffer = 0;
    var bits = 0;
    var at = 0;
    for (var i = 0; i < text.length; i++) {
      final v = digits.indexOf(text[i]);
      if (v < 0) return null;
      buffer = (buffer << width) | v;
      bits += width;
      if (bits >= 8) {
        bits -= 8;
        out[at++] = (buffer >> bits) & 0xff;
        buffer &= (1 << bits) - 1;
      }
    }
    return buffer == 0 ? out : null;
  }

  /// True when [a] and [b] hold the same bytes.
  static bool same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
