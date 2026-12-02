import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/model.dart' show BlockKind;
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/blocks/gauge.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

const Map<String, Object?> _frameTap = {'type': 'deep_link', 'path': '/frame'};
const ActionPolicy _policy = ActionPolicy(appSchemes: ['example']);

/// A card with a heading, a text and a button that closes, and a tap on the whole card.
Map<String, Object?> tappable() => cardLayout(extra: {'tap_action': _frameTap});

/// What a screen reader goes through, in its order, as `label [button] [tap]`.
List<String> walk(WidgetTester tester) => [
      for (final node in tester.semantics.simulatedAccessibilityTraversal())
        if (node.label.isNotEmpty || node.getSemanticsData().hasAction(SemanticsAction.tap))
          [
            node.label,
            if (node.getSemanticsData().flagsCollection.isButton) 'button',
            if (node.getSemanticsData().hasAction(SemanticsAction.tap)) 'tap',
          ].join(' '),
    ];

/// The screen reader's double tap on the node [label] that offers a tap.
void readerTap(WidgetTester tester, String label) => tester.semantics.tap(find.semantics
    .byPredicate((node) => node.label == label && node.getSemanticsData().hasAction(SemanticsAction.tap))
    .first);

/// A point inside the message beside its blocks: in its padding.
Offset beside(WidgetTester tester) => tester.getTopLeft(find.byType(MessageSurface).first) + const Offset(4, 4);

