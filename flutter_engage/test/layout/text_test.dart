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
      expect(_lines(' \n\t \n ', 100), isEmpty);
      expect(TextBreaker.breakLines('', 100, null, _five).widths, isEmpty);
    });

    test('a line break in the text starts a line, also an empty one', () {
      expect(_lines('a\nb', 100), ['a', 'b']);
      expect(_lines('a\n\nb', 100), ['a', '', 'b']);
      expect(_lines('a\n', 100), ['a', '']);
      expect(_lines('\na', 100), ['', 'a']);
      expect(_lines('a\n   \nb', 100), ['a', '', 'b']);
      // A carriage return is a space like any other, not a line break of its own
      expect(_lines('a\r\nb', 100), ['a', 'b']);
      expect(_lines('a\rb', 100), ['a\rb']);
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

    test('the no-break space, the tab and the wide spaces separate words; a zero-width mark doesn\'t', () {
      expect(_lines('a b', 5), ['a', 'b']);
      expect(_lines('a\tb', 5), ['a', 'b']);
      expect(_lines('a b', 5), ['a', 'b']);
      expect(_lines('a　b', 5), ['a', 'b']);
      expect(_lines('a b', 5), ['a', 'b']);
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
      expect(letters('̀'), 0);
      expect(letters('ͯͰ'), 1);
    });

    test('a character outside the basic plane counts once', () {
      expect(letters('😀'), 1);
      expect(letters('a😀b'), 3);
    });
  });
}
