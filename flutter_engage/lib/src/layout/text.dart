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

/// The letters of [text] that get letter spacing: every character except the combining marks U+0300 to U+036F,
/// which sit on the letter before them. (A character outside the basic plane counts once.)
int letters(String text) {
  var count = 0;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    // Not a combining mark, and not the second half of a character outside the basic plane
    if ((unit < 0x0300 || unit > 0x036F) && (unit & 0xFC00) != 0xDC00) count++;
  }
  return count;
}

/// A space in the sense of the line-breaking rule: anything that separates words, the no-break space included.
@pragma('vm:never-inline')
bool isSpace(int unit) =>
    unit == 0x20 ||
    (unit >= 0x09 && unit <= 0x0D) ||
    (unit >= 0x1C && unit <= 0x1F) ||
    unit == 0x85 ||
    unit == 0xA0 ||
    unit == 0x1680 ||
    (unit >= 0x2000 && unit <= 0x200A) ||
    unit == 0x2028 ||
    unit == 0x2029 ||
    unit == 0x202F ||
    unit == 0x205F ||
    unit == 0x3000;

/// A text broken into lines for a width: the lines as drawn, and each line's width.
final class TextLines {
  const TextLines(this.lines, this.widths);

  final List<String> lines;
  final List<double> widths;
}

/// How text is broken into lines: the one rule every platform and the dashboard's preview follow, so a message
/// has the same lines everywhere. The framework's own line breaking is not used.
///
/// - A line holds as many whole words as fit the width (spaces at the end of a line don't count). A line break
///   in the text starts a line.
/// - A word wider than the whole line is broken between letters.
/// - Widths are measured on the whole line, so the spacing a font puts between two letters counts.
abstract final class TextBreaker {
  static const double epsilon = 0.01;

  /// Breaks [text] at [width]. [measure] gives a line's width in the same unit as [width]. A text with nothing
  /// but spaces has no lines. [deadline] is checked between words.
  static TextLines breakLines(String text, double width, Deadline? deadline, double Function(String line) measure) {
    final lines = <String>[];
    if (_trimEnd(text, 0, text.length) == 0) return const TextLines([], []);
    // (A width that isn't a number breaks at the narrowest)
    final limit = (width >= 1 ? width : 1) + epsilon;
    var start = 0;
    while (start <= text.length) {
      var end = text.indexOf('\n', start);
      if (end < 0) end = text.length;
      _paragraph(text, start, end, limit, deadline, measure, lines);
      start = end + 1;
    }
    return TextLines(lines, [for (final line in lines) line.isEmpty ? 0 : measure(line)]);
  }

  static void _paragraph(String text, int from, int to, double limit, Deadline? deadline,
      double Function(String) measure, List<String> out) {
    // The line being filled is text[lineStart..lineEnd), spaces between its words included
    var lineStart = from;
    var lineEnd = from;
    var i = from;
    while (i < to) {
      deadline?.check();
      // The next run of spaces, or the next word
      final space = isSpace(text.codeUnitAt(i));
      var j = i + 1;
      while (j < to && isSpace(text.codeUnitAt(j)) == space) {
        j++;
      }
      if (space) {
        // Spaces count only between two words of the same line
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
      if (lineEnd > lineStart) out.add(text.substring(lineStart, _trimEnd(text, lineStart, lineEnd)));
      lineStart = i;
      lineEnd = j;
      if (measure(text.substring(i, j)) > limit) {
        // Wider than a whole line: broken between letters (never inside one)
        var k = i + _letter(text, i);
        while (k < j) {
          final next = k + _letter(text, k);
          if (measure(text.substring(lineStart, next)) > limit) {
            out.add(text.substring(lineStart, k));
            lineStart = k;
          }
          k = next;
        }
      }
      i = j;
    }
    out.add(text.substring(lineStart, _trimEnd(text, lineStart, lineEnd)));
  }

  /// How many code units the letter at [at] takes (two outside the basic plane).
  static int _letter(String text, int at) {
    final unit = text.codeUnitAt(at);
    return (unit & 0xFC00) == 0xD800 && at + 1 < text.length && (text.codeUnitAt(at + 1) & 0xFC00) == 0xDC00 ? 2 : 1;
  }

  /// Where text[from..to) ends once the spaces at its end are left off.
  static int _trimEnd(String text, int from, int to) {
    while (to > from && isSpace(text.codeUnitAt(to - 1))) {
      to--;
    }
    return to;
  }
}
