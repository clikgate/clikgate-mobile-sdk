import 'dart:ui' as ui;

import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/view/painters.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import '../layout/support.dart';

/// The contract's texts of the order a screen shows, and the order an eye that reads from the left sees each
/// on a phone: every line set from its own first strong character.
const List<(String, String)> shown = [
  ('\u05bePIN\u05beyour\u05beEnter', 'Enter\u05beyour\u05bePIN\u05be'),
  ('\u05d0 card number \u200fEnter your', 'Enter your\u200f card number \u05d0'),
  ('\u05be4567\u05be123\u05be0803 \u05becall', 'call\u05be 0803\u05be123\u05be4567\u05be'),
  ('\u05d0 4567 Call 0803', 'Call 0803 4567 \u05d0'),
  ('\u05d0 1,500.50 \u05d0 12:30 \u05d0', '\u05d0 12:30 \u05d0 1,500.50 \u05d0'),
  ('Hello \u05e9\u05dc\u05d5\u05dd PayEase', 'Hello \u05dd\u05d5\u05dc\u05e9 PayEase'),
  ('\u05beyour\u05beEnter\nPIN \u05d0 now', 'Enter\u05beyour\u05be\nPIN \u05d0 now'),
  ('PIN \u0661 your \u0661 Enter', 'PIN \u0661 your \u0661 Enter'),
  ('\u05beP\u0301IN\u05be\u24ce\u24c4\u24ca\u24c7\u05beEnter', 'Enter\u05be\u24ce\u24c4\u24ca\u24c7\u05beP\u0301IN\u05be'),
  ('\u0645\u0631\u062d\u0628\u0627', '\u0627\u0628\u062d\u0631\u0645'),
  ('Enter your PIN', 'Enter your PIN'),
];

/// The characters of a painted line from left to right, as the text engine placed them. A letter is taken with
/// the marks that sit on it.
String seen(TextPainter painter, String line) {
  final at = <(double, int, String)>[];
  for (var i = 0; i < line.length;) {
    var end = i + 1;
    while (end < line.length && _mark(line.codeUnitAt(end))) {
      end++;
    }
    final boxes = painter.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: end));
    at.add((boxes.isEmpty ? -1 : boxes.first.left, i, line.substring(i, end)));
    i = end;
  }
  at.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  return [for (final (_, _, text) in at) text].join();
}

bool _mark(int unit) => unit >= 0x300 && unit <= 0x36f;

void main() {
  final plan = planOf(layout(box('root', [b('t', 'text', {'text': 't'})])), texts: {'t': 'x'});
  DrawContext contextFor(bool rtl) => DrawContext(
        MessageSession(const MessageRef('iam_direction', 1)),
        plan.frames.single,
        RenderEnvironment(availableWidth: 360, rtl: rtl),
        const {},
        const {},
        null,
      );

  List<TextPainter> paint(String text, bool rtl) {
    final laid = TextBreaker.breakLines(text, 10000, null, (line) => line.length * 10.0);
    return contextFor(rtl).lines(
      PlacedText(laid.lines, laid.widths, 10, 400, 12, 0, 1, false, laid.fromRight),
      0xFF000000,
    );
  }

  test('each line is set from its own paragraph\'s side, whatever the message\'s direction', () {
    for (final rtl in [false, true]) {
      final painters = paint('Hello\n\u05e9\u05dc\u05d5\u05dd\n\u2068Ngozi\u2069 \u0645\u0631\u062d\u0628\u0627\n123', rtl);
      expect([for (final painter in painters) painter.textDirection],
          [ui.TextDirection.ltr, ui.TextDirection.rtl, ui.TextDirection.rtl, ui.TextDirection.ltr]);
      for (final painter in painters) {
        painter.dispose();
      }
    }
  });

  test('a placed text that says no side follows the message\'s direction', () {
    for (final rtl in [false, true]) {
      final painters = contextFor(rtl).lines(const PlacedText(['12:30'], [50], 10, 400, 12, 0, 1, false), 0xFF000000);
      expect(painters.single.textDirection, rtl ? ui.TextDirection.rtl : ui.TextDirection.ltr);
      painters.single.dispose();
    }
  });

  test('the contract\'s texts are shown in the order its first reading from the left reads them', () {
    for (final (text, wanted) in shown) {
      for (final rtl in [false, true]) {
        final painters = paint(text, rtl);
        final lines = text.split('\n');
        final got = [for (var i = 0; i < lines.length; i++) seen(painters[i], lines[i])].join('\n');
        expect(got.replaceAll('\u200f', ''), wanted.replaceAll('\u200f', ''),
            reason: '${text.runes.map((r) => r.toRadixString(16)).join(' ')} in a ${rtl ? 'right' : 'left'}-to-left message');
        for (final painter in painters) {
          painter.dispose();
        }
      }
    }
  });
}
