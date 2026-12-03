// Writes lib/src/trust/value_tables.g.dart from the published tables (shared/signing/data.json at the root of the
// repository): which letters a value that fills a placeholder may hold, what each is read as, the words such a
// value may not carry, the few digits and full stops it may hold, and the schemes no app link is ever on. The app
// decides with these tables alone, never with the platform's own Unicode data, so a value gets the same answer on
// every phone and in the signing core.
//
//   dart tool/gen_value_tables.dart            write the file
//   dart tool/gen_value_tables.dart --check    fail when the file isn't what the tables give (after a sync)
//
// Run from the package folder.
import 'dart:convert';
import 'dart:io';

const String source = '../shared/signing/data.json';
const String target = 'lib/src/trust/value_tables.g.dart';

String quoted(String text) {
  final out = StringBuffer("'");
  for (final rune in text.runes) {
    if (rune == 0x27 || rune == 0x5c || rune == 0x24) {
      out.write('\\${String.fromCharCode(rune)}');
    } else if (rune >= 0x20 && rune < 0x7f) {
      out.writeCharCode(rune);
    } else {
      out.write('\\u{${rune.toRadixString(16)}}');
    }
  }
  return '$out\'';
}

/// A long text literal as several short ones, one a line.
String wrapped(String text, [int width = 60]) {
  final runes = text.runes.toList();
  final lines = <String>[];
  for (var at = 0; at < runes.length; at += width) {
    lines.add('    ${quoted(String.fromCharCodes(runes.sublist(at, at + width > runes.length ? runes.length : at + width)))}');
  }
  return lines.isEmpty ? "    ''" : lines.join('\n');
}

String numbers(List<int> values) {
  final lines = <String>[];
  for (var at = 0; at < values.length; at += 15) {
    lines.add('  ${values.sublist(at, at + 15 > values.length ? values.length : at + 15).join(', ')},');
  }
  return lines.join('\n');
}

