import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// A button smaller than a finger needs is drawn as its design says and takes touches in an area of at least
/// 44 logical pixels each way around it.
void main() {
  Map<String, Object?> small(String mode, Map<String, Object?> style) => cardLayout(mode: mode, children: [
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
        {'id': 'body', 'type': 'text', 'text': 't_body'},
        {'id': 'go', 'type': 'button', 'text': 't_go', 'style': style, 'action': <String, Object?>{'type': 'close'}},
      ]);

  messageTest('a small "Match my app" button is 36 tall as drawn and is tapped 4 pixels above and below it',
      (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_small', layout: small('match_app', {'size': 'small'})));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    final box = tester.getRect(find.bySemanticsLabel('Got it'));
    expect(box.height, 36, reason: 'its drawn box and its place in the layout are the design\'s');
    // Just outside the drawn box, inside the touch area
    await tester.tapAt(Offset(box.center.dx, box.top - 3));
    await tester.pump();
    expect(kit.performer.done, ['close']);
    await tester.pump(const Duration(seconds: 4));
    await tester.tapAt(Offset(box.center.dx, box.bottom + 3));
    await tester.pump();
    expect(kit.performer.done, ['close', 'close']);
    // And no further out than a finger needs
    await tester.pump(const Duration(seconds: 4));
    await tester.tapAt(Offset(box.center.dx, box.top - 6));
    await tester.pump();
    expect(kit.performer.done, hasLength(2));
    expectNothingEscaped(tester);
  });

  messageTest('on a narrow phone a design\'s button is drawn smaller and still takes a 44-pixel touch',
      (tester, kit) async {
    tester.view.physicalSize = const Size(300 * 3, 700 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    kit.source.places['home_top'] = one(requestOf('iam_narrow', layout: small('custom', const {})));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    expect(tester.getRect(find.byType(MessageSurface)).width, 300);
    final box = tester.getRect(find.bySemanticsLabel('Got it'));
    // 44 design units on a frame drawn 300 of 360 wide
    expect(box.height, closeTo(44 * 300 / 360, 0.01));
    for (final at in [Offset(box.center.dx, box.top - 3), Offset(box.center.dx, box.bottom + 3)]) {
      kit.performer.done.clear();
      await tester.tapAt(at);
      await tester.pump();
      expect(kit.performer.done, ['close'], reason: '$at is within 22 pixels of its middle');
      await tester.pump(const Duration(seconds: 4));
    }
    kit.performer.done.clear();
    await tester.tapAt(Offset(box.center.dx, box.top - 6));
    await tester.pump();
    expect(kit.performer.done, isEmpty);
  });

  messageTest('the touch area of a small button never takes a tap that is on another button', (tester, kit) async {
    // Half the design's width: buttons are drawn 22 tall, a pixel apart, and each one's touch area reaches
    // over the other's box
    tester.view.physicalSize = const Size(180 * 3, 700 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    kit.source.places['home_top'] = one(requestOf('iam_two',
        layout: cardLayout(rootStyle: {'background': '#FFFFFF', 'padding': 8, 'spacing': 2}, children: [
          {'id': 'a', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
          {
            'id': 'b',
            'type': 'button',
            'text': 't_body',
            'action': {'type': 'custom', 'key': 'open_help'},
          },
        ]),
        policy: const ActionPolicy(customKeys: ['open_help'])));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    final first = tester.getRect(find.bySemanticsLabel('Got it'));
    final second = tester.getRect(find.bySemanticsLabel('A short line of text.'));
    expect(first.height, closeTo(22, 0.01));
    expect(second.top - first.bottom, closeTo(1, 0.01));
    // On each button's own box, its own action, though the other's touch area reaches there
    await tester.tapAt(Offset(first.center.dx, first.bottom - 2));
    await tester.pump();
    expect(kit.performer.done, ['close']);
    await tester.pump(const Duration(seconds: 4));
    await tester.tapAt(Offset(second.center.dx, second.top + 2));
    await tester.pump();
    expect(kit.performer.done, ['close', 'custom open_help']);
  });
}
