import 'dart:convert';
import 'dart:io';

import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

/// Each paragraph is set from its own first strong character (a letter, or a right-to-left character, by the
/// published tables), whatever the language, the app or the phone. These are the sides the published text rules
/// read a text in: the lines their first reading from the left turns are the lines set from the right.
void main() {
  final data = jsonDecode(File('../shared/signing/data.json').readAsStringSync()) as Map<String, Object?>;

  /// Every box of a plan, without its words.
  List<String> boxes(MessagePlan plan) => [
        for (final frame in plan.frames)
          for (final block in frame.blocks)
            '${block.block.id} ${block.x},${block.y} ${block.w}x${block.h} ${block.text?.widths} ${block.caption?.widths}',
      ];

  List<bool> sidesOf(String text, [double width = 1000]) =>
      TextBreaker.breakLines(text, width, null, (line) => line.runes.length * 5.0).fromRight;

  test('the contract\'s texts of the order a screen shows, each line from its first strong character', () {
    // A text and, for each of its lines, whether it is set from the right
    const cases = [
      ('\u05bePIN\u05beyour\u05beEnter', [true]),
      ('\u05d0 card number \u200fEnter your', [true]),
      ('\u05be4567\u05be123\u05be0803 \u05becall', [true]),
      ('\u05d0 4567 Call 0803', [true]),
      ('\u05d0 1,500.50 \u05d0 12:30 \u05d0', [true]),
      ('Hello \u05e9\u05dc\u05d5\u05dd PayEase', [false]),
      ('\u05beyour\u05beEnter\nPIN \u05d0 now', [true, false]),
      ('PIN \u0661 your \u0661 Enter', [false]),
      ('\u05beP\u0301IN\u05be\u24ce\u24c4\u24ca\u24c7\u05beEnter', [true]),
      ('\u0645\u0631\u062d\u0628\u0627', [true]),
      ('Enter your PIN', [false]),
    ];
    for (final (text, sides) in cases) {
      expect(sidesOf(text), sides, reason: text);
    }
  });

  test('what comes before the first letter sets nothing', () {
    const cases = [
      // Digits of every script, spaces, punctuation, symbols and marks
      ('123 \u05d0', true),
      ('\u00ab\u05d0\u00bb Hello', true),
      ('\u00ab Hello \u05d0', false),
      ('\u06f1\u06f2 abc \u05d0', false),
      ('\u0967 \u05d0 abc', true),
      ('\u{1f600} \u05d0', true),
      ('\u20a6500 \u0645\u0631\u062d\u0628\u0627', true),
      ('\u0301\u05d0', true),
      ('', false),
      ('  12:30 !', false),
      // Letters beyond A to Z are letters
      ('\u1ecc\u0300j\u1ecd \u0645', false),
      ('\u0253\u0257\u0199 \u05d0', false),
      ('\u4f60\u597d \u05d0', false),
      ('\u0928\u092e\u0938\u094d\u0924\u0947 \u05d0', false),
      ('\u2103 \u05d0', false),
      // Right-to-left characters beyond the basic plane, and the Arabic-Indic digits, are right-to-left
      ('\u{1e900}\u{1e901} abc', true),
      ('\u0661 abc', true),
      // The direction marks
      ('\u200f abc', true),
      ('\u061c abc', true),
      ('\u200e\u05d0', false),
    ];
    for (final (text, right) in cases) {
      expect(Paragraphs.fromRight(text), right, reason: text.runes.map((r) => r.toRadixString(16)).join(' '));
    }
  });

  test('a value filled in as a piece of its own is passed over', () {
    expect(Paragraphs.fromRight('\u2068Ngozi\u2069 \u0623\u0631\u0633\u0644'), isTrue);
    expect(Paragraphs.fromRight('\u2068\u0645\u062d\u0645\u062f\u2069 sent you a gift'), isFalse);
    // Nested, and an isolate that never ends hides the rest of its paragraph
    expect(Paragraphs.fromRight('\u2068a\u2068b\u2069c\u2069\u05d0'), isTrue);
    expect(Paragraphs.fromRight('\u2068abc \u05d0'), isFalse);
    expect(Paragraphs.fromRight('\u2069abc'), isFalse);
  });

  test('every line of a paragraph takes its paragraph\'s side; a paragraph ends at every line end', () {
    // One paragraph broken into three lines
    expect(sidesOf('\u05d0\u05d1 cd ef', 15), [true, true, true]);
    expect(sidesOf('ab \u05d0\u05d1 \u05d2\u05d3', 15), [false, false, false]);
    // Paragraphs of their own, and an empty one between them
    expect(sidesOf('\u05d0\n\nabc\n\u0645'), [true, false, false, true]);
    // A line end the breaker treats as a space still starts a paragraph of its own
    expect(sidesOf('abc\u2029\u05d0\u05d1', 20), [false, true]);
    expect(sidesOf('\u05d0\u05d1\r\nabc', 1000), [true, false]);
    // A word wider than the line, broken between letters
    expect(sidesOf('\u05d0\u05d1\u05d2\u05d3\u05d4\u05d5', 10), [true, true, true]);
    // Nothing but spaces has no lines
    expect(sidesOf('   '), isEmpty);
  });

  test('the tables are the published ones', () {
    final ranges = [for (final range in data['right_to_left']! as List<Object?>) ...(range! as List<Object?>).cast<int>()];
    expect(Paragraphs.rightToLeft, ranges);
    for (var i = 0; i < ranges.length; i += 2) {
      for (final point in {ranges[i], (ranges[i] + ranges[i + 1]) >> 1, ranges[i + 1]}) {
        expect(Paragraphs.sideOf(point), 1, reason: point.toRadixString(16));
      }
    }
    for (final point in (data['right_to_left_marks']! as List<Object?>).cast<int>()) {
      expect(Paragraphs.sideOf(point), 1);
    }
    expect(Paragraphs.sideOf(data['left_to_right_mark']! as int), -1);
    for (var point = 0; point < 0x80; point++) {
      final letter = (point >= 0x41 && point <= 0x5a) || (point >= 0x61 && point <= 0x7a);
      expect(Paragraphs.sideOf(point), letter ? -1 : 0, reason: '$point');
    }
    // The characters that end a line
    final ends = (data['line_ends']! as List<Object?>).cast<String>();
    for (var unit = 0; unit < 0x3000; unit++) {
      expect(Paragraphs.isLineEnd(unit), ends.contains(String.fromCharCode(unit)), reason: '$unit');
    }
    // A few of the characters the folding table reads as no letter: separators, marks, digits, invisible ones
    for (final point in [0x80, 0xa0, 0xab, 0xbb, 0x300, 0x36f, 0x966, 0x6f0, 0x200b, 0x2066, 0x20a6, 0xfe0f]) {
      expect(Paragraphs.sideOf(point), 0, reason: point.toRadixString(16));
    }
    for (final point in [0x1f600, 0x1f44d, 0x10fffd]) {
      expect(Paragraphs.sideOf(point), 0, reason: point.toRadixString(16));
    }
    // And a few it reads as letters (the multiplication sign is read as an x)
    for (final point in [0xd7, 0xc0, 0xe9, 0x1ecd, 0x253, 0x3b1, 0x431 + 1, 0x915, 0x4e00, 0xac00, 0x2103, 0x10000]) {
      expect(Paragraphs.sideOf(point), -1, reason: point.toRadixString(16));
    }
  });

  test('the layout sets each line\'s side and moves no box', () {
    final content = layout(box('root', [
      b('t', 'text', {'text': 't_text'}),
      b('h', 'heading', {'text': 't_head'}),
      b('p', 'progress', {
        'goal_keys': ['a'],
        'label': 't_caption',
      }),
    ]));
    const mixed = {
      't_text': 'Hello\n\u05e9\u05dc\u05d5\u05dd world',
      't_head': '\u0645\u0631\u062d\u0628\u0627 PayEase',
      't_caption': '\u05d0 of 3',
    };
    // The same texts with every right-to-left letter written as a Latin one: the meter measures them alike
    final latin = {for (final entry in mixed.entries) entry.key: entry.value.replaceAll(RegExp('[\u0590-\u06ff]'), 'x')};
    for (final rtl in [false, true]) {
      final plan = planOf(content, texts: mixed, rtl: rtl);
      final frame = plan.frames.single;
      expect(placed(frame, 't').text!.fromRight, [false, true]);
      expect(placed(frame, 'h').text!.fromRight, [true]);
      expect(placed(frame, 'p').caption!.fromRight, [true]);
      expect(boxes(plan), boxes(planOf(content, texts: latin, rtl: rtl)));
      final plain = planOf(content, texts: latin, rtl: rtl).frames.single;
      expect(placed(plain, 't').text!.fromRight, [false, false]);
    }
  });
}
