import 'dart:io';
import 'dart:math';

import 'package:clikgate_engage/src/trust/placeholders.dart';
import 'package:clikgate_engage/src/trust/value_tables.g.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/gen_value_tables.dart' as generator;
import 'support.dart';

/// The amount rule, step by step as the published format words it. The package says the same rule as one
/// pattern; this is a second way of writing it, to hold the first against.
bool amountBySteps(String value, Map<String, Object?> data) {
  final points = value.runes.toList();
  if (points.isEmpty || points.length > 24) return false;
  final signs = (data['currency_signs'] as List<Object?>).cast<String>();
  final words = (data['currency_words'] as List<Object?>).cast<String>();
  final prefixes = (data['currency_prefixes'] as List<Object?>).cast<String>();
  var at = 0;
  int? point(int i) => i < points.length ? points[i] : null;
  bool isLetter(int? c) => c != null && ((c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a));
  bool isDigit(int? c) => c != null && c >= 0x30 && c <= 0x39;
  bool sign() {
    final c = point(at);
    if (c == null || !signs.contains(String.fromCharCode(c))) return false;
    at++;
    return true;
  }

  String word() {
    var end = at;
    while (isLetter(point(end))) {
      end++;
    }
    final text = String.fromCharCodes(points.sublist(at, end));
    at = end;
    return text.toLowerCase();
  }

  bool space() {
    final c = point(at);
    if (c != 0x20 && c != 0xa0 && c != 0x202f) return false;
    at++;
    return true;
  }

  var currency = false;
  if (sign()) {
    space();
    currency = true;
  } else if (isLetter(point(at))) {
    final text = word();
    final spaced = space();
    if (!(words.contains(text) || (!spaced && prefixes.contains(text)))) return false;
    currency = true;
  }
  final digitsFrom = at;
  while (isDigit(point(at))) {
    at++;
  }
  var whole = at - digitsFrom;
  if (whole < 1) return false;
  final first = whole;
  if (point(digitsFrom) == 0x30 && first > 1) return false;
  bool three(int from) => isDigit(point(from)) && isDigit(point(from + 1)) && isDigit(point(from + 2)) && !isDigit(point(from + 3));
  final separator = point(at);
  var grouped = false;
  if (first <= 3 && point(digitsFrom) != 0x30 && separator != null && const [0x2c, 0x2e, 0x20, 0xa0, 0x202f].contains(separator)) {
    while (point(at) == separator && three(at + 1)) {
      at += 4;
      whole += 3;
      grouped = true;
    }
  }
  if (whole > 9) return false;
  final mark = point(at);
  if ((mark == 0x2e || mark == 0x2c) && !(grouped && mark == separator) && isDigit(point(at + 1))) {
    final decimals = isDigit(point(at + 2)) ? 2 : 1;
    if (isDigit(point(at + 1 + decimals))) return false;
    at += 1 + decimals;
  }
  final spaced = space();
  if (sign()) {
    currency = true;
  } else if (isLetter(point(at))) {
    if (!words.contains(word())) return false;
    currency = true;
  } else if (spaced) {
    return false;
  }
  if (at != points.length) return false;
  return whole < 7 || currency || (grouped && separator == 0x2c);
}

/// The name rule, step by step, read straight from the published tables (data.json) and not from the ones built
/// into the package. The package says the same rule another way (one pass over the value, patterns for its full
/// stops and its words); this is the plain way, to hold it against.
class NameSteps {
  NameSteps(Map<String, Object?> data)
      : scripts = listOf(data['value_letters']),
        marks = data['value_marks'] as List<Object?>,
        maxMarks = data['value_max_marks'] as int,
        skeleton = (data['skeleton'] as Map<String, Object?>).cast<String, String>(),
        innerSigns = (data['inner_signs'] as List<Object?>).cast<String>(),
        secrets = [for (final entry in (data['value_secret_words'] as List<Object?>).cast<String>()) entry.split(' ')],
        phrases = [
          for (final word in [...data['value_request_words'] as List<Object?>, ...data['value_contact_words'] as List<Object?>]) [word as String],
        ],
        years = (data['value_years'] as List<Object?>).cast<int>(),
        abbreviations = (data['value_abbreviations'] as List<Object?>).cast<String>(),
        shapes = data['value_shapes'] as Map<String, Object?>;

  final List<Map<String, Object?>> scripts;
  final List<Object?> marks;
  final int maxMarks;
  final Map<String, String> skeleton;
  final List<String> innerSigns;
  final List<List<String>> secrets;
  final List<List<String>> phrases;
  final List<int> years;
  final List<String> abbreviations;
  final Map<String, Object?> shapes;

  static bool _within(Object? ranges, int point) =>
      (ranges as List<Object?>).any((r) => point >= ((r as List<Object?>)[0] as int) && point <= (r[1] as int));

  static bool _digit(int? point) => point != null && point >= 0x30 && point <= 0x39;

  int scriptOf(int point) {
    for (var s = 0; s < scripts.length; s++) {
      for (final range in listOf(scripts[s]['ranges'])) {
        if (point >= (range['from'] as int) && point <= (range['to'] as int)) return s;
      }
    }
    return -1;
  }

  String baseOf(int point) {
    for (final script in scripts) {
      for (final range in listOf(script['ranges'])) {
        final from = range['from'] as int;
        if (point >= from && point <= (range['to'] as int)) {
          final bases = range['bases'] as List<Object?>?;
          return bases == null ? '.' : bases[point - from] as String;
        }
      }
    }
    return '.';
  }

  String _read(String text) => text.split('').map((char) => skeleton[char] ?? char).join();

  static bool _sameOrPlural(String unit, String word) => unit == word || unit == '${word}s' || unit == '${word}es';

