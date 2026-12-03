import '../safety/clock.dart';

/// Measures one line of text in the app's font. The layout engine does its own line breaking on top of this, so
/// a message breaks the same way on every platform.
abstract class TextMeter {
  /// The advance of [text] drawn in one line in the app's font at [weight] (one of [weights], already picked),
  /// at 1 unit of font size: a width is this times the font size.
  ///
  /// May throw `SliceEnd` to give the frame back: planning is then run again from the start, and what was
  /// measured before is remembered by the meter.
  double advance(String text, int weight);

  /// The weights the app's font has (100 to 900), for picking. Empty: every weight.
  List<int> get weights;
}

/// Which of a font's weights draws a wanted weight: the same rule on every platform and in the dashboard's
/// preview. The exact weight when the font has it; above 500 the next heavier one, else the heaviest lighter one;
/// below 400 the next lighter one, else the lightest heavier one; from 400 to 500 the closest (the heavier of two
/// equally close). Text is drawn with exactly that weight: never a made-up bold.
int pickWeight(int wanted, List<int> available) {
  var heavier = 0;
  var lighter = 0;
  for (final weight in available) {
    if (weight == wanted) return wanted;
    if (weight > wanted) {
      if (heavier == 0 || weight < heavier) heavier = weight;
    } else if (weight > lighter) {
      lighter = weight;
    }
  }
  if (lighter == 0) return heavier == 0 ? wanted : heavier;
  if (heavier == 0) return lighter;
  if (wanted > 500) return heavier;
  if (wanted < 400) return lighter;
  return wanted - lighter < heavier - wanted ? lighter : heavier;
}

/// The letters of [text] that get letter spacing: one for each cluster ([Clusters]), so a letter with its marks,
/// a joined emoji or a flag gets it once, as it is drawn. Break spaces are clusters too.
int letters(String text) => Clusters.count(text, 0, text.length);

/// A character a line may break at: the space, the tab (which cleaning has already made a space), U+1680, U+2000
/// to U+2006, U+2008 to U+200A, U+205F and U+3000. Every other character is a letter and never breaks a line: the
/// no-break spaces (U+00A0, U+2007, U+202F, U+2060), hyphens, slashes and dashes included. The list is written
/// down so every platform breaks the same way; the platform's own idea of a space is never used.
@pragma('vm:never-inline')
bool isBreakSpace(int unit) =>
    unit == 0x20 ||
    unit == 0x09 ||
    unit == 0x1680 ||
    (unit >= 0x2000 && unit <= 0x2006) ||
    (unit >= 0x2008 && unit <= 0x200A) ||
    unit == 0x205F ||
    unit == 0x3000;

/// [text] made ready for layout, the same way on every platform. Stored text is never changed: this happens only
/// on the way into layout.
/// - `\r\n`, `\r`, U+2028, U+2029 and U+0085 become a line break (`\n`);
/// - a tab becomes a space;
/// - every other control character (U+0000 to U+001F, U+007F to U+009F) is left out.
String cleanText(String text) {
  var i = 0;
  // Most texts need nothing: they are given back as they are
  while (i < text.length && !_needsCleaning(text.codeUnitAt(i))) {
    i++;
  }
  if (i == text.length) return text;
  final out = StringBuffer(text.substring(0, i));
  for (; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit == 0x0D) {
      out.writeCharCode(0x0A);
      if (i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0A) i++;
    } else if (unit == 0x0A || unit == 0x2028 || unit == 0x2029 || unit == 0x85) {
      out.writeCharCode(0x0A);
    } else if (unit == 0x09) {
      out.writeCharCode(0x20);
    } else if (!(unit < 0x20 || (unit >= 0x7F && unit <= 0x9F))) {
      out.writeCharCode(unit);
    }
  }
  return out.toString();
}

bool _needsCleaning(int unit) =>
    (unit < 0x20 && unit != 0x0A) || (unit >= 0x7F && unit <= 0x9F) || unit == 0x2028 || unit == 0x2029;

