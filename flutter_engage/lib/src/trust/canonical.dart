import 'dart:convert';

/// Reads canonical JSON, the one byte form of every signed document: the value is returned only when [text] is
/// exactly what a canonical writer writes for it. Any other spelling of the same data (white space, another key
/// order, a key twice, `\u` escapes, `1.0`, `1e2`, `-0`, a number too long to be exact) throws a
/// [FormatException], and so does text that isn't well-formed Unicode. So what a signer's rules looked at is,
/// character for character, what the app reads.
///
/// The text is read as JSON and then walked once more beside the value it gave: at every step the text must hold
/// exactly what the canonical form of that value is.
Object? readCanonical(String text) {
  final value = jsonDecode(text);
  final walk = _Walk(text)..value(value, 1);
  if (walk.at != text.length) walk.fail();
  return value;
}

/// The sign, the point and the zeros before a number's first digit that counts.
final RegExp _lead = RegExp(r'^-?0\.0*|[-.]');

class _Walk {
  _Walk(this.text);

  final String text;
  int at = 0;

  Never fail() => throw const FormatException();

  void take(String token) {
    if (!text.startsWith(token, at)) fail();
    at += token.length;
  }

  void value(Object? v, int depth) {
    if (v is String) {
      string(v, false);
    } else if (v is int) {
      // Whole numbers every platform holds exactly
      if (v > 9007199254740991 || v < -9007199254740991) fail();
      take('$v');
    } else if (v is double) {
      // A decimal has a part after the point, at most 15 digits that count, and no exponent
      final written = '$v';
      if (v == v.truncateToDouble() || written.contains('e') || written.replaceAll(_lead, '').length > 15) fail();
      take(written);
    } else if (v is List<Object?>) {
      if (depth > 32) fail();
      take('[');
      for (var i = 0; i < v.length; i++) {
        if (i > 0) take(',');
        value(v[i], depth + 1);
      }
      take(']');
    } else if (v is Map<Object?, Object?>) {
      if (depth > 32) fail();
      take('{');
      String? previous;
      for (final entry in v.entries) {
        final key = entry.key as String;
        if (previous != null) {
          // Each key once, in ascending order
          if (key.compareTo(previous) <= 0) fail();
          take(',');
        }
        previous = key;
        string(key, true);
        take(':');
        value(entry.value, depth + 1);
      }
      take('}');
    } else {
      take('$v');
    }
  }

  void string(String s, bool key) {
    take('"');
    for (var i = 0; i < s.length; i++) {
      final unit = s.codeUnitAt(i);
      // The only escapes: the two characters that must be escaped and the three control characters allowed
      final escape = '"\\\n\r\t'.indexOf(s[i]);
      if (escape >= 0) {
        take(const [r'\"', r'\\', r'\n', r'\r', r'\t'][escape]);
        continue;
      }
      if (unit < 0x20 || (key && unit > 0xd7ff)) fail();
      if (unit >= 0xd800 && unit <= 0xdfff) {
        // Half a character has no bytes of its own
        final next = i + 1 < s.length ? s.codeUnitAt(i + 1) : 0;
        if (unit > 0xdbff ? (i == 0 || (s.codeUnitAt(i - 1) & 0xfc00) != 0xd800) : (next & 0xfc00) != 0xdc00) fail();
      }
      if (at >= text.length || text.codeUnitAt(at) != unit) fail();
      at++;
    }
    take('"');
  }
}