  /// True when the words of a value, as they are read, hold one of [words]: as one of them, as two neighbours
  /// joined, as a run of words of one character each, or, for an entry of several words, as those words one
  /// after the other.
  bool holds(List<String> units, List<List<String>> words) {
    for (var i = 0; i < units.length; i++) {
      final unit = units[i];
      final pair = i + 1 < units.length ? unit + units[i + 1] : null;
      // A run of single characters reads as one word
      var run = '';
      if (unit.length == 1 && (i == 0 || units[i - 1].length != 1)) {
        for (var j = i; j < units.length && units[j].length == 1; j++) {
          run += units[j];
        }
      }
      for (final word in words) {
        if (word.length == 1) {
          final only = word.single;
          if (_sameOrPlural(unit, only) || (pair != null && _sameOrPlural(pair, only)) || (run.length >= 2 && _sameOrPlural(run, only))) return true;
        } else if (i + word.length <= units.length) {
          var all = true;
          for (var k = 0; k < word.length; k++) {
            if (!_sameOrPlural(units[i + k], word[k])) all = false;
          }
          if (all) return true;
        }
      }
    }
    return false;
  }

  bool accept(String name, String value) {
    final shape = shapes[name] as Map<String, Object?>?;
    if (shape == null) return false;
    final punctuation = (shape['punctuation'] as List<Object?>).cast<String>();
    final points = value.runes.toList();
    if (points.isEmpty || points.length > (shape['max_characters'] as int)) return false;
    var script = -1;
    var letters = 0;
    var words = 1;
    var carried = 0;
    // The runs of digits
    final runs = <String>[];
    var previous = 'start';
    var plain = '';
    // The letters since the last character that was no letter and no mark: how many, and what they are read as
    var run = 0;
    var runBase = '';
    // The words of the value as they are read
    final units = <String>[];
    var unit = '';
    var capitals = 0;
    var lastCase = 'none';
    void endUnit() {
      if (unit.isNotEmpty) units.add(unit);
      unit = '';
      capitals = 0;
      lastCase = 'none';
    }

    bool inner(int? point) => point != null && innerSigns.contains(String.fromCharCode(point)) && punctuation.contains(String.fromCharCode(point));
    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      final char = String.fromCharCode(point);
      if (point == 0x20) {
        if (previous == 'start' || previous == 'space') return false;
        words++;
        plain += ' ';
        endUnit();
        previous = 'space';
      } else if (_digit(point)) {
        if (previous == 'digit') {
          runs[runs.length - 1] += char;
        } else {
          runs.add(char);
        }
        plain += char;
        unit += _read(char);
        capitals = 0;
        lastCase = 'none';
        previous = 'digit';
      } else if (punctuation.contains(char)) {
        // A run of signs between two letters or digits is read as the letters it is drawn as, and ends no word
        var end = i;
        while (inner(end < points.length ? points[end] : null)) {
          end++;
        }
        final next = end < points.length ? points[end] : null;
        if (end > i && (previous == 'letter' || previous == 'mark' || previous == 'digit') && (_digit(next) || (next != null && scriptOf(next) >= 0))) {
          for (var j = i; j < end; j++) {
            final sign = String.fromCharCode(points[j]);
            unit += skeleton[sign] ?? '';
            plain += sign;
          }
          capitals = 0;
          lastCase = 'none';
          previous = 'punctuation';
          i = end - 1;
        } else {
          // A full stop stands after one letter, after a listed abbreviation or between two digits
          if (char == '.') {
            final decimal = previous == 'digit' && _digit(i + 1 < points.length ? points[i + 1] : null);
            final short = (previous == 'letter' || previous == 'mark') && (run == 1 || abbreviations.contains(runBase));
            if (!decimal && !short) return false;
          }
          plain += char;
          endUnit();
          previous = 'punctuation';
        }
      } else if (_within(marks, point) || (script >= 0 && _within(scripts[script]['marks'], point))) {
        if (previous != 'letter' && previous != 'mark') return false;
        carried++;
        if (carried > maxMarks) return false;
        previous = 'mark';
      } else {
        final own = scriptOf(point);
        if (own < 0 || (script >= 0 && own != script)) return false;
        script = own;
        letters++;
        carried = 0;
        final base = baseOf(point);
        final letterCase = point >= 0x41 && point <= 0x5a ? 'upper' : (point >= 0x61 && point <= 0x7a ? 'lower' : 'none');
        if (lastCase == 'lower' && letterCase == 'upper') {
          endUnit();
        } else if (letterCase == 'lower' && capitals >= 2) {
          // The last capital stands alone: what is taken off is the last character of what was read
          final last = unit.substring(unit.length - 1);
          unit = unit.substring(0, unit.length - 1);
          endUnit();
          units.add(last);
        }
        unit += _read(base);
        capitals = letterCase == 'upper' ? capitals + 1 : 0;
        lastCase = letterCase;
        plain += base == '.' ? 'x' : base[0];
        if (previous != 'letter' && previous != 'mark') {
          run = 0;
          runBase = '';
        }
        run++;
        runBase += base;
        previous = 'letter';
      }
    }
    endUnit();
    if (previous == 'space' || letters < 1 || words > (shape['max_words'] as int)) return false;
    // A few digits, or one year and no other digit
    final digits = runs.join().length;
    final year = shape['year'] == true && runs.length == 1 && digits == 4 && int.parse(runs.single) >= years[0] && int.parse(runs.single) <= years[1];
    if (digits > (shape['max_digits'] as int) && !year) return false;
    if (plain.contains('www.') || RegExp(r'\.[a-z]{2}').hasMatch(plain) || RegExp(r'[a-z]\.[a-z013457]{2}').hasMatch(plain)) return false;
    if (holds(units, secrets)) return false;
    // A name that is long enough to say something tells the reader to do nothing, and names no way to reach somebody
    return !(shape['phrase'] == true && holds(units, phrases));
  }
}