/// The pieces a word wider than its line may be broken between: one character with everything that is drawn
/// with it. A piece never ends before a mark (the written list [marks]), never on either side of a zero-width
/// joiner, and never between the two regional indicators of a flag (paired from the start of a run of them).
/// A mark that only says which way text runs (U+200E, U+200F, U+2066 to U+2069: a value that fills a
/// placeholder is drawn between U+2068 and U+2069) is part of the piece it touches. The ones that open an
/// isolate (U+2066, U+2067, U+2068) go with the piece after them; U+2069, U+200E and U+200F with the piece
/// before them; with nothing on that side, with the other. Such a mark has no width, takes no letter spacing
/// and is never a place to break; a piece of nothing but such marks is no letter.
/// This written list is used instead of the platform's own rules, so every platform breaks a long word in the
/// same places.
abstract final class Clusters {
  /// The marks that sit on the character before them: first and last code point of each range. The list can
  /// grow.
  static const List<int> marks = [
    0x0300, 0x036F, 0x0483, 0x0489, 0x0591, 0x05BD, 0x064B, 0x065F, 0x0E31, 0x0E31, 0x0E34, 0x0E3A, //
    0x0E47, 0x0E4E, 0x1AB0, 0x1AFF, 0x1DC0, 0x1DFF, 0x20D0, 0x20FF, 0xFE00, 0xFE0F, 0xFE20, 0xFE2F,
    0x1F3FB, 0x1F3FF, 0xE0020, 0xE007F, 0xE0100, 0xE01EF,
  ];

  static const int _joiner = 0x200D;

  static bool isMark(int point) {
    for (var i = 0; i < marks.length; i += 2) {
      if (point < marks[i]) return false;
      if (point <= marks[i + 1]) return true;
    }
    return false;
  }

  /// Where each piece of text[from..to) ends, in order.
  static List<int> ends(String text, int from, int to) {
    final out = <int>[];
    _walk(text, from, to, out);
    return out;
  }

  /// How many pieces text[from..to) has.
  static int count(String text, int from, int to) => _walk(text, from, to, null);

  /// A mark that only says which way text runs.
  static bool isDirection(int point) => point == 0x200E || point == 0x200F || (point >= 0x2066 && point <= 0x2069);

  /// Returns how many pieces hold a letter (a piece of direction marks only is none). [ends], when given,
  /// gets the end of every piece, such a one included.
  static int _walk(String text, int from, int to, List<int>? ends) {
    var pieces = 0;
    var run = 0;
    // The piece before ends with a joiner
    var afterJoiner = false;
    // Direction marks wait for the piece after them
    var pending = false;
    var i = from;
    while (i < to) {
      var point = text.codeUnitAt(i);
      var size = 1;
      if ((point & 0xFC00) == 0xD800 && i + 1 < to && (text.codeUnitAt(i + 1) & 0xFC00) == 0xDC00) {
        point = 0x10000 + ((point & 0x3FF) << 10) + (text.codeUnitAt(i + 1) & 0x3FF);
        size = 2;
      }
      i += size;
      if (isDirection(point)) {
        if ((point >= 0x2066 && point <= 0x2068) || pieces == 0) {
          // One that opens an isolate goes with the piece that comes; so does any other with nothing before
          pending = true;
        } else {
          if (ends != null) ends[ends.length - 1] = i;
          afterJoiner = false;
        }
        continue;
      }
      final regional = point >= 0x1F1E6 && point <= 0x1F1FF;
      final joined = pieces > 0 &&
          !pending &&
          (afterJoiner || point == _joiner || (regional && run.isOdd) || isMark(point));
      run = regional ? run + 1 : 0;
      afterJoiner = point == _joiner;
      if (joined) {
        if (ends != null) ends[ends.length - 1] = i;
      } else {
        pieces++;
        ends?.add(i);
        pending = false;
      }
    }
    if (pending && ends != null) {
      // Nothing comes after them: they go with the piece before; alone, they are a piece without a letter
      if (ends.isEmpty) {
        ends.add(to);
      } else {
        ends[ends.length - 1] = to;
      }
    }
    return pieces;
  }
}

/// A text broken into lines for a width: the lines as drawn, each line's width, and for each line whether its
/// paragraph is set from the right ([Paragraphs.fromRight]).
final class TextLines {
  const TextLines(this.lines, this.widths, [this.fromRight = const []]);

  final List<String> lines;
  final List<double> widths;
  final List<bool> fromRight;
}

