import 'dart:convert';
import 'dart:math';

import 'package:clikgate_engage/src/trust/canonical.dart';
import 'package:flutter_test/flutter_test.dart';

import 'signer.dart';
import 'support.dart';

bool reads(String text) {
  try {
    readCanonical(text);
    return true;
  } on FormatException {
    return false;
  }
}

/// The number rule as the published format words it: a whole number every platform holds exactly, or a decimal
/// of at most 15 digits that count and a size of at least 0.000001; no exponent, no zero at the end. The package
/// says the same through how a number prints; this is a second way of writing it, to hold the first against.
bool canonicalNumber(String literal) {
  if (!RegExp(r'^-?(0|[1-9][0-9]*)(\.[0-9]*[1-9])?$').hasMatch(literal)) return false;
  final unsigned = literal.startsWith('-') ? literal.substring(1) : literal;
  final point = unsigned.indexOf('.');
  if (point < 0) {
    if (unsigned == '0') return !literal.startsWith('-');
    return unsigned.length < 16 || (unsigned.length == 16 && unsigned.compareTo('9007199254740991') <= 0);
  }
  final whole = unsigned.substring(0, point);
  final fraction = unsigned.substring(point + 1);
  if (whole != '0') return whole.length + fraction.length <= 15;
  final zeros = fraction.length - fraction.replaceFirst(RegExp('^0+'), '').length;
  return zeros <= 5 && fraction.length - zeros <= 15;
}

