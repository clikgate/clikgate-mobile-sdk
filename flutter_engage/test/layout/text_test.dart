import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

/// Five units a character, as half an em at size 10.
double _five(String line) => line.runes.length * 5.0;

List<String> _lines(String text, double width) => TextBreaker.breakLines(text, width, null, _five).lines;

void main() {
  tearDown(MsgClock.reset);

  group('the line-breaking rule', () {
    test('a line holds as many whole words as fit', () {
      expect(_lines('hello world', 30), ['hello', 'world']);
      expect(_lines('hello world', 55), ['hello world']);
      expect(_lines('a bb ccc dddd', 25), ['a bb', 'ccc', 'dddd']);
    });

    test('a word that exactly fits, fits', () {
      expect(_lines('abcd', 20), ['abcd']);
      expect(_lines('abcd ef', 20), ['abcd', 'ef']);
    });

    test('spaces at the end of a line don\'t count, spaces inside one are kept', () {
      expect(_lines('ab   cd', 10), ['ab', 'cd']);
      expect(_lines('a   b', 100), ['a   b']);
      expect(_lines('ab   ', 10), ['ab']);
    });

    test('a line never starts with a space', () {
      expect(_lines('   a', 100), ['a']);
      expect(_lines('ab  cd', 10), ['ab', 'cd']);
    });

    test('a text with nothing but spaces has no lines', () {
      expect(_lines('', 100), isEmpty);
      expect(_lines('   ', 100), isEmpty);
      expect(_lines('\n', 100), isEmpty);
      expect(_lines(' \n\t \n ', 100), isEmpty);
      expect(_lines('\u3000\u2003\n\u205F', 100), isEmpty);
      // A no-break space is a letter, so a text that holds one isn't blank
      expect(_lines(' \n\t\u00A0\n ', 100), ['', '\u00A0', '']);
      expect(TextBreaker.breakLines('', 100, null, _five).widths, isEmpty);
    });

    test('a line break in the text starts a line, also an empty one', () {
      expect(_lines('a\nb', 100), ['a', 'b']);
      expect(_lines('a\n\nb', 100), ['a', '', 'b']);
      expect(_lines('a\n', 100), ['a', '']);
      expect(_lines('\na', 100), ['', 'a']);
      expect(_lines('a\n   \nb', 100), ['a', '', 'b']);
      // Cleaned first: a carriage return (with or without a line feed after it) and the line and paragraph
      // separators are line breaks
      expect(_lines(cleanText('a\r\nb'), 100), ['a', 'b']);
      expect(_lines(cleanText('a\rb'), 100), ['a', 'b']);
      expect(_lines(cleanText('a\u2028b\u2029c\u0085d'), 100), ['a', 'b', 'c', 'd']);
    });

    test('a word wider than the whole line is broken between letters', () {
      expect(_lines('abcdefgh', 15), ['abc', 'def', 'gh']);
      expect(_lines('ab abcdefgh', 15), ['ab', 'abc', 'def', 'gh']);
      // What follows goes on after its last piece
      expect(_lines('abcdefgh ij', 30), ['abcdef', 'gh ij']);
      expect(_lines('abcdefgh ij', 25), ['abcde', 'fgh', 'ij']);
    });

    test('a letter outside the basic plane is never cut in two', () {
      expect(_lines('😀😀😀', 5), ['😀', '😀', '😀']);
      expect(_lines('😀😀😀', 10), ['😀😀', '😀']);
    });

    test('the tab and the wide spaces separate words; the no-break spaces and a zero-width mark don\'t', () {
      // The no-break spaces are letters: a word of three letters, broken between them
      expect(_lines('a\u00A0b', 5), ['a', '\u00A0', 'b']);
      expect(_lines('a\u00A0b', 100), ['a\u00A0b']);
      expect(_lines('a\tb', 5), ['a', 'b']);
      expect(_lines('a\u2003b', 5), ['a', 'b']);
      expect(_lines('a\u3000b', 5), ['a', 'b']);
      expect(_lines('a\u202Fb', 5), ['a', '\u202F', 'b']);
      expect(_lines('a\u2007b\u2060c', 100), ['a\u2007b\u2060c']);
      for (final space in [0x1680, 0x2000, 0x2006, 0x2008, 0x200A, 0x205F]) {
        expect(_lines('a${String.fromCharCode(space)}b', 5), ['a', 'b'], reason: space.toRadixString(16));
      }
      // Hyphens, slashes and dashes are letters too
      expect(_lines('ab-cd', 15), ['ab-', 'cd']);
      expect(_lines('a﻿b', 100), ['a﻿b']);
      expect(_lines('a​b', 5), ['a', '​', 'b'], reason: 'a word of three letters, broken between them');
    });

    test('a width below one unit, or none at all, breaks at one unit', () {
      expect(_lines('ab', 0), ['a', 'b']);
      expect(_lines('ab', -5), ['a', 'b']);
      expect(_lines('ab', double.nan), ['a', 'b']);
    });

    test('each line comes with its width', () {
      final laid = TextBreaker.breakLines('hello to\n\nyou', 40, null, _five);
      expect(laid.lines, ['hello to', '', 'you']);
      expect(laid.widths, [40, 0, 15]);
    });

    test('widths are measured on the whole line', () {
      final asked = <String>[];
      TextBreaker.breakLines('aa bb cc', 100, null, (line) {
        asked.add(line);
        return _five(line);
      });
      expect(asked, ['aa', 'aa bb', 'aa bb cc', 'aa bb cc']);
    });

    test('the time limit is looked at between words', () {
      var now = 0;
      MsgClock.micros = () => now;
      final deadline = Deadline(const Duration(milliseconds: 1));
      var measured = 0;
      expect(
        () => TextBreaker.breakLines('one two three four five six', 1000, deadline, (line) {
          measured++;
          now += 400;
          return _five(line);
        }),
        throwsA(isA<BudgetExceeded>()),
      );
      expect(measured, 3, reason: 'stopped at the word after the limit passed');
    });
  });

  group('which weight draws a wanted weight', () {
    test('the exact weight when the font has it', () {
      expect(pickWeight(600, [400, 600, 700]), 600);
      expect(pickWeight(400, [400]), 400);
    });

    test('above 500 the next heavier one, else the heaviest lighter one', () {
      expect(pickWeight(600, [400, 700, 900]), 700);
      expect(pickWeight(800, [400, 700]), 700);
      expect(pickWeight(900, [100, 300]), 300);
    });

    test('below 400 the next lighter one, else the lightest heavier one', () {
      expect(pickWeight(300, [100, 200, 400]), 200);
      expect(pickWeight(200, [400, 700]), 400);
      expect(pickWeight(100, [300, 900]), 300);
    });

    test('from 400 to 500 the closest, the heavier of two equally close', () {
      expect(pickWeight(400, [300, 500]), 500);
      expect(pickWeight(500, [400, 600]), 600);
      expect(pickWeight(450, [400, 700]), 400);
      expect(pickWeight(500, [100, 600]), 600);
      expect(pickWeight(450, [100, 900]), 100);
      expect(pickWeight(400, [700]), 700);
      expect(pickWeight(500, [300]), 300);
    });

    test('a font that names no weights has them all', () {
      for (var weight = 100; weight <= 900; weight += 100) {
        expect(pickWeight(weight, const []), weight);
      }
    });
  });

  group('letters that get letter spacing', () {
    test('every character except the combining marks that sit on a letter', () {
      expect(letters(''), 0);
      expect(letters('abc'), 3);
      expect(letters('a b'), 3);
      expect(letters('é'), 1);
      expect(letters('éẹ̀'), 2);
      // A mark at the very start is a cluster of its own
      expect(letters('\u0300'), 1);
      expect(letters('\u036F\u0370'), 2);
      expect(letters('a\u036F\u0370'), 2);
    });

    test('a mark that only says which way text runs is part of the letter it touches', () {
      // A value that fills a placeholder is drawn between U+2068 and U+2069
      expect(letters('\u2068Ada\u2069'), 3);
      expect(letters('Hi \u2068Ada\u2069!'), 7);
      expect(letters('\u200Eabc\u200F'), 3);
      for (final mark in [0x200E, 0x200F, 0x2066, 0x2067, 0x2068, 0x2069]) {
        expect(letters('a${String.fromCharCode(mark)}b'), 2, reason: mark.toRadixString(16));
        expect(Clusters.isDirection(mark), isTrue);
      }
      // Its neighbours are not such marks
      for (final other in [0x200D, 0x200C, 0x2065, 0x206A, 0x202A, 0x061C]) {
        expect(Clusters.isDirection(other), isFalse, reason: other.toRadixString(16));
      }
      // Nothing but such marks: no letter at all
      expect(letters('\u2068\u2069'), 0);
      expect(letters('\u200E'), 0);
    });

    test('a word is never broken beside such a mark', () {
      // After the mark at the start comes the first letter, in the same piece; the mark at the end stays with
      // the last letter
      expect(Clusters.ends('\u2068Ada\u2069', 0, 5), [2, 3, 5]);
      // One that opens an isolate goes with the letter after it, the others with the letter before them
      expect(Clusters.ends('a\u2069\u2068b', 0, 4), [2, 4]);
      expect(Clusters.ends('a\u2068b', 0, 3), [1, 3]);
      expect(Clusters.ends('a\u200Eb', 0, 3), [2, 3]);
      // With nothing on its side, the other side
      expect(Clusters.ends('\u2069ab', 0, 3), [2, 3]);
      expect(Clusters.ends('ab\u2068', 0, 3), [1, 3]);
      // A mark that sits on a letter doesn't reach over a waiting direction mark to the letter before
      expect(Clusters.ends('a\u2068\u0301', 0, 3), [1, 3]);
      expect(Clusters.ends('\u2068\u2069', 0, 2), [2], reason: 'the text\'s own end, and no letter');
    });

    test('a text of nothing but such marks, spaces and line breaks has no lines', () {
      expect(TextBreaker.isBlank('\u2068\u2069'), isTrue);
      expect(TextBreaker.isBlank(' \u200E\n\u200F '), isTrue);
      expect(TextBreaker.isBlank('\u2068a\u2069'), isFalse);
    });

    test('a character outside the basic plane counts once', () {
      expect(letters('😀'), 1);
      expect(letters('a😀b'), 3);
    });
  });
}