/// Which side each paragraph of a text is set from. Every paragraph is set from its own first strong character,
/// whatever the direction of the message, the app or the phone: from the right when the first character of it
/// that is a letter or a right-to-left character is a right-to-left one, from the left otherwise (and from the
/// left when it has neither). That is the order the published text rules read a text in, so a person sees the
/// words in the order that was checked.
///
/// What counts as which is decided by the published tables alone, never by the phone's own idea of a character:
/// - right: a character of the right-to-left table (bidirectional classes R, AL and AN), or one of the two
///   right-to-left marks (U+061C, U+200F);
/// - left: a letter A to Z or a to z, the left-to-right mark (U+200E), or any other character from U+0080 that
///   the text rules read as a letter: one whose folded form holds a letter (`É`, `ɓ`, `ọ`, `℃`);
/// - neither: everything else (spaces, punctuation, symbols, digits of every script, marks, invisible
///   characters).
///
/// A paragraph ends at every line end (a line feed, a carriage return, U+000B, U+000C, U+0085, U+2028 and
/// U+2029). What stands between the start of an isolate (U+2066 to U+2068) and its end (U+2069) is passed over:
/// a value filled into a text is a piece of its own and never sets the side of the words around it.
abstract final class Paragraphs {
  /// Whether the paragraph that starts at [from] in [text] is set from the right.
  static bool fromRight(String text, [int from = 0]) {
    var isolates = 0;
    for (var i = from; i < text.length; i++) {
      var point = text.codeUnitAt(i);
      if (isLineEnd(point)) break;
      if ((point & 0xFC00) == 0xD800 && i + 1 < text.length && (text.codeUnitAt(i + 1) & 0xFC00) == 0xDC00) {
        point = 0x10000 + ((point & 0x3FF) << 10) + (text.codeUnitAt(++i) & 0x3FF);
      }
      if (point >= 0x2066 && point <= 0x2068) {
        isolates++;
      } else if (point == 0x2069) {
        if (isolates > 0) isolates--;
      } else if (isolates == 0) {
        final side = sideOf(point);
        if (side != 0) return side > 0;
      }
    }
    return false;
  }

  /// For each line of a text that starts at one of [starts], whether its paragraph is set from the right.
  static List<bool> sides(String text, List<int> starts) {
    final out = <bool>[];
    var paragraph = -1;
    var side = false;
    for (final start in starts) {
      var begin = start;
      while (begin > 0 && !isLineEnd(text.codeUnitAt(begin - 1))) {
        begin--;
      }
      if (begin != paragraph) {
        paragraph = begin;
        side = fromRight(text, begin);
      }
      out.add(side);
    }
    return out;
  }

  /// 1: [point] is a right-to-left character; -1: a letter that is set from the left; 0: neither.
  static int sideOf(int point) {
    if (point < 0x80) return (point | 0x20) >= 0x61 && (point | 0x20) <= 0x7A ? -1 : 0;
    if (point == 0x200F || point == 0x061C || _within(rightToLeft, point)) return 1;
    if (point == 0x200E) return -1;
    return _within(_neither, point) ? 0 : -1;
  }

  /// A character that ends a paragraph.
  static bool isLineEnd(int unit) =>
      unit == 0x0A || unit == 0x0D || unit == 0x0B || unit == 0x0C || unit == 0x85 || unit == 0x2028 || unit == 0x2029;