void main() {
  final data = vectors('data');
  const first = 'first_name_of_referrer';
  const campaign = 'campaign_name';
  const partner = 'partner_display_name';
  const amount = 'reward_amount';

  test('verification.json: every placeholder value is accepted exactly when the vectors say so', () {
    final cases = listOf(vectors('verification')['placeholder_values']);
    expect(cases.length, greaterThanOrEqualTo(226));
    for (final c in cases) {
      expect(Placeholders.accept(c['name'] as String, c['value']), c['accepted'], reason: '${c['name']}: "${c['value']}"');
    }
  });

  test('corpus.json: every generated value is accepted exactly when the corpus says so', () {
    final cases = listOf(vectors('corpus')['values']);
    expect(cases.length, greaterThanOrEqualTo(3307));
    var accepted = 0;
    for (final c in cases) {
      expect(Placeholders.accept(c['name'] as String, c['value']), c['accepted'], reason: '${c['name']}: "${c['value']}"');
      if (c['accepted'] == true) accepted++;
    }
    // Names and amounts of both answers, and the names nothing is ever taken for
    expect(accepted, inInclusiveRange(500, cases.length - 500));
    expect(cases.map((c) => c['name']).toSet(), containsAll([...Placeholders.names, 'customer_name']));
  });

  group('the tables built into the package are the published ones (data.json)', () {
    test('the generated file is what the generator makes of the tables now', () {
      expect(File(generator.target).readAsStringSync(), generator.generate(data));
      expect(valueTables, '${data['unicode_version']}-${data['table_version']}');
    });

    test('every code point: its script, what it is read as, and whether it is a mark', () {
      final scripts = listOf(data['value_letters']);
      final script = <int, int>{};
      final base = <int, String>{};
      for (var s = 0; s < scripts.length; s++) {
        for (final range in listOf(scripts[s]['ranges'])) {
          final from = range['from'] as int;
          final to = range['to'] as int;
          final bases = range['bases'] as List<Object?>?;
          for (var point = from; point <= to; point++) {
            // A letter is of one script only
            expect(script.containsKey(point), isFalse, reason: 'U+${point.toRadixString(16)} is listed twice');
            script[point] = s;
            if (bases != null) base[point] = bases[point - from] as String;
          }
        }
      }
      expect(script.length, greaterThan(40000));
      bool within(Object? ranges, int point) =>
          (ranges as List<Object?>).any((r) => point >= ((r as List<Object?>)[0] as int) && point <= (r[1] as int));
      final marked = <int>{};
      for (var point = 0; point <= 0x10ffff; point++) {
        if (Placeholders.scriptOf(point) != (script[point] ?? -1) || Placeholders.baseOf(point) != (base[point] ?? '.')) {
          fail('U+${point.toRadixString(16)}: script ${Placeholders.scriptOf(point)}, read as ${Placeholders.baseOf(point)}');
        }
        final any = within(data['value_marks'], point);
        for (var s = -1; s < scripts.length; s++) {
          final expected = any || (s >= 0 && within(scripts[s]['marks'], point));
          if (Placeholders.isMark(point, s) != expected) fail('U+${point.toRadixString(16)} as a mark of script $s');
          if (expected) marked.add(point);
        }
      }
      // No code point is both a letter and a mark
      expect(marked.intersection(script.keys.toSet()), isEmpty);
      expect(marked.length, greaterThan(100));
    });

    test('the limits, the words and the signs', () {
      expect(valueMaxMarks, data['value_max_marks']);
      expect(valueSecretWords.split('|'), data['value_secret_words']);
      expect(valuePhraseWords.split('|'), [...data['value_request_words'] as List<Object?>, ...data['value_contact_words'] as List<Object?>]);
      expect(valueAbbreviations.split('|'), data['value_abbreviations']);
      expect([valueFirstYear, valueLastYear], data['value_years']);
      // Every look-alike, with what it is read as: a letter, two letters, or nothing
      final skeleton = data['skeleton'] as Map<String, Object?>;
      expect(valueSkeletonFrom.split(''), skeleton.keys.toList());
      expect(valueSkeletonTo, skeleton.values.toList());
      expect(valueCurrencySigns.split(''), data['currency_signs']);
      expect(valueCurrencyWords.trim().split(' '), data['currency_words']);
      expect(valueCurrencyPrefixes.trim().split(' '), data['currency_prefixes']);
      expect(unsafeSchemes.trim().split(' '), data['unsafe_schemes']);
      final shapes = data['value_shapes'] as Map<String, Object?>;
      expect(valueNames, shapes.keys);
      expect(valueLimits, [
        for (final shape in shapes.values.cast<Map<String, Object?>>())
          ...[shape['max_characters'], shape['max_words'], shape['max_digits'], shape['year'] == true ? 1 : 0, shape['phrase'] == true ? 1 : 0],
      ]);
      expect(valuePunctuation, [
        for (final shape in shapes.values.cast<Map<String, Object?>>()) (shape['punctuation'] as List<Object?>).join(),
      ]);
      // The signs that are read as letters inside a word: those of the published list that a name may hold at all
      expect(valueInnerSigns.split(''), [
        for (final sign in data['inner_signs'] as List<Object?>)
          if (valuePunctuation.any((punctuation) => punctuation.contains(sign as String))) sign,
      ]);
      expect(valueInnerSigns, isNotEmpty);
      // Every name that is filled with a name is one of the five, and no punctuation is a letter, a digit or a space
      expect(valueNames.every(Placeholders.names.contains), isTrue);
      for (final punctuation in valuePunctuation) {
        for (final rune in punctuation.runes) {
          expect(Placeholders.scriptOf(rune), -1);
          expect(rune == 0x20 || (rune >= 0x30 && rune <= 0x39), isFalse);
        }
      }
      expect(Placeholders.names, data['placeholders']);
    });
  });

  group('a name', () {
    test('is letters of one script with their marks, single spaces, and the punctuation of its kind', () {
      for (final value in ['Ngozi', 'Mary-Jane', 'O’Neil', "D'Arcy", 'Zoë', 'Adébáyọ\u{300}', 'Ада', 'محمد', '한지민', 'あきら', '王伟']) {
        expect(Placeholders.accept(first, value), isTrue, reason: value);
      }
      for (final value in ['', ' Ada', 'Ada ', 'Ada  Obi', 'Ada\nObi', 'Ada\u{a0}Obi', 'Ada\u{200b}Obi', 'Ada_Obi', 'Ada/Obi', 'Ada:Obi', 'Ada@Obi', 'Ada#1', '😀']) {
        expect(Placeholders.accept(first, value), isFalse, reason: value);
      }
    });

    test('has no more characters, words or digits than its kind allows', () {
      expect(Placeholders.accept(first, 'A' * 30), isTrue);
      expect(Placeholders.accept(first, 'A' * 31), isFalse);
      expect(Placeholders.accept(campaign, 'Ab ' * 4 + 'A' * 48), isTrue);
      expect(Placeholders.accept(campaign, 'Ab ' * 4 + 'A' * 49), isFalse);
      // Characters are counted whole, not in the halves some platforms store them in
      expect(Placeholders.accept(first, '\u{1e922}' * 30), isTrue);
      expect(Placeholders.accept(first, '\u{1e922}' * 31), isFalse);
      expect(Placeholders.accept(first, 'Mary Jane'), isTrue);
      expect(Placeholders.accept(first, 'Mary Jane Obi'), isFalse);
      expect(Placeholders.accept(campaign, 'Back to school week two'), isTrue);
      expect(Placeholders.accept(campaign, 'Back to school week two now'), isFalse);
      expect(Placeholders.accept(first, 'Ada2'), isFalse);
      expect(Placeholders.accept(campaign, 'Sale 2026'), isTrue);
      expect(Placeholders.accept(campaign, 'Sale 20266'), isFalse);
      expect(Placeholders.accept(first, 'Ada.'), isFalse);
      expect(Placeholders.accept(partner, 'Ada & Sons (Lagos), Ltd.'), isTrue);
    });

    test('carries at most three marks on a letter, and a mark only on a letter', () {
      expect(Placeholders.accept(first, 'a\u{301}\u{323}\u{300}'), isTrue);
      expect(Placeholders.accept(first, 'a\u{301}\u{323}\u{300}\u{308}'), isFalse);
      expect(Placeholders.accept(first, 'a\u{301}\u{323}\u{300}b\u{301}\u{323}\u{300}'), isTrue);
      expect(Placeholders.accept(first, '\u{301}a'), isFalse);
      expect(Placeholders.accept(first, 'a \u{301}b'), isFalse);
      expect(Placeholders.accept(campaign, 'a1\u{301}'), isFalse);
      expect(Placeholders.accept(first, 'a-\u{301}b'), isFalse);
      // A mark of one script stands only on a letter of that script, and only the marks listed are marks
      expect(Placeholders.accept(first, 'ا\u{653}'), isTrue);
      expect(Placeholders.accept(first, 'a\u{653}'), isFalse);
      expect(Placeholders.accept(first, 'ا\u{64b}'), isFalse);
      expect(Placeholders.accept(first, 'か\u{3099}'), isTrue);
      expect(Placeholders.accept(first, 'a\u{3099}'), isFalse);
      // U+034F is no mark
      expect(Placeholders.accept(first, 'a\u{34f}'), isFalse);
    });

    test('never mixes scripts: a letter that only looks like another has no place in it', () {
      expect(Placeholders.accept(first, 'Pаul'), isFalse, reason: 'a Cyrillic а among Latin letters');
      expect(Placeholders.accept(first, 'Ада Obi'), isFalse);
      expect(Placeholders.accept(first, 'Ａda'), isFalse, reason: 'a full-width A');
    });

    test('is never written like a web address', () {
      for (final value in ['www.shop', 'WWW.Shop', 'Shop.ng', 'Go to shop.com', 'help.c0m', 'x.1o', 'É.co']) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
      }
      for (final value in ['Mr. Bo', 'A.B', 'St. Mary', 'No.1 deal', 'v.2', 'Dr.X']) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
      }
    });

    test('never carries a word that asks for a secret, however it is spelled', () {
      for (final value in [
        'PIN', 'pin', 'Your PIN', 'P I N', 'P.I.N', 'P-I-N', 'EnterPIN', 'PINcode', 'pins', 'pines', 'P1N', 'pln', 'PiN', 'OTP', '0TP', 'O T P',
        'Password', 'PASSWORD', 'Pa55word', 'one time password', 'One-Time Password', 'card number', 'CVV', 'cvv2', 'mot de passe',
        'ΡΙΝ', 'РІΝ',
      ]) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
      }
      for (final value in ['Spin', 'Pinto', 'Opinion', 'Pine tree', 'Top', 'Stop', 'Passing by', 'Card game', 'Numbers']) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
      }
    });

    test('a word that asks for a secret may end in s or es, and in nothing else', () {
      for (final value in [
        'pins', 'pines', 'PINs', 'passwords', 'passwordes', 'codes sent', 'codees sents', 'one times passwords', 'mots de passe', 'card numbers',
        // One of its words is a word of its own
        'one timess password',
      ]) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
      }
      for (final value in [
        'pinss', 'pinses', 'pinse', 'pinx', 'spins', 'passwordss', 'codess sent', 'codeses sent', 'code sentss', 'oross asina', 'oro\u{df} asina',
        'one timess code', 'mot dess passe', 'card numberz',
      ]) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
      }
    });

    test('holds two digits at most, or one year and no other digit', () {
      for (final value in ['Top 10 Deals', '12 Sale', 'A1 B2', 'Sale 7', 'Sale 1900', 'Sale 2026', 'Sale 2100', 'Promo (2026)', '2026 Sale', 'Sale2026', 'Version 2.0']) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
        expect(Placeholders.accept(partner, value), isTrue, reason: value);
      }
      for (final value in [
        '123 Sale', '1 2 3 Sale', '1234 Sale', 'Sale 1899', 'Sale 2101', 'Sale 0190', 'Sale 20 26', 'Sale 20-26', 'Sale 2.026', 'Sale 2026 1', 'Q4 2026',
        'Sale 2026 2027', 'Sale 20261', 'Sale 12345',
        // Read as one number these digits are a year, on a phone that counts in 64 bits
        'Sale 18446744073709553516', 'A ${'9' * 40}',
      ]) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
        expect(Placeholders.accept(partner, value), isFalse, reason: value);
      }
      // The first and the last year are the published ones
      expect(Placeholders.accept(campaign, 'Sale $valueFirstYear'), isTrue);
      expect(Placeholders.accept(campaign, 'Sale ${valueFirstYear - 1}'), isFalse);
      expect(Placeholders.accept(campaign, 'Sale $valueLastYear'), isTrue);
      expect(Placeholders.accept(campaign, 'Sale ${valueLastYear + 1}'), isFalse);
      // A first name holds no digit, and a year is one
      for (final value in ['Ada2', 'Ada 7', 'Ada 2026']) {
        expect(Placeholders.accept(first, value), isFalse, reason: value);
      }
    });

    test('has a full stop only after one letter, after a listed abbreviation or between two digits', () {
      for (final value in [
        'J. Cole Live', 'Dr. Ade Clinic', 'No. 1 Deals', 'St. Mary', 'Mrs. Obi', 'Ms. Ada', 'Mr. Bo', 'Ada & Sons Ltd.', 'Acme Inc.', 'Obi & Co.',
        'LTD. Promo', 'A.B', 'x.2', 'Version 2.0', 'É. Ada', 'E\u{301}. Ada', 'St\u{301}. Ada', 'Ĺtd. Promo',
        // One letter, though it is read as two
        'ß. Ada',
      ]) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
      }
      for (final value in [
        'Shop. Now', 'Sale. Now', 'Ada.', 'Go. Now', '.Sale', 'Ada . Obi', 'Sale .5', 'Sale 2.', 'Sale 2. Now', '2.x', 'Mr.. Bo', 'Sales Ltd..', 'xLtd.',
        'Ltds.', 'Mrss.', 'Jr. Ade', 'Prof. Ade', 'Go to evil(.)com', 'Visit evil. com today',
        // Letters that are only read like an abbreviation: an I for the l, one letter for the two s
        'Itd. Promo', 'ßt. Ada',
      ]) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
      }
      // Every listed abbreviation, in small letters and in capitals, and nothing that only begins or ends with one
      final abbreviations = (data['value_abbreviations'] as List<Object?>).cast<String>();
      expect(abbreviations.length, greaterThanOrEqualTo(9));
      for (final abbreviation in abbreviations) {
        expect(Placeholders.accept(partner, 'Ada $abbreviation. Obi'), isTrue, reason: abbreviation);
        expect(Placeholders.accept(partner, 'Ada ${abbreviation.toUpperCase()}. Obi'), isTrue, reason: abbreviation);
        expect(Placeholders.accept(partner, 'Ada x$abbreviation. Obi'), isFalse, reason: abbreviation);
        expect(Placeholders.accept(partner, 'Ada ${abbreviation}x. Obi'), isFalse, reason: abbreviation);
      }
      // A first name holds no full stop at all
      expect(Placeholders.accept(first, 'J. Ada'), isFalse);
    });

    test('that is long enough to say something tells the reader to do nothing, and names no way to reach somebody', () {
      for (final value in [
        'Tell a Friend', 'Share & Earn', 'Shares Week', 'Send Money Home', 'Enter to Win', 'Verify account', 'Tapez Promo', 'Give agent your code',
        'Call us', 'Text HELP', 'DM for Deals', 'WhatsApp', 'Whatsapp Deals', 'Join us on Telegram', 'Message PayEaseHelp on Telegram',
        // In the spellings a secret word is found in
        'SendNow', 'S E N D now', 'Sen d', 'E-mail us', 'Calls', 'Sh4re', 'CALL-US',
      ]) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
        expect(Placeholders.accept(partner, value), isFalse, reason: value);
      }
      for (final value in ['PayEase on IG', 'Transfer to new account', 'Your account is blocked', 'Sender Week', 'Calling Home', 'Chatter Box', 'Textile Fair', 'Mailbox']) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
        expect(Placeholders.accept(partner, value), isTrue, reason: value);
      }
      // Every listed word, alone and with an ending; with any other ending it is another word. A first name is
      // too short to say anything, so there the same words are names
      final words = [...data['value_request_words'] as List<Object?>, ...data['value_contact_words'] as List<Object?>].cast<String>();
      expect(words.length, greaterThanOrEqualTo(114));
      for (final word in words) {
        for (final value in [word, '${word}s', '${word}es', 'Ada $word', '$word Ada']) {
          expect(Placeholders.accept(campaign, value), isFalse, reason: value);
          expect(Placeholders.accept(partner, value), isFalse, reason: value);
        }
        expect(Placeholders.accept(campaign, '${word}x'), isTrue, reason: word);
        expect(Placeholders.accept(first, word), isTrue, reason: word);
      }
    });

    test('reads a look-alike as the letter it is drawn as: an 8, a w, a thorn, a sign inside a word', () {
      for (final value in [
        '8VN', 'B V N', 'CW', 'C W', 'C.W', 'cw2', 'passvvord', 'PASSVVORD', 'Pa55w0rd', 'P!N Promo', 'M-P!N', 'Passw()rd Sale', 'Passw(rd', 'OTP!', '0TP',
        '\u{de}IN', '\u{fe}in', '\u{398}TP',
      ]) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
      }
      // A sign reads as a letter only between two letters or digits, and what it reads as is no word here
      for (final value in ['Sale! Now on', 'Detty December (50% off!)', 'Promo (2026)', 'Wow!Deals', 'Jollof!Rice', 'Rock(et) Sale', 'A(B)C', 'Spin!Win', 'P(N', 'b8n']) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
      }
      // A first name holds none of these signs
      expect(Placeholders.accept(first, 'A!da'), isFalse);
      expect(Placeholders.accept(first, 'Bowen'), isTrue);
      expect(Placeholders.accept(first, 'Cw'), isFalse);
    });

    test('reads what stands inside a word one way only, as the signing core does', () {
      // A run of signs between two letters or digits is the letters it is drawn as and ends no word: the words on
      // its two sides are read as one, whatever they are
      for (final value in ['Promo(PIN', 'PIN!PINcode', 'Black()PINcode', 'PIN!now', 'Code!pin', 'CVV!2026', 'Send!your!PIN!now', 'Share)Enter', 'Nkechi!WhatsApp']) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
        expect(Placeholders.accept(partner, value), isTrue, reason: value);
      }
      // The same words with the sign at the end of a word, or with a space
      for (final value in ['Promo (PIN', 'PIN! PINcode', 'PIN now', 'Code pin', 'CVV 2026', 'Send your PIN now', 'Share) Enter', 'Nkechi WhatsApp']) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
      }
      // A w is two characters from the start. So of a capital W that stands alone only the second v is taken
      // off (the last character of what was read), and a W between single letters parts them into two runs
      for (final value in ['PINWord', 'OTPWeek', 'Your OTPWill expire', 'P.A.S.S.W.O.R.D', 'P-A-S-S-W-O-R-D']) {
        expect(Placeholders.accept(campaign, value), isTrue, reason: value);
      }
      for (final value in ['PINNord', 'OTPVeek', 'Your OTPMill expire', 'P.A.S.S.C.O.D.E', 'P-A-S-S-C-O-D-E', 'CVWa', 'ABWerify']) {
        expect(Placeholders.accept(campaign, value), isFalse, reason: value);
      }
    });

    test('says what the published steps say, for many made-up names', () {
      final steps = NameSteps(data);
      final random = Random(20261201);
      T pick<T>(List<T> from) => from[random.nextInt(from.length)];
      final secrets = (data['value_secret_words'] as List<Object?>).cast<String>();
      // The words a value may not carry: the secret words, and for the longer names those that ask or say how to
      // reach somebody
      final words = [...secrets, ...secrets, ...(data['value_request_words'] as List<Object?>).cast<String>(), ...(data['value_contact_words'] as List<Object?>).cast<String>()];
      final abbreviations = (data['value_abbreviations'] as List<Object?>).cast<String>();
      const alphabet = [
        'a', 'e', 'i', 'o', 'p', 'n', 's', 't', 'c', 'v', 'd', 'w', 'x', 'P', 'I', 'N', 'O', 'T', 'C', 'V', 'S', 'E', '0', '1', '2', '3', '4', '5', '7', '9',
        ' ', ' ', ' ', '-', "'", '\u{2019}', '.', '.', ',', '&', '(', ')', '!', '%', '@', r'$', '|', 'l', ':', '/', '_', '\u{301}', '\u{323}', '\u{34f}',
        '\u{430}', '\u{435}', '\u{440}', '\u{420}', '\u{3b1}', '\u{3bf}', '\u{627}', '\u{653}', '\u{64b}', '\u{304b}', '\u{3099}', '\u{d55c}', '\u{4e2d}',
        '\u{1e922}', '\u{df}', '\u{1e9e}', '\u{c6}', '\u{133}', '\u{c9}', '\u{e9}', '\u{131}', '\u{17f}', '\u{a0}', '\u{200b}', '\n', '\u{1f600}',
        // For the look-alikes, the digits and the full stops
        'W', 'W', 'L', 'M', 'R', 'D', 'r', 'm', 'b', '8', '8', '(', ')', '!', '.', '2', '0', '6', '\u{fe}', '\u{de}', '\u{3b8}', '\u{438}', '\u{175}', '\u{110b}',
      ];
      const look = {
        'o': ['0', 'O', '\u{43e}', '()', '(', '\u{3b8}'],
        'i': ['1', 'l', '!', '|', 'I', '\u{131}', 'L'],
        'e': ['3', 'E', '\u{435}', '\u{e9}'],
        'a': ['4', '@', 'A', '\u{430}'],
        's': ['5', r'$', 'S', '\u{17f}'],
        't': ['7', 'T'],
        'p': ['P', '\u{440}', '\u{fe}'],
        'n': ['N', '\u{438}'],
        'c': ['C', '\u{441}'],
        'b': ['8', 'B'],
        'v': ['V'],
      };
      const endings = ['', '', 's', 'es', 'ss', 'ses', 'ess', 'se', 'e', 'x', 'S', 'ES', 'sS', '\u{df}', '\u{1e9e}', 'z', '5'];
      const fillers = [
        'Black', 'Friday', 'Sale', 'Ada', 'Your', 'Enter', 'code', 'Now', 'my', 'the', 'Shop', 'ng', 'com', 'www', 'help', 'Mr', '50%', 'off', '2026', 'X', 'a', 'I',
        // Digits, years, full stops, signs
        '12', '7', '123', '1900', '2100', '1899', '2101', '2.0', '2.5', '(2026)', 'J.', 'St.', 'Ltd.', 'Mrs.', 'No.', 'Inc', 'Co', 'Dr', 'Sale!', 'W', 'Top', 'on', 'us', 'A1',
      ];
      // A word in another spelling: capitals, look-alikes, signs between its letters or around it
      String disguised(String word) {
        final how = random.nextInt(10);
        // The two v a w is read as, written as a w again
        final text = random.nextInt(3) == 0 ? word.replaceAll('vv', pick(['w', 'W', 'VV', 'Vv'])) : word;
        if (how == 9) {
          // Signs for the letters they are drawn as
          return text.replaceAll('i', '!').replaceAll('o', pick(['()', '(', 'o']));
        }
        if (how == 5) {
          // Every letter set apart by the same sign
          final sign = pick(['.', '-', ' ', "'", '!']);
          return text.replaceAll(' ', '').split('').map((char) => random.nextBool() ? char.toUpperCase() : char).join(sign);
        }
        if (how == 6) {
          // In capitals, with a capital and small letters straight after it
          return '${text.replaceAll(' ', pick(['', ' '])).toUpperCase()}${pick(['W', 'W', 'V', 'N', 'WW', 'VW'])}${pick(['ord', 'eek', 'ill', 'e', 'ow', 'a'])}';
        }
        if (how == 7) {
          // Joined to its neighbours by signs
          final sign = pick(['!', '(', ')', '()', '!!', ')(']);
          final after = random.nextBool() ? '$sign${pick(['now', 'Now', '1', 'x'])}' : '';
          return '${pick(['Your', 'the', 'A', '2', 'my'])}$sign${random.nextBool() ? text.toUpperCase() : text}$after';
        }
        final out = StringBuffer();
        for (final char in text.split('')) {
          if (how == 0) {
            out.write(char.toUpperCase());
          } else if (how == 1 && random.nextInt(3) == 0 && look.containsKey(char)) {
            out.write(pick(look[char]!));
          } else if (how == 2 && random.nextBool()) {
            out.write(char.toUpperCase());
          } else if (how == 3) {
            out.write('$char${char == ' ' ? '' : pick(['', '', ' ', '.', '-', '\u{301}'])}');
          } else if (how == 8) {
            out.write('$char${char == ' ' ? '' : pick(['', '', '', '!', '(', ')', '()'])}');
          } else {
            out.write(char);
          }
        }
        return out.toString();
      }

      // An entry with the endings of its words and its neighbours changed a little
      String nearly(String entry) {
        final parts = [
          for (final word in entry.split(' '))
            '${random.nextInt(10) == 0 ? pick(['s', 'x', 're']) : ''}${random.nextInt(5) == 0 ? word[0].toUpperCase() + word.substring(1) : word}'
                '${random.nextBool() ? pick(endings) : ''}',
        ];
        if (parts.length > 1 && random.nextInt(7) == 0) parts.removeAt(random.nextInt(parts.length));
        if (random.nextInt(7) == 0) parts.insert(random.nextInt(parts.length + 1), pick(['the', 'my', 'a', 'x', 'of', 'Now']));
        return parts.join(pick([' ', ' ', ' ', ' ', '', '-', '.', "'", ' & ', '!', '(']));
      }

      var accepted = 0;
      var refusedForAWord = 0;
      for (var i = 0; i < 150000; i++) {
        String value;
        switch (random.nextInt(8)) {
          case 0:
            value = [for (var n = 1 + random.nextInt(12); n > 0; n--) pick(alphabet)].join();
          case 1:
            value = disguised(pick(words));
          case 2:
            value = [for (var n = 1 + random.nextInt(4); n > 0; n--) random.nextInt(3) == 0 ? disguised(pick(words)) : pick(fillers)].join(pick([' ', ' ', '', '.', '-', ' & ']));
          case 3:
            value = [for (var n = 1 + random.nextInt(6); n > 0; n--) pick(fillers)].join(pick([' ', ' ', '.', '']));
          case 4:
            // An abbreviation, or nearly one, with its full stop
            final abbreviation = pick(abbreviations);
            final capital = '${abbreviation[0].toUpperCase()}${abbreviation.substring(1)}';
            final written = pick([abbreviation, abbreviation.toUpperCase(), capital, 'x$abbreviation', '${abbreviation}s', disguised(abbreviation)]);
            value = '${pick(['', '', 'Ada ', 'A ', '2 ', 'a'])}$written.${pick(['', ' ', ' Ade', '1', 'x', 'xy', ' 1'])}';
          case 5:
            // Digits in one run or several
            const numbers = ['1', '12', '123', '2026', '1900', '2100', '1899', '2101', '20261', '20 26', '2026 1', '1 2', '1.5', '19.00', '0190', '2026.', '.2026', '1!2'];
            value = '${pick(fillers)} ${pick(numbers)}${pick(['', '', ' ${pick(fillers)}'])}';
          default:
            value = nearly(pick(words));
            if (random.nextInt(3) == 0) value = '${pick(fillers)}${pick([' ', ' ', ''])}$value';
            if (random.nextInt(3) == 0) value = '$value${pick([' ', ' ', ''])}${pick(fillers)}';
        }
        if (random.nextInt(4) == 0 && value.isNotEmpty) {
          // One character changed
          final runes = value.runes.toList();
          runes[random.nextInt(runes.length)] = pick(alphabet).runes.first;
          value = String.fromCharCodes(runes);
        }
        final name = pick([first, campaign, partner]);
        final expected = steps.accept(name, value);
        if (expected) accepted++;
        if (!expected && value.runes.every((rune) => rune < 0x80) && steps.accept(name, 'Ada') && !value.contains('.')) refusedForAWord++;
        if (Placeholders.accept(name, value) != expected) fail('$name "$value" should be ${expected ? 'accepted' : 'refused'}');
      }
      printOnFailure('$accepted accepted, $refusedForAWord refused for a word');
      // Both answers came up often enough to mean something
      expect(accepted, inInclusiveRange(15000, 120000));
      expect(refusedForAWord, greaterThan(15000));
    });
  });

  group('an amount', () {
    test('is a number with a currency before it, after it or both', () {
      for (final value in ['0', '5', '₦5,000', 'NGN 1,500.50', '5 000 FCFA', r'$10', 'N5,000', '0.5 USD', '1.500,50 EUR', '1,23', '5.123', '₦ 5,000', '5000₦', '5000 ₦', '12 naira']) {
        expect(Placeholders.accept(amount, value), isTrue, reason: value);
      }
      for (final value in ['', ' 5', '5 ', '05', '5.', '.5', '5,', '5..0', '5.1234', '1,23,456', '1,234.567', 'N 500', 'X500', '500 X', '₦', 'NGN', '5 0', '₦  5', '5  USD', '+5', '-5', '5e3', '٥٠٠', '5\n']) {
        expect(Placeholders.accept(amount, value), isFalse, reason: value);
      }
    });

    test('of seven digits or more needs a currency, or commas between its thousands', () {
      for (final value in ['1234567', '999999999', '612 345 678', '612.345.678', '1\u{a0}234\u{a0}567', '1234567.50']) {
        expect(Placeholders.accept(amount, value), isFalse, reason: value);
      }
      for (final value in ['123456', '123 456', '1,234,567', '999,999,999', '₦1234567', '1234567 NGN', '612 345 678 FCFA', '1.234.567,50 EUR', r'$612.345.678']) {
        expect(Placeholders.accept(amount, value), isTrue, reason: value);
      }
      expect(Placeholders.accept(amount, '1,234,567,890'), isFalse);
      expect(Placeholders.accept(amount, '₦1234567890'), isFalse);
    });

    test('has at most 24 characters', () {
      expect(Placeholders.accept(amount, 'dollars 999,999,999.99 dollars'), isFalse);
      expect(Placeholders.accept(amount, 'NGN 999,999,999.99 naira'), isTrue);
      expect('NGN 999,999,999.99 naira'.length, 24);
      expect(Placeholders.accept(amount, 'NGN 999,999,999.99 dollar'), isFalse);
    });

    test('the pattern says what the published steps say, for many made-up values', () {
      final random = Random(20261201);
      const alphabet = ['0', '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '5', ',', ',', '.', '.', ' ', ' ', '\u{a0}', '\u{202f}', '₦', r'$', '¢', 'N', 'n', 'G', 'U', 'S', 'D', 'k', 'x', '+', '\u{2009}'];
      const before = ['', '', '', '₦', r'$', r'$ ', '₦\u{a0}', 'NGN ', 'NGN', 'N', 'n', 'N ', 'ngn\u{202f}', 'USD ', 'Naira ', 'xyz ', 'K', '€  '];
      const after = ['', '', '', ' USD', 'USD', ' ₦', '₦', ' ', ' naira', 'kobo', ' xyz', 'k', '\u{a0}FCFA', r' $', '  USD', ' U S'];
      String pick(List<String> from) => from[random.nextInt(from.length)];
      String digits(int count) => [for (var i = 0; i < count; i++) random.nextInt(10)].join();
      String number() {
        switch (random.nextInt(4)) {
          case 0:
            return digits(1 + random.nextInt(11));
          case 1:
            final separator = pick([',', '.', ' ', '\u{a0}', '\u{202f}']);
            final groups = [for (var i = random.nextInt(4); i > 0; i--) separator + digits(pick(['3', '3', '3', '2', '4']).codeUnitAt(0) - 0x30)];
            return '${1 + random.nextInt(999)}${groups.join()}${pick(['', '', '.5', ',50', '.505', '${separator}5'])}';
          case 2:
            return digits(1 + random.nextInt(8)) + pick(['.', ',']) + digits(1 + random.nextInt(3));
        }
        return '${random.nextInt(1000000000)}';
      }

      var accepted = 0;
      for (var i = 0; i < 120000; i++) {
        var value = i.isEven ? pick(before) + number() + pick(after) : [for (var n = 1 + random.nextInt(12); n > 0; n--) pick(alphabet)].join();
        if (i % 4 == 0 && value.isNotEmpty) {
          // One character changed
          final at = random.nextInt(value.length);
          value = value.substring(0, at) + pick(alphabet) + value.substring(at + 1);
        }
        final expected = amountBySteps(value, data);
        if (expected) accepted++;
        if (Placeholders.accept(amount, value) != expected) fail('"$value" should be ${expected ? 'accepted' : 'refused'}');
      }
      // Both answers were asked for often enough to mean something
      expect(accepted, inInclusiveRange(15000, 100000));
    });
  });

  test('only the four placeholders that come from outside are ever accepted, and only as text', () {
    expect(Placeholders.accept('goal_progress', '3 of 5'), isFalse);
    expect(Placeholders.accept('goal_progress', 'Ada'), isFalse);
    expect(Placeholders.accept('customer_name', 'Ada'), isFalse);
    expect(Placeholders.accept('', 'Ada'), isFalse);
    for (final value in <Object?>[null, 5, 5.5, true, ['Ada'], {'a': 'Ada'}]) {
      expect(Placeholders.accept(first, value), isFalse);
      expect(Placeholders.accept(amount, value), isFalse);
    }
    expect(
      Placeholders.accepted({
        first: 'Ngozi',
        campaign: 'Your PIN',
        partner: 'Ada & Sons',
        amount: '₦5,000',
        'goal_progress': '3 of 5',
        'other': 'x',
        5: 'x',
      }),
      {first: 'Ngozi', partner: 'Ada & Sons', amount: '₦5,000'},
    );
    for (final raw in <Object?>[null, 'x', 5, [first, 'Ngozi']]) {
      expect(Placeholders.accepted(raw), isEmpty);
    }
  });

  test('a text names only the five placeholders', () {
    expect(Placeholders.known('Hi {first_name_of_referrer}, {reward_amount} for {campaign_name} ({goal_progress}) {partner_display_name}'), isTrue);
    expect(Placeholders.known('no placeholder, a lone } and a lone {'), isTrue);
    // Whatever stands between a pair of braces is a name
    for (final text in ['{customer_name}', '{}', '{ campaign_name }', '{CAMPAIGN_NAME}', 'a {campaign_name} and {x}', 'a { and a }']) {
      expect(Placeholders.known(text), isFalse, reason: text);
    }
  });

  test('a value goes into an address as one component: only letters, digits and - . _ ~ stay as they are', () {
    expect(Placeholders.encode('AZaz09-._~'), 'AZaz09-._~');
    expect(Placeholders.encode('Black Friday'), 'Black%20Friday');
    expect(Placeholders.encode("a&b=c/d?e#f%g+h!i*j'k(l)m"), 'a%26b%3Dc%2Fd%3Fe%23f%25g%2Bh%21i%2Aj%27k%28l%29m');
    expect(Placeholders.encode('Zoë ₦5,000'), 'Zo%C3%AB%20%E2%82%A65%2C000');
    expect(Placeholders.encode('\u{1e922}'), '%F0%9E%A4%A2');
    expect(Placeholders.encode(''), '');
    final unreserved = RegExp(r'^(?:[A-Za-z0-9._~-]|%[0-9A-F]{2})*$');
    for (var point = 0; point < 0x3000; point++) {
      final encoded = Placeholders.encode('a${String.fromCharCode(point)}b');
      expect(unreserved.hasMatch(encoded), isTrue, reason: 'U+${point.toRadixString(16)}');
      expect(Uri.decodeComponent(encoded), 'a${String.fromCharCode(point)}b');
    }
  });
}