void main() {
  messageTest('a message tapped as a whole is read in layout order, its tap offered by one named node',
      (tester, kit) async {
    kit.performer.closes = false;
    kit.source.places['home_top'] = one(requestOf('iam_card', layout: tappable(), policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(walk(tester), ['Welcome button tap', 'A short line of text.', 'Got it button tap']);
    readerTap(tester, 'Welcome');
    // One tap at a time: the next one counts once the first has been carried out
    await tester.pump();
    readerTap(tester, 'Got it');
    await kit.settle();
    expect(kit.performer.done, ['appPath /frame', 'close']);
    expect(kit.heard.of('tapped'), ['tapped iam_card #1 - appPath', 'tapped iam_card #1 go close']);
    expectNothingEscaped(tester);
  });

  messageTest('without a tap on the whole message, its blocks are read in order and nothing else is',
      (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(walk(tester), ['Welcome', 'A short line of text.', 'Got it button tap']);
  });

  messageTest('the order is the layout\'s, not the boxes\' places on the frame nor how high they lie',
      (tester, kit) async {
    Map<String, Object?> at(double y, int z) => {
          'position': {'x': 16, 'y': y, 'w': 300, 'h': 30, 'z': z},
        };
    kit.source.places['home_top'] = one(requestOf(
      'iam_layers',
      policy: _policy,
      layout: {
        'schema_version': 1,
        'design_mode': 'custom',
        'tap_action': _frameTap,
        'root': {
          'id': 'root',
          'type': 'container',
          'direction': 'layered',
          'style': {'background': '#FFFFFF'},
          'children': [
            {'id': 'title', 'type': 'heading', 'text': 't_title', 'style': at(120, 2)},
            {'id': 'body', 'type': 'text', 'text': 't_body', 'style': at(10, 0)},
            {
              'id': 'go',
              'type': 'button',
              'text': 't_go',
              'action': {'type': 'close'},
              'style': at(60, 1)
            },
          ],
        },
      },
    ));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(walk(tester), ['Welcome button tap', 'A short line of text.', 'Got it button tap']);
  });

  messageTest('a message tapped as a whole is one button that says its heading once', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card', layout: tappable(), policy: _policy));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    final read = walk(tester);
    expect(read.where((line) => line.startsWith('Welcome')), ['Welcome button tap']);
    final frame = find.semantics.byLabel('Welcome').evaluate().single;
    expect(frame.getSemanticsData().flagsCollection.isButton, isTrue);
  });

  messageTest('a countdown says its label and the time left, kept up to date; one without a label still says the time',
      (tester, kit) async {
    final to = DateTime.fromMillisecondsSinceEpoch(MsgClock.wallMs() ~/ 1000 * 1000, isUtc: true)
        .add(const Duration(days: 1, hours: 2, minutes: 3, seconds: 30));
    final at = '${to.toIso8601String().split('.').first}Z';
    // The add-on's own countdown painter
    kit.runtime.painters.register(BlockKind.countdown, const GaugePainter());
    kit.source.places['home_top'] = one(requestOf('iam_count',
        layout: cardLayout(children: [
          {'id': 'count', 'type': 'countdown', 'to': at, 'label': 't_title'},
          {'id': 'bare', 'type': 'countdown', 'to': at},
        ])));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    final nodes = [
      for (final node in tester.semantics.simulatedAccessibilityTraversal())
        if (node.getSemanticsData().value.isNotEmpty) node.getSemanticsData(),
    ];
    expect(nodes.map((n) => n.label), ['Welcome', '']);
    final first = nodes.first.value;
    expect(first, matches(RegExp(r'^1 days, 2 hours, 3 minutes and \d+ seconds left$')));
    await tester.pump(const Duration(seconds: 5));
    final later = tester.semantics.simulatedAccessibilityTraversal().firstWhere((n) => n.label == 'Welcome').getSemanticsData();
    expect(later.value, isNot(first), reason: 'the time left as it is when it is read');
    expect(later.value, matches(RegExp(r'^1 days, 2 hours, 3 minutes and \d+ seconds left$')));
    expect(later.flagsCollection.isLiveRegion, isFalse, reason: 'nothing is announced by itself');
  });

  messageTest('a picture names the message when it has no heading', (tester, kit) async {
    final assets = await storedPicture(kit);
    final layout = cardLayout(extra: {
      'tap_action': _frameTap
    }, children: [
      {
        'id': 'pic',
        'type': 'image',
        'asset_id': 'ias_01JFIXTURESQUARE0000000000',
        'alt': 't_alt',
        'style': {'width': 120, 'height': 120}
      },
      {'id': 'body', 'type': 'text', 'text': 't_body'},
    ]);
    kit.source.places['home_top'] = PlaceContent([
      RenderRequest(
        ref: const MessageRef('iam_pic', 1),
        message: requestOf('x', layout: layout).message,
        texts: const {'t_body': 'A short line of text.', 't_alt': 'A picture of a square'},
        policy: _policy,
        assets: assets,
      ),
    ]);
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await settleReal(tester, kit);
    expect(walk(tester), ['A picture of a square button tap', 'A short line of text.']);
  });

  group('touches are as they were', () {
    messageTest('in a place: the button runs its own action only, a tap beside it the message\'s', (tester, kit) async {
      kit.performer.closes = false;
      kit.source.places['home_top'] = one(requestOf('iam_card', layout: tappable(), policy: _policy));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      expect(kit.performer.done, ['close']);
      await tester.tapAt(beside(tester));
      await kit.settle();
      expect(kit.performer.done, ['close', 'appPath /frame']);
      expect(kit.heard.of('tapped'), ['tapped iam_card #1 go close', 'tapped iam_card #1 - appPath']);
      expect(find.byType(MessageSurface), findsOneWidget);
      expectNothingEscaped(tester);
    });

    // A pop-up has no tap on the whole message (only banners, cards and slides do): a tap beside its button is
    // nobody's, and its button runs its own action
    messageTest('in a pop-up: a tap beside the button does nothing; the button runs its action', (tester, kit) async {
      await tester.pumpWidget(kit.app(const []));
      kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog', policy: _policy)));
      await kit.settle();
      expect(walk(tester), containsAllInOrder(<String>['Welcome', 'A short line of text.', 'Got it button tap']));
      await tester.tapAt(beside(tester));
      await kit.settle();
      expect(kit.performer.done, isEmpty);
      expect(find.byType(MessageSurface), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      expect(kit.performer.done, ['close']);
      expect(kit.heard.of('tapped'), ['tapped iam_pop #1 go close']);
      expect(find.byType(MessageSurface), findsNothing, reason: 'a pop-up closes after a tap');
      expectNothingEscaped(tester);
    });

    messageTest('in a carousel slide: the button runs its own action only, a tap beside it the slide\'s',
        (tester, kit) async {
      kit.performer.closes = false;
      final layout = carouselLayout(3, carousel: {'movement': 'swipe'});
      final slide = (layout['slides']! as List<Object?>).first! as Map<String, Object?>;
      slide['tap_action'] = _frameTap;
      ((slide['root']! as Map<String, Object?>)['children']! as List<Object?>).add(<String, Object?>{
        'id': 'go',
        'type': 'button',
        'text': 't_go',
        'action': {'type': 'close'},
      });
      kit.source.places['home_top'] = one(requestOf('iam_car',
          format: 'inline_carousel', layout: layout, texts: {...carouselTexts(3), 't_go': 'Got it'}, policy: _policy));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(walk(tester), containsAllInOrder(<String>['Slide 0 button tap', 'Got it button tap']));
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      await tester.tapAt(beside(tester));
      await kit.settle();
      expect(kit.performer.done, ['close', 'appPath /frame']);
      expect(kit.heard.of('tapped'), ['tapped iam_car #1 go close', 'tapped iam_car #1 - appPath']);
      expectNothingEscaped(tester);
    });
  });
}