String generate(Map<String, Object?> data) {
  final scripts = (data['value_letters'] as List<Object?>).cast<Map<String, Object?>>();
  final letters = <int>[];
  final marks = <int>[];
  final keys = StringBuffer();
  final bases = StringBuffer();
  final pairs = <String>[];
  var last = -1;
  final sparse = <int, String>{};
  for (var script = 0; script < scripts.length; script++) {
    for (final range in (scripts[script]['ranges'] as List<Object?>).cast<Map<String, Object?>>()) {
      final from = range['from'] as int;
      final to = range['to'] as int;
      letters.addAll([from, to, script]);
      final list = range['bases'] as List<Object?>?;
      if (list == null) continue;
      if (list.length != to - from + 1) throw StateError('a range of ${scripts[script]['script']} has the wrong number of bases');
      for (var i = 0; i < list.length; i++) {
        final base = list[i] as String;
        if (base != '.') sparse[from + i] = base;
      }
    }
    for (final range in (scripts[script]['marks'] as List<Object?>).cast<List<Object?>>()) {
      marks.addAll([range[0] as int, range[1] as int, script]);
    }
  }
  for (final range in (data['value_marks'] as List<Object?>).cast<List<Object?>>()) {
    marks.addAll([range[0] as int, range[1] as int, -1]);
  }
  for (final point in sparse.keys.toList()..sort()) {
    final base = sparse[point]!;
    if (point <= last || point > 0xffff || point >= 0xd800 && point <= 0xdfff) {
      throw StateError('a letter with a reading outside the first plane, or out of order: $point');
    }
    last = point;
    keys.writeCharCode(point);
    if (base.length == 1) {
      if (!RegExp(r'^[a-z]$').hasMatch(base)) throw StateError('a reading that is not a letter: $base');
      bases.write(base);
    } else {
      if (!RegExp(r'^[a-z]{2}$').hasMatch(base)) throw StateError('a reading that is not one or two letters: $base');
      if (!pairs.contains(base)) pairs.add(base);
      if (pairs.length > 10) throw StateError('more two-letter readings than a digit can name');
      bases.write(pairs.indexOf(base));
    }
  }
  final skeleton = (data['skeleton'] as Map<String, Object?>).cast<String, String>();
  skeleton.forEach((from, to) {
    // One character, read as a letter, as two letters or as nothing
    if (from.length != 1 || !RegExp(r'^[a-z]*$').hasMatch(to)) throw StateError('a look-alike that is not one character read as letters: $from');
    // Only a sign is read as nothing: a letter or a digit always leaves something in what is read
    if (to.isEmpty && RegExp(r'[A-Za-z0-9]').hasMatch(from)) throw StateError('a letter or a digit that is read as nothing: $from');
  });
  final signs = (data['currency_signs'] as List<Object?>).cast<String>();
  for (final sign in signs) {
    // They are written into a pattern as a set of characters
    if (sign.length != 1 || r'\]^-'.contains(sign)) throw StateError('a currency sign a set of characters cannot hold: $sign');
  }
  final schemes = (data['unsafe_schemes'] as List<Object?>).cast<String>();
  for (final scheme in schemes) {
    if (!RegExp(r'^[a-z][a-z0-9+.-]*$').hasMatch(scheme)) throw StateError('a scheme that is not written as one: $scheme');
  }
  final shapes = (data['value_shapes'] as Map<String, Object?>).cast<String, Map<String, Object?>>();
  final limits = <String>[];
  final punctuation = <String>[];
  for (final shape in shapes.values) {
    final year = shape['year'];
    final phrase = shape['phrase'];
    if (year is! bool || phrase is! bool) throw StateError('a shape that does not say whether it holds a year or a phrase');
    limits.add('  ${shape['max_characters']}, ${shape['max_words']}, ${shape['max_digits']}, ${year ? 1 : 0}, ${phrase ? 1 : 0},');
    punctuation.add((shape['punctuation'] as List<Object?>).join());
  }
  // The signs that are read as letters inside a word: those a name may hold at all. They stand in the reading of
  // a value until it is known what follows them, and in a pattern as a set of characters
  final inner = (data['inner_signs'] as List<Object?>).cast<String>().where((sign) => punctuation.any((list) => list.contains(sign))).toList();
  if (inner.isEmpty) throw StateError('no sign is read as a letter inside a word: the reading of a value is written for some');
  for (final sign in inner) {
    if (sign.length != 1 || RegExp(r'[a-z0-9.| \\\]^-]').hasMatch(sign) || !skeleton.containsKey(sign)) {
      throw StateError('a sign inside a word that the reading of a value cannot hold: $sign');
    }
  }
  final years = (data['value_years'] as List<Object?>).cast<int>();
  if (years.length != 2 || years[0] < 1000 || years[1] > 9999 || years[0] > years[1]) throw StateError('years that are not four digits');
  final abbreviations = (data['value_abbreviations'] as List<Object?>).cast<String>();
  for (final abbreviation in abbreviations) {
    // They are compared with a name written one character for each letter, where `x` also stands for a letter that
    // is read as two letters or as none: so none of them may hold an `x`, or two letters that one letter is read as
    if (!RegExp(r'^[a-wyz]+$').hasMatch(abbreviation) || pairs.any(abbreviation.contains)) {
      throw StateError('an abbreviation that cannot be compared one character for each letter: $abbreviation');
    }
  }
  final phrases = [...(data['value_request_words'] as List<Object?>).cast<String>(), ...(data['value_contact_words'] as List<Object?>).cast<String>()];
  for (final word in phrases) {
    if (!RegExp(r'^[a-z0-9]+$').hasMatch(word)) throw StateError('a word that is not letters and digits: $word');
  }
  final words = (data['currency_words'] as List<Object?>).cast<String>();
  final prefixes = (data['currency_prefixes'] as List<Object?>).cast<String>();
  for (final word in [...words, ...prefixes]) {
    if (!RegExp(r'^[a-z]+$').hasMatch(word)) throw StateError('a currency word that is not lowercase letters: $word');
  }
  final secrets = (data['value_secret_words'] as List<Object?>).cast<String>();
  for (final secret in secrets) {
    // They are written into a pattern, with `|` between them
    if (!RegExp(r'^[a-z0-9]+( [a-z0-9]+)*$').hasMatch(secret)) throw StateError('a word that is not letters, digits and single spaces: $secret');
  }
  for (final word in [...secrets, ...phrases]) {
    // The words are published as they are compared: with every look-alike read already
    if (word.split('').any(skeleton.containsKey)) throw StateError('a word that holds a look-alike: $word');
  }
  final out = StringBuffer()
    ..writeln('// GENERATED by tool/gen_value_tables.dart from shared/signing/data.json. Do not edit: sync the tables and')
    ..writeln('// run the tool again.')
    ..writeln()
    ..writeln('/// The Unicode version and the version of the tables this file was made from.')
    ..writeln("const String valueTables = '${data['unicode_version']}-${data['table_version']}';")
    ..writeln()
    ..writeln('/// The letters a value may hold: first code point, last code point and script, for every run.')
    ..writeln('const List<int> valueLetters = [\n${numbers(letters)}\n];')
    ..writeln()
    ..writeln('/// The marks a letter may carry: first, last, and the script they belong to (-1: any).')
    ..writeln('const List<int> valueMarks = [\n${numbers(marks)}\n];')
    ..writeln()
    ..writeln('/// The most marks one letter carries.')
    ..writeln('const int valueMaxMarks = ${data['value_max_marks']};')
    ..writeln()
    ..writeln('/// The letters that are read as a Latin letter or two, in order, and what each is read as: a letter, or a')
    ..writeln('/// digit that names an entry of [valueBasePairs]. Every other letter has no Latin reading.')
    ..writeln('const String valueBaseKeys =\n${wrapped(keys.toString())};')
    ..writeln('const String valueBases =\n${wrapped(bases.toString(), 100)};')
    ..writeln('const List<String> valueBasePairs = [${pairs.map(quoted).join(', ')}];')
    ..writeln()
    ..writeln('/// Characters that are read as what they look like, and what each is read as: a letter, two letters, or')
    ..writeln('/// nothing.')
    ..writeln('const String valueSkeletonFrom = ${quoted(skeleton.keys.join())};')
    ..writeln('const List<String> valueSkeletonTo = [${skeleton.values.map(quoted).join(', ')}];')
    ..writeln()
    ..writeln('/// The signs a name may hold that are read as letters where they stand inside a word.')
    ..writeln('const String valueInnerSigns = ${quoted(inner.join())};')
    ..writeln()
    ..writeln('/// The words a value may not carry, as they are compared, with `|` between them.')
    ..writeln('const String valueSecretWords =\n${wrapped(secrets.join('|'))};')
    ..writeln()
    ..writeln('/// The words a name that is long enough to say something may not carry either: those that tell the reader to')
    ..writeln('/// do something, then those that say how to reach somebody. As they are compared, with `|` between them.')
    ..writeln('const String valuePhraseWords =\n${wrapped(phrases.join('|'))};')
    ..writeln()
    ..writeln('/// What a full stop may follow in a name besides a single letter (with `|` between them), and the first and')
    ..writeln('/// the last year a name may hold.')
    ..writeln('const String valueAbbreviations = ${quoted(abbreviations.join('|'))};')
    ..writeln('const int valueFirstYear = ${years[0]};')
    ..writeln('const int valueLastYear = ${years[1]};')
    ..writeln()
    ..writeln('/// The currency signs, the currency words (each between spaces) and the letters that may stand straight before')
    ..writeln('/// an amount.')
    ..writeln('const String valueCurrencySigns = ${quoted(signs.join())};')
    ..writeln('const String valueCurrencyWords =\n${wrapped(' ${words.join(' ')} ')};')
    ..writeln('const String valueCurrencyPrefixes = ${quoted(' ${prefixes.join(' ')} ')};')
    ..writeln()
    ..writeln('/// Schemes that are never an app\'s own (each between spaces): a link on one of them is never opened.')
    ..writeln('const String unsafeSchemes =\n${wrapped(' ${schemes.join(' ')} ')};')
    ..writeln()
    ..writeln('/// The placeholders that are filled with a name. For each of them, in the same order: the most characters,')
    ..writeln('/// words and digits a name has, whether it may hold one year in place of those digits (1) and whether it may')
    ..writeln('/// hold none of [valuePhraseWords] (1); and the punctuation it may hold.')
    ..writeln('const List<String> valueNames = [${shapes.keys.map(quoted).join(', ')}];')
    ..writeln('const List<int> valueLimits = [')
    ..writeln(limits.join('\n'))
    ..writeln('];')
    ..writeln('const List<String> valuePunctuation = [')
    ..writeln(punctuation.map((list) => '  ${quoted(list)},').join('\n'))
    ..writeln('];');
  return out.toString();
}

void main(List<String> args) {
  final made = generate(jsonDecode(File(source).readAsStringSync()) as Map<String, Object?>);
  final file = File(target);
  if (args.contains('--check')) {
    if (!file.existsSync() || file.readAsStringSync() != made) {
      stderr.writeln('$target is not what $source gives: run dart tool/gen_value_tables.dart');
      exit(1);
    }
    stdout.writeln('$target matches $source');
    return;
  }
  file.writeAsStringSync(made);
  stdout.writeln('wrote $target');
}
