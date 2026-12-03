import 'value_tables.g.dart';

/// The values that fill a message's placeholders (`{campaign_name}`, the referrer's first name) are per person,
/// so they can't be inside the text the organisation signed: they come with the manifest, or with the answer
/// about a link that opened the app. Left alone, whoever controls that channel could write words into a signed
/// message.
///
/// So every value is treated as hostile. Each placeholder has a narrow shape, the same on every platform and
/// decided by published tables alone (never by the phone's own idea of what a letter is); a value that doesn't
/// fit it is not used, and the text the organisation signed for that case (its fallback) is shown instead. A
/// message with neither is not shown. In an address a value is always percent-encoded as one component.
abstract final class Placeholders {
  /// The five names a text or an address may hold between braces.
  static const List<String> names = [
    'first_name_of_referrer',
    'campaign_name',
    'partner_display_name',
    'reward_amount',
    'goal_progress',
  ];

  /// `{name}` in a text or an address.
  static final RegExp curly = RegExp(r'\{([^{}]*)\}');

  /// True when every placeholder in [text] is one of the five.
  static bool known(String text) => curly.allMatches(text).every((match) => names.contains(match[1]));

  /// True when [value] has the shape the placeholder [name] allows. `goal_progress` is made on the phone from
  /// its own numbers and is never taken from outside, and no other name is ever filled in.
  static bool accept(String name, Object? value) {
    if (value is! String) return false;
    if (name == 'reward_amount') return _amount(value);
    final kind = valueNames.indexOf(name);
    return kind >= 0 && _name(value, kind);
  }

  /// The values of [raw] (what the manifest or a link's answer sent) that may be used, by name.
  static Map<String, String> accepted(Object? raw) {
    final out = <String, String>{};
    if (raw is Map<Object?, Object?>) {
      for (final name in names) {
        final value = raw[name];
        if (accept(name, value)) out[name] = value as String;
      }
    }
    return out;
  }

  /// [value] as one component of an address: everything but letters, digits, `-`, `.`, `_` and `~` is
  /// percent-encoded, so a value can never add a path, a parameter or a host.
  static String encode(String value) => Uri.encodeComponent(value)
      .replaceAll('!', '%21')
      .replaceAll('*', '%2A')
      .replaceAll("'", '%27')
      .replaceAll('(', '%28')
      .replaceAll(')', '%29');

  /// The script of a letter a value may hold, or -1.
  static int scriptOf(int point) {
    for (var i = 0; i < valueLetters.length; i += 3) {
      if (point >= valueLetters[i] && point <= valueLetters[i + 1]) return valueLetters[i + 2];
    }
    return -1;
  }

