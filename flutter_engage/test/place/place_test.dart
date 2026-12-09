import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/place/place.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

void main() {
  messageTest('an empty place takes no space at all, and leaves no gap between its neighbours', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [
      SizedBox(key: Key('above'), height: 50),
      ClikgatePlace('home_top'),
      SizedBox(key: Key('below'), height: 50),
    ]));
    await kit.settle();
    expect(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height, 0);
    expect(tester.getTopLeft(find.byKey(const Key('below'))).dy, tester.getBottomLeft(find.byKey(const Key('above'))).dy);
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events, isEmpty);
    expectNothingEscaped(tester);
  });

  messageTest('a message opens the place to its final height in one animation and is reported shown once', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(key: Key('below'), height: 50)]));
    // Prepared off the screen first: nothing of it is there yet
    expect(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height, 0);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    final heights = <double>[];
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      heights.add(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height);
    }
    final full = heights.last;
    expect(full, greaterThan(60));
    for (var i = 1; i < heights.length; i++) {
      expect(heights[i], greaterThanOrEqualTo(heights[i - 1]), reason: 'it only grows, to one final height');
    }
    expect(tester.getTopLeft(find.byKey(const Key('below'))).dy, full);
    // The frame is the 360-unit design scaled evenly to the place's width, to 540 at most: in a wider place
    // (this test screen is 800 wide) it sits in the middle
    expect(tester.getSize(find.byType(MessageSurface)).width, 540);
    expect(tester.getTopLeft(find.byType(MessageSurface)).dx, 130);
    expect(kit.heard.events, ['shown iam_card #1']);
    await kit.settle();
    expectNothingEscaped(tester);
  });

  messageTest('with animations switched off the place opens in one step', (tester, kit) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    final first = tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height;
    expect(first, greaterThan(60));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height, first);
  });

  messageTest('the same message is drawn again where it is when its words or its look change: one showing', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    final height = tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height;

    // Another language: longer words
    kit.source.places['home_top'] = one(requestOf('iam_card', texts: {
      ...cardTexts,
      't_body': 'A much longer line of text that needs more than one line to be shown in full, and then some more.',
    }));
    kit.runtime.invalidate();
    final seen = <double>[];
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 5));
      seen.add(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height);
    }
    expect(seen.every((h) => h >= height), isTrue, reason: 'the place is never closed or empty on the way');
    expect(seen.last, greaterThan(height));
    // The theme changed (a look the source names)
    kit.source.places['home_top'] = one(requestOf('iam_card', look: 'theme-2'));
    kit.runtime.invalidate();
    await kit.settle();
    expect(kit.heard.events, ['shown iam_card #1', 'redrawn iam_card #1', 'redrawn iam_card #1']);
    // Asking again with nothing changed draws nothing
    kit.runtime.invalidate();
    await kit.settle();
    expect(kit.heard.of('redrawn').length, 2);
    expect(Safety.live.length, 1, reason: 'the drawings before were given back');
    expectNothingEscaped(tester);
  });

  messageTest('another message takes the place in one step; nothing eligible closes it', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_first'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    kit.source.places['home_top'] = one(requestOf('iam_second'));
    kit.runtime.invalidate();
    await kit.settle();
    expect(kit.heard.events, ['shown iam_first #1', 'hidden iam_first #1 replaced', 'shown iam_second #2']);
    kit.source.places['home_top'] = null;
    kit.runtime.invalidate();
    await kit.settle();
    expect(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height, 0);
    expect(kit.heard.events.last, 'hidden iam_second #2 gone');
    expect(Safety.live, isEmpty);
  });

  messageTest('a place gets its message again at the new width when the screen changes size', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(tester.getSize(find.byType(MessageSurface)).width, 540, reason: 'never wider than 540');
    tester.view.physicalSize = const Size(400 * 3, 800 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await kit.settle();
    expect(tester.getSize(find.byType(MessageSurface)).width, 400);
    expect(kit.heard.events, ['shown iam_card #1', 'redrawn iam_card #1']);
  });

  messageTest('a place that leaves while its message is being got ready gets nothing, and nothing is left behind', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    kit.source.delay = const Duration(milliseconds: 50);
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await tester.pump(const Duration(milliseconds: 10));
    // The screen closes before the message is ready
    await tester.pumpWidget(kit.app(const [SizedBox(height: 10)]));
    await kit.settle();
    expect(kit.heard.events, isEmpty);
    expect(Safety.live, isEmpty);
    expect(kit.runtime.places, isEmpty);
    expectNothingEscaped(tester);
  });

  messageTest('a place that comes back on a rebuilt screen within five seconds takes its showing up again', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top', key: Key('a'))]));
    await kit.settle(const Duration(milliseconds: 1500));
    expect(kit.heard.of('viewed'), hasLength(1));
    // The screen is rebuilt (a rotation the app doesn't handle itself): a new place with the same key
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top', key: Key('b'))]));
    await kit.settle(const Duration(milliseconds: 1500));
    expect(kit.heard.of('shown'), ['shown iam_card #1', 'shown iam_card #1']);
    expect(kit.heard.of('viewed'), hasLength(1), reason: 'one look at a banner is one view');
    // Much later it is a new showing
    await tester.pumpWidget(kit.app(const [SizedBox(height: 10)]));
    await kit.settle(const Duration(seconds: 6));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top', key: Key('c'))]));
    await kit.settle(const Duration(milliseconds: 1500));
    expect(kit.heard.of('shown').last, 'shown iam_card #2');
    expect(kit.heard.of('viewed'), hasLength(2));
  });

  messageTest('a place in a row that gives it no width shows nothing and says so once in the debug log', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [
      Row(children: [ClikgatePlace('home_top'), Text('x')]),
    ]));
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.log.where((line) => line.contains('no width')), hasLength(1));
    expectNothingEscaped(tester);
  });

  messageTest('while messages are paused or the add-on is off, places are empty and nothing is asked or drawn', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    kit.runtime.gate.manifestSays(false, 'paused');
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height, 0);
    final asked = kit.source.asked;
    kit.runtime.invalidate();
    await kit.settle();
    expect(kit.source.asked, asked, reason: 'the source is not even asked while paused');
    kit.runtime.gate.manifestSays(true, null);
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    ClikgateMessages.setEnabled(false);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(Safety.live, isEmpty);
  });

  messageTest('with nothing published a place does nothing at all', published: false, (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(kit.source.asked, 0);
    expect(kit.transport.sent, isEmpty);
    expect(find.byType(MessageSurface), findsNothing);
  });

  messageTest('a button\'s tap reaches the performer as a checked action; a message in a place stays after it', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    await tester.tap(find.bySemanticsLabel('Got it'));
    await kit.settle();
    expect(kit.performer.done, ['close']);
    expect(kit.heard.of('tapped'), ['tapped iam_card #1 go close']);
    expect(find.byType(MessageSurface), findsOneWidget);
    // The words are there for a screen reader, the heading marked as one
    expect(find.bySemanticsLabel('Welcome'), findsOneWidget);
    expect(tester.getSemantics(find.bySemanticsLabel('Welcome')).getSemanticsData().flagsCollection.isHeader, isTrue);
  });

  messageTest('a handler of the app\'s that throws is reported as action_failed and the message stays up', (tester, kit) async {
    kit.performer.throws = StateError('the app');
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
    }
    expect(find.byType(MessageSurface), findsOneWidget);
    expect(reasonsFor(kit, 'iam_card'), ['action_failed']);
    expect(Safety.tripped, isFalse);
    expect(kit.performer.done.length, 4, reason: 'the handler runs again on the next tap');
    expectNothingEscaped(tester);
  });
}