void main() {
  final vectorsOf = vectors('canonical');

  test('canonical.json: every valid text reads, as the value it is the one writing of', () {
    final cases = listOf(vectorsOf['valid']);
    expect(cases.length, greaterThanOrEqualTo(16));
    for (final c in cases) {
      final name = c['name'] as String;
      final text = c['text'] as String;
      expect(canonical(c['value']), text, reason: name);
      expect(canonical(readCanonical(text)), text, reason: name);
    }
  });

  test('canonical.json: every other spelling is refused', () {
    final cases = listOf(vectorsOf['invalid']);
    expect(cases.length, greaterThanOrEqualTo(44));
    for (final c in cases) {
      expect(reads(c['text'] as String), isFalse, reason: c['name'] as String);
    }
  });

  test('canonical.json: a number is canonical exactly when the vectors say so', () {
    final cases = listOf(vectorsOf['numbers']);
    expect(cases.length, greaterThanOrEqualTo(30));
    for (final c in cases) {
      final literal = c['literal'] as String;
      expect(reads(literal), c['canonical'], reason: '"$literal"');
      expect(reads('{"a":[1,$literal]}'), c['canonical'], reason: '"$literal"');
      expect(canonicalNumber(literal), c['canonical'], reason: '"$literal"');
    }
  });

  test('canonical.json: bytes that are not text never become text, and a byte order mark is not part of a document', () {
    final cases = [...listOf(vectorsOf['invalid_bytes']), ...listOf(vectorsOf['byte_sizes'])];
    expect(cases.length, greaterThanOrEqualTo(6));
    for (final c in cases) {
      final name = c['name'] as String;
      final bytes = c.containsKey('byte') ? List<int>.filled(c['times'] as int, c['byte'] as int) : base64.decode(c['bytes_base64'] as String);
      String text;
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        // Never a text: a signed text is read as text before anything else, and this one can't be
        continue;
      }
      // What decoding leaves of a byte order mark is the character itself, at the start of the text
      final marked = bytes.length >= 3 && bytes[0] == 0xef && bytes[1] == 0xbb && bytes[2] == 0xbf;
      expect(marked, isTrue, reason: name);
      expect(reads('\u{feff}$text'), isFalse, reason: name);
    }
  });

  test('canonical.json: the largest text reads (the limit on its size is kept where the signed text is taken in)', () {
    final cases = listOf(vectorsOf['sizes']);
    expect(cases.length, greaterThanOrEqualTo(2));
    for (final c in cases) {
      final text = '"${(c['unit'] as String) * (c['times'] as int)}"';
      // The reader itself has no limit: seal_test.dart holds the limit with a signed document of each size
      expect(utf8.encode(text).length > 1048576, c['error'] == 'too_large', reason: c['name'] as String);
      expect(reads(text), isTrue, reason: c['name'] as String);
    }
  });

  test('a number is canonical exactly when the published rule says so, for many made-up numbers', () {
    final random = Random(20261201);
    String digits(int count) => [for (var i = 0; i < count; i++) random.nextInt(10)].join();
    T pick<T>(List<T> from) => from[random.nextInt(from.length)];
    var canonicalOnes = 0;
    for (var i = 0; i < 60000; i++) {
      var literal = pick(['', '', '-', '-', '+']);
      literal += pick(['0', '0', '${1 + random.nextInt(9)}${digits(random.nextInt(17))}', digits(1 + random.nextInt(4)), '${random.nextInt(100)}', '9007199254740991', '9007199254740992']);
      if (random.nextInt(4) > 0) {
        literal += '.${'0' * pick([0, 0, 0, 1, 2, 4, 5, 6, 7])}${digits(pick([0, 1, 1, 2, 3, 8, 14, 15, 16, 17]))}${pick(['', '', '', '0', '${1 + random.nextInt(9)}'])}';
      }
      if (random.nextInt(20) == 0) literal += pick(['e5', 'E5', 'e-3', '.', 'x', ' ']);
      final expected = canonicalNumber(literal);
      if (expected) canonicalOnes++;
      if (reads(literal) != expected || reads('{"a":[1,$literal]}') != expected) fail('$literal should ${expected ? '' : 'not '}be canonical');
    }
    expect(canonicalOnes, inInclusiveRange(5000, 40000));
  });

  group('for many made-up documents', () {
    final random = Random(42);
    const letters = ['a', 'b', 'z', 'A', '0', '_', '-', ' ', 'é', 'ẹ', '\u{301}', '₦', '🦁', '"', r'\', '\n', '\r', '\t', '/', '\u{7f}', '\u{2028}', '\u{feff}', '<', '&'];
    const keyLetters = ['a', 'b', 'c', 'z', 'A', '0', '1', '_', '-', 'é', '\u{d7ff}', '"', r'\', '\n'];
    String text(List<String> from, int most) => [for (var n = random.nextInt(most + 1); n > 0; n--) from[random.nextInt(from.length)]].join();
    Object? make(int depth) {
      switch (random.nextInt(depth > 3 ? 6 : 8)) {
        case 0:
          return null;
        case 1:
          return random.nextBool();
        case 2:
          return random.nextInt(2000001) - 1000000;
        case 3:
          // A decimal, carried as its text
          return {r'$decimal': '${random.nextBool() ? '-' : ''}${random.nextInt(100000)}.${random.nextInt(1000)}${1 + random.nextInt(9)}'};
        case 4:
        case 5:
          return text(letters, 12);
        case 6:
          return [for (var n = random.nextInt(4); n > 0; n--) make(depth + 1)];
      }
      return {for (var n = random.nextInt(4); n > 0; n--) text(keyLetters, 4): make(depth + 1)};
    }

    test('the one canonical writing reads, and reads back as itself', () {
      for (var i = 0; i < 3000; i++) {
        final written = canonical(make(0));
        expect(canonical(readCanonical(written)), written);
      }
    });

    test('white space, another key order, a key twice, an escape, a trailing zero: none of them reads', () {
      var tried = 0;
      for (var i = 0; i < 3000; i++) {
        final value = make(0);
        final written = canonical(value);
        expect(reads(' $written'), isFalse);
        expect(reads('$written\n'), isFalse);
        expect(reads('$written $written'), isFalse);
        expect(reads('$written,$written'), isFalse);
        // A document inside an object, with its keys the other way round and then with one of them twice
        final inner = written;
        expect(reads('{"a":$inner,"b":1}'), isTrue);
        expect(reads('{"b":1,"a":$inner}'), isFalse);
        expect(reads('{"a":$inner,"a":$inner}'), isFalse);
        expect(reads('{"a":$inner, "b":1}'), isFalse);
        expect(reads('{"a" :$inner}'), isFalse);
        expect(reads('[$inner,]'), isFalse);
        // The first letter of the first text, written as an escape
        final at = written.indexOf(RegExp('"[a-zA-Z]'));
        if (at >= 0) {
          final escaped = '${written.substring(0, at + 1)}\\u00${written.codeUnitAt(at + 1).toRadixString(16)}${written.substring(at + 2)}';
          expect(jsonDecode(escaped), jsonDecode(written));
          expect(reads(escaped), isFalse);
          tried++;
        }
        if (value is int) {
          expect(reads('$written.0'), isFalse);
          expect(reads('${written}e0'), isFalse);
          expect(reads('0$written'), isFalse);
        }
      }
      // The escape was tried on enough of them to mean something
      expect(tried, greaterThan(200));
    });
  });

  test('half a character is not text, wherever it stands', () {
    for (final text in ['"\u{d83e}"', '"\u{dd81}"', '"a\u{d83e}"', '"\u{dd81}a"', '"\u{dd81}\u{d83e}"', '["x","\u{d83e}x"]', '{"a":"\u{d83e}\u{d83e}\u{dd81}"}']) {
      expect(reads(text), isFalse, reason: jsonEncode(text));
    }
    expect(reads('"\u{d83e}\u{dd81}"'), isTrue);
    // Nor is one written as an escape, whole or half
    const escape = r'\u';
    expect(reads('"${escape}d83e"'), isFalse);
    expect(reads('"${escape}d83e${escape}dd81"'), isFalse);
    expect(jsonDecode('"${escape}d83e${escape}dd81"'), '\u{1f981}');
  });

  test('nesting stops at 32 levels, however long the text', () {
    for (final depth in [1, 31, 32]) {
      expect(reads('${'[' * depth}${']' * depth}'), isTrue);
      expect(reads('${'{"a":' * depth}1${'}' * depth}'), isTrue);
    }
    for (final depth in [33, 34, 1000, 100000]) {
      expect(reads('${'[' * depth}${']' * depth}'), isFalse);
      expect(reads('${'{"a":' * depth}1${'}' * depth}'), isFalse);
    }
  });
}