  /// What a letter is read as when a value is searched for words: its Latin letter or letters, or `.` for a
  /// letter with no Latin reading.
  static String baseOf(int point) {
    var low = 0;
    var high = valueBaseKeys.length - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      final key = valueBaseKeys.codeUnitAt(middle);
      if (key == point) {
        final base = valueBases[middle];
        return base.codeUnitAt(0) < 0x3a ? valueBasePairs[base.codeUnitAt(0) - 0x30] : base;
      }
      if (key < point) {
        low = middle + 1;
      } else {
        high = middle - 1;
      }
    }
    return '.';
  }

  /// True when [point] is a mark a letter of [script] may carry.
  static bool isMark(int point, int script) {
    for (var i = 0; i < valueMarks.length; i += 3) {
      if (point >= valueMarks[i] && point <= valueMarks[i + 1] && (valueMarks[i + 2] < 0 || valueMarks[i + 2] == script)) {
        return true;
      }
    }
    return false;
  }

  /// [text] with every character read as what it looks like (`0` as `o`, `l` as `i`, `w` as the two `v` it is
  /// drawn as).
  static String _skeleton(String text) {
    final out = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final at = valueSkeletonFrom.indexOf(text[i]);
      out.write(at < 0 ? text[i] : valueSkeletonTo[at]);
    }
    return out.toString();
  }

  /// What a full stop may not be in a name, the name written with one character for each letter (what it is read
  /// as, or `x`), each digit and sign as itself, and no marks. How a web address is written: `www.`, a full stop
  /// with two letters straight after it, or a full stop between a letter and two characters that read as letters.
  /// And a full stop anywhere but after one letter that stands alone ("J."), after an abbreviation ("Ltd.") or
  /// between two digits ("2.5").
  static final RegExp _stops = RegExp(
    'www\\.|\\.[a-z]{2}|[a-z]\\.[a-z013457]{2}|(?<!(?<![a-z])(?:[a-z]|$valueAbbreviations)|[0-9](?=\\.[0-9]))\\.',
  );

  /// The entries of [words], each of their words perhaps with `s` or `es` after it, standing between two ends of
  /// words. (The entries are parted first and their words second: the ending written after an entry holds a `|`
  /// itself.)
  static RegExp _among(String words) =>
      RegExp('[| ](?:${words.replaceAll('|', '(?:s|es)?|').replaceAll(' ', '(?:s|es)? ')}(?:s|es)?)[| ]');

  static final RegExp _secrets = _among(valueSecretWords);
  static final RegExp _phrases = _among(valuePhraseWords);

  /// In a value as it is read: a run of the signs that are read as letters inside a word, between two letters or
  /// digits (group 1); or one such sign anywhere else.
  static final RegExp _inner = RegExp('(?<=[a-z0-9.])([$valueInnerSigns]+)(?=[a-z0-9.])|[$valueInnerSigns]');

  /// A name of the [kind] the tables list: letters of one script with their marks, single spaces between words,
  /// and the punctuation its kind allows; not too many characters or words; a few digits at most, or one year and
  /// no other digit; a full stop only where a name has one; nothing that is written like a web address; none of
  /// the words a value may not carry.
  static bool _name(String value, int kind) {
    final points = value.runes.toList();
    final limits = kind * 5;
    if (points.isEmpty || points.length > valueLimits[limits]) return false;
    var script = -1;
    var words = 1;
    var marks = 0;
    // The digits: how many, in how many runs, and the number they make read as one
    var digits = 0;
    var runs = 0;
    var number = 0;
    // What came before: nothing yet (0), a letter (1), a mark (2), a digit (3), a space (4), punctuation (5)
    var previous = 0;
    // For the full stops: one character for each letter, digit and sign, marks left out
    var plain = '';
    // For the words: the value as it is read, its words parted by `|`. A word also ends where its case changes
    var read = '';
    // How many capital letters the word being read ends with, and whether its last letter is a small one
    var capitals = 0;
    var small = false;
    for (final point in points) {
      final char = String.fromCharCode(point);
      // What this character is in the plain text and in the reading (by default it ends a word), and its case
      var shown = char;
      var piece = '|';
      var upper = false;
      var lower = false;
      final int now;
      if (point == 0x20) {
        if (previous == 0 || previous == 4) return false;
        words++;
        now = 4;
      } else if (point >= 0x30 && point <= 0x39) {
        digits++;
        if (previous != 3) runs++;
        number = number * 10 + point - 0x30;
        piece = _skeleton(char);
        now = 3;
      } else if (valuePunctuation[kind].contains(char)) {
        // A sign that is read as a letter inside a word ("P!N", "passw()rd") stays in the reading as itself:
        // whether it stands inside a word is known once what follows it has been read
        if (valueInnerSigns.contains(char)) piece = char;
        now = 5;
      } else if (isMark(point, script)) {
        // A mark stands on a letter, and a letter carries only a few. It adds nothing to what is read
        if ((previous != 1 && previous != 2) || ++marks > valueMaxMarks) return false;
        previous = 2;
        continue;
      } else {
        final own = scriptOf(point);
        // Every letter of a value is of one script: a look-alike from another script has no place in it
        if (own < 0 || (script >= 0 && own != script)) return false;
        script = own;
        marks = 0;
        final base = baseOf(point);
        upper = point >= 0x41 && point <= 0x5a;
        lower = point >= 0x61 && point <= 0x7a;
        if (small && upper) {
          // A capital after a small letter starts a word: "EnterPIN" is "Enter", "PIN"
          read += '|';
        } else if (lower && capitals >= 2) {
          // After a run of capitals, the last capital may end that word or start the next, so it stands alone:
          // "PINcode" is "PI", "N", "code". Neighbours are also read together. (What is taken off is the last
          // character of what was read: of a `W`, the second `v`)
          read = '${read.substring(0, read.length - 1)}|${read[read.length - 1]}|';
        }
        piece = _skeleton(base);
        // A letter that is read as two letters, or as none, is an `x` in the plain text
        shown = base.length > 1 || base == '.' ? 'x' : base;
        now = 1;
      }
      plain += shown;
      read += piece;
      capitals = upper ? capitals + 1 : 0;
      small = lower;
      previous = now;
    }
    // It ends with no space, it has a letter (the first one gave it its script), and not too many words
    if (previous == 4 || script < 0 || words > valueLimits[limits + 1]) return false;
    // More digits than its kind allows are one year, and then the name has no other digit
    if (digits > valueLimits[limits + 2] &&
        (valueLimits[limits + 3] < 1 || runs != 1 || digits != 4 || number < valueFirstYear || number > valueLastYear)) {
      return false;
    }
    return !_stops.hasMatch(plain) && !_holdsWord(read, valueLimits[limits + 4] > 0);
  }

  /// True when a value, as it is read, holds one of the words a value may not carry (and, for a name that is
  /// [long] enough to say something, a word that tells the reader to do something or how to reach somebody): as
  /// one of its words, as two of its words read together, as a run of single characters ("P I N", "O.T.P"), or,
  /// for an entry of several words, as those words one after the other.
  static bool _holdsWord(String read, bool long) {
    // A run of signs between two letters or digits is the letters it is drawn as ("P!N", "passw()rd"), and ends
    // no word; anywhere else such a sign ends a word like any other
    final units = read.replaceAllMapped(_inner, (match) => match[1] == null ? '|' : _skeleton(match[1]!)).split('|')
      ..removeWhere((unit) => unit.isEmpty);
    // The words with spaces between them, then every two neighbours joined and every run of single characters
    final text = StringBuffer('|${units.join(' ')}|');
    for (var i = 0; i < units.length; i++) {
      if (i + 1 < units.length) text.write('${units[i]}${units[i + 1]}|');
      if (units[i].length == 1 && (i == 0 || units[i - 1].length != 1)) {
        for (var j = i; j < units.length && units[j].length == 1; j++) {
          text.write(units[j]);
        }
        text.write('|');
      }
    }
    final all = text.toString();
    return _secrets.hasMatch(all) || (long && _phrases.hasMatch(all));
  }

  static const String _space = '[ \u{a0}\u{202f}]';
  static const String _decimal = '[.,][0-9]{1,2}(?![0-9])';

  /// An amount: a number, with a currency before it, after it or both. The number has no leading zero, at most
  /// nine digits before its decimal mark, thousands in threes when it is grouped (all with one separator), and at
  /// most two digits after a mark that isn't that separator. Before it: a currency sign and perhaps a space, or
  /// letters (and perhaps a space). After it: perhaps a space, then a sign or letters.
  ///
  /// The groups: a sign before (1), letters before (2) and the space after them (3), the separator of a grouped
  /// number (4) and its second group (5), a number that isn't grouped (6), a sign after (7), letters after (8).
  static final RegExp _amountShape = RegExp(
    '^(?:([$valueCurrencySigns])$_space?|([A-Za-z]+)($_space?))?'
    '(?:[1-9][0-9]{0,2}([,. \u{a0}\u{202f}])[0-9]{3}(?![0-9])(\\4[0-9]{3}(?![0-9]))?(?:(?!\\4)$_decimal)?'
    '|(0|[1-9][0-9]{0,8})(?:$_decimal)?)'
    '(?:$_space?([$valueCurrencySigns])|$_space?([A-Za-z]+))?\$',
  );

  /// Letters appear in an amount only as a currency word, or as a prefix straight before the digits ("N5,000").
  /// Seven or more digits are an amount only next to a currency, or with commas between their thousands: a bare
  /// run of digits, and groups set apart by spaces or dots, are how a phone number is written.
  static bool _amount(String value) {
    final match = value.length > 24 ? null : _amountShape.firstMatch(value);
    if (match == null) return false;
    final before = match[2]?.toLowerCase();
    final after = match[8]?.toLowerCase();
    if (before != null &&
        !valueCurrencyWords.contains(' $before ') &&
        !(match[3]!.isEmpty && valueCurrencyPrefixes.contains(' $before '))) {
      return false;
    }
    if (after != null && !valueCurrencyWords.contains(' $after ')) return false;
    final long = match[5] != null || (match[6]?.length ?? 0) >= 7;
    return !long ||
        match[1] != null ||
        before != null ||
        match[7] != null ||
        after != null ||
        (match[5] != null && match[4] == ',');
  }
}