  /// True when [point] is in one of [ranges] (first and last code point of each, in order).
  static bool _within(List<int> ranges, int point) {
    var low = 0;
    var high = (ranges.length >> 1) - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      if (point < ranges[middle * 2]) {
        high = middle - 1;
      } else if (point > ranges[middle * 2 + 1]) {
        low = middle + 1;
      } else {
        return true;
      }
    }
    return false;
  }

  /// The right-to-left table of the published text rules (`right_to_left` of the signing data): first and last
  /// code point of each range.
  static const List<int> rightToLeft = [
    1424, 1424, 1470, 1470, 1472, 1472, 1475, 1475, 1478, 1478, 1482, 1541, 1544, 1544, 1547, 1547, 1549, 1549,
    1563, 1563, 1565, 1610, 1632, 1641, 1643, 1647, 1649, 1749, 1757, 1757, 1765, 1766, 1774, 1775, 1786, 1808,
    1810, 1839, 1867, 1957, 1969, 2026, 2036, 2037, 2042, 2044, 2046, 2069, 2074, 2074, 2084, 2084, 2088, 2088,
    2094, 2136, 2140, 2198, 2208, 2249, 2274, 2274, 64285, 64285, 64287, 64296, 64298, 64450, 64467, 64829, 64848,
    64911, 64914, 64967, 65008, 65020, 65136, 65278, 67584, 67870, 67872, 68096, 68100, 68100, 68103, 68107, 68112,
    68151, 68155, 68158, 68160, 68324, 68327, 68408, 68416, 68899, 68904, 68968, 68975, 69290, 69293, 69322, 69337,
    69359, 69376, 69445, 69457, 69505, 69510, 69631, 124928, 125135, 125143, 125251, 125259, 126703, 126706, 126975,
  ];

  /// The characters from U+0080 that are neither a letter nor right-to-left, as ranges (the right-to-left ones
  /// may fall inside a range: they are told apart first). Made from the published tables (the separators, the
  /// marks and the folding table): each range is two numbers, how far it starts after the end of the one before
  /// it and how many more characters it holds, each written in groups of five bits from the lowest, `P` to `o`
  /// for a group that more follow, `0` to `O` for the last.
  static final List<int> _neither = _ranges(
      r'0Y1191314g10_50?04060Z10]1051n43<=56101e21Y150805110P303090J050I0`27d2010T30D5Y112eKg1010474036:>@0j1043'
      r'80D12921521121i1041412230D;31:1i10441140D12;851010h1020138053;12:A0m10<0H:275030g1012521371;129781020g10'
      r'206051D129@1i11438010B12:8070X207210?940l1026407De2028;619W1X1:9c1=175:1S11>1<b231511211?8142@3=02160293'
      r'2W10c10S31l?ME9d10O0A0n50f:0g20A0J1^25A0?2E07111K1N1P2116802=131029696I[31R10f32419062403;P4:3Q1G12021f1'
      r'016101027692:6966152P2?3`10141050;c1P13211229\10113012:3\17213>69T1140@0Q10878@16406031S20R4o1m=012;2=2='
      r'2=11`33:1>A71K;P1C030;0215130101010@054531@U11224g4101h31K101j11b3241^5F:Ek1^2X41f25N1i53[91`:2d51[21c71'
      r'_1111J2Y4l40W1052518085427311a20N0>0P3^21]123LI131b2m7D2V1205152i2330j20X30[11^1U190h271>O0a1>Ph6o1`dEf1'
      r'g11S20U20S42@9J0Z1?O1V2A8F91h10?032H1P10f203040I11493j13\218;6A62102:L9G:=0P12`1023213<294150:9_152121<0'
      r'803923G220c1012215110L1<12140T30>1b10O0V1020201029VP=oW6n@aE]1L6b11B13c401OJ5J:h12o16152=R824AN82232425B'
      r'91441;121<30_1]1R7BW1053M0d14T10`14[69X10l40_MVc1k30f1E4A2:21:2a1329:0R1962T14171=_12:1d18681:10121Al122'
      r'01820W30e10375961i1130U1634V25=01010111181e27244@11d251041112099h63611H41e272014<96<n1010251010696Ci1010'
      r'23144?_7812^3010206040:03010819BX21104399j33214010N9X152<9522^1<1414m29f201210j30>9f16151014:K41P1E26111'
      r'1j353011161089f11301089f1960R812171d14501Hj3L=0PP1a12U1=H`6f15;2\7Z[21mQ1@6>XV;;3<WT20l10Q3941`29V15j1?4'
      r'1:910a@<V8JP50C0o13_2010?010UUC7lj3e6J<3c=6F128N102]12F9c3l1e7:c11X1956W26U21324111B1J=;1OP2C<C<f29HXJ0I'
      r'0O0I0O0I0O0I0O0I0:mE?41>`2LSW161@26111460P10l10P569950n:0m1=50\?=d711940S70207150j>kj14S3<>2>1>1T1:?O0m1'
      r'2J51C18a55j4g@1J2S=2@3<3[21J1b3964K4g1896W18M2;41>8W1g:8=2<3V2103A1<3;5b41V3UPQHoo3PPl1moo12moo1',
  );

  static List<int> _ranges(String table) {
    final out = <int>[];
    var value = 0;
    var shift = 0;
    var end = 0x7F;
    for (var i = 0; i < table.length; i++) {
      final digit = table.codeUnitAt(i);
      if (digit >= 0x50) {
        value |= (digit - 0x50) << shift;
        shift += 5;
        continue;
      }
      value |= (digit - 0x30) << shift;
      if (out.length.isEven) {
        out.add(end + 1 + value);
      } else {
        end = out.last + value;
        out.add(end);
      }
      value = 0;
      shift = 0;
    }
    return out;
  }
}

/// How text is broken into lines: the one rule every platform and the dashboard's preview follow, so a message
/// has the same lines everywhere. The framework's own line breaking is not used.
///
/// - Text is cleaned first ([cleanText]); a line break (`\n`) starts a new paragraph, and an empty paragraph is an
///   empty line.
/// - A line holds as many whole words as fit the width; words are separated by break spaces ([isBreakSpace]) only.
///   Break spaces at the start of a paragraph and at the end of a line don't count; those between words stay.
/// - A word wider than the whole line is broken between clusters ([Clusters]), never inside one.
/// - Widths are measured on the whole line, so the spacing a font puts between two letters counts.
abstract final class TextBreaker {
  static const double epsilon = 0.01;

  /// Breaks [text] (already cleaned) at [width]. [measure] gives a line's width in the same unit as [width]. A
  /// text of nothing but break spaces and line breaks has no lines. [deadline] is checked between words. Each
  /// line keeps the side its paragraph is set from ([Paragraphs]); where a line breaks never depends on it.
  static TextLines breakLines(String text, double width, Deadline? deadline, double Function(String line) measure) {
    final lines = <String>[];
    // Where each line starts in the text
    final starts = <int>[];
    if (isBlank(text)) return const TextLines([], []);
    // (A width that isn't a number breaks at the narrowest)
    final limit = (width >= 1 ? width : 1) + epsilon;
    var start = 0;
    while (start <= text.length) {
      var end = text.indexOf('\n', start);
      if (end < 0) end = text.length;
      _paragraph(text, start, end, limit, deadline, measure, lines, starts);
      start = end + 1;
    }
    return TextLines(
        lines, [for (final line in lines) line.isEmpty ? 0 : measure(line)], Paragraphs.sides(text, starts));
  }

  /// Nothing but break spaces, line breaks and marks that only say which way text runs: no lines at all.
  static bool isBlank(String text) {
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit != 0x0A && !isBreakSpace(unit) && !Clusters.isDirection(unit)) return false;
    }
    return true;
  }

  /// The width a label takes on one line: its widest paragraph, each measured without the break spaces at either
  /// end.
  static double naturalWidth(String text, double Function(String line) measure) {
    var most = 0.0;
    var start = 0;
    while (start <= text.length) {
      var end = text.indexOf('\n', start);
      if (end < 0) end = text.length;
      var from = start;
      var to = end;
      while (from < to && isBreakSpace(text.codeUnitAt(from))) {
        from++;
      }
      while (to > from && isBreakSpace(text.codeUnitAt(to - 1))) {
        to--;
      }
      final width = from == to ? 0.0 : measure(text.substring(from, to));
      if (width > most) most = width;
      start = end + 1;
    }
    return most;
  }

  static void _paragraph(String text, int from, int to, double limit, Deadline? deadline,
      double Function(String) measure, List<String> out, List<int> starts) {
    // The line being filled is text[lineStart..lineEnd), break spaces between its words included
    var lineStart = from;
    var lineEnd = from;
    var i = from;
    while (i < to) {
      deadline?.check();
      // The next run of break spaces, or the next word
      final space = isBreakSpace(text.codeUnitAt(i));
      var j = i + 1;
      while (j < to && isBreakSpace(text.codeUnitAt(j)) == space) {
        j++;
      }
      if (space) {
        // Break spaces count only between two words of the same line
        if (lineEnd > lineStart) {
          lineEnd = j;
        } else {
          lineStart = lineEnd = j;
        }
        i = j;
        continue;
      }
      if (measure(text.substring(lineStart, j)) <= limit) {
        lineEnd = j;
        i = j;
        continue;
      }
      if (lineEnd > lineStart) {
        out.add(text.substring(lineStart, _trimEnd(text, lineStart, lineEnd)));
        starts.add(lineStart);
      }
      lineStart = i;
      lineEnd = j;
      if (measure(text.substring(i, j)) > limit) {
        // Wider than a whole line: broken between clusters, each piece holding as many as fit (at least one)
        final ends = Clusters.ends(text, i, j);
        var k = ends.first;
        for (var c = 1; c < ends.length; c++) {
          final next = ends[c];
          deadline?.check();
          if (measure(text.substring(lineStart, next)) > limit) {
            out.add(text.substring(lineStart, k));
            starts.add(lineStart);
            lineStart = k;
          }
          k = next;
        }
      }
      i = j;
    }
    out.add(text.substring(lineStart, _trimEnd(text, lineStart, lineEnd)));
    starts.add(lineStart);
  }

  /// Where text[from..to) ends once the break spaces at its end are left off.
  static int _trimEnd(String text, int from, int to) {
    while (to > from && isBreakSpace(text.codeUnitAt(to - 1))) {
      to--;
    }
    return to;
  }
}
