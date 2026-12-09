import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/carousel/carousel.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/model.dart' show BlockKind;
import 'package:clikgate_engage/src/place/place.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

RenderRequest carousel(String id, int slides, {Map<String, Object?>? settings, bool rtl = false}) => requestOf(id,
    format: 'inline_carousel', layout: carouselLayout(slides, carousel: settings), texts: carouselTexts(slides), rtl: rtl);

int front(WidgetTester tester) => tester.state<CarouselState>(find.byType(MessageCarousel)).front;

/// Each slide drawn (on screen or out of sight at a side) and the middle of its surface, left to right.
List<(int, double)> slidesAt(WidgetTester tester) => [
      for (final element in find.byType(MessageSurface).evaluate())
        (
          (element.widget as MessageSurface).frame,
          (element.renderObject! as RenderBox).localToGlobal((element.renderObject! as RenderBox).size.center(Offset.zero)).dx
        ),
    ]..sort((a, b) => a.$2.compareTo(b.$2));

Future<void> frames(WidgetTester tester, [int count = 30]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

void main() {
  for (final slides in [2, 8]) {
    messageTest('a carousel of $slides slides shows, every slide as tall as the tallest, and is one showing', (tester, kit) async {
      final layout = carouselLayout(slides);
      // The second slide is taller than the others
      (((layout['slides']! as List<Object?>)[1]! as Map<String, Object?>)['root']! as Map<String, Object?>)['style'] = {
        'background': '#FFFFFF',
        'padding': [60, 12]
      };
      kit.source.places['home_top'] =
          one(requestOf('iam_car', format: 'inline_carousel', layout: layout, texts: carouselTexts(slides)));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(key: Key('below'), height: 20)]));
      await kit.settle();
      expect(find.byType(MessageCarousel), findsOneWidget);
      expect(kit.heard.of('shown'), ['shown iam_car #1']);
      expect(kit.heard.of('slide'), ['slide iam_car #1 s0 0'], reason: 'the first slide is told when the carousel comes up');
      final height = tester.getSize(find.byType(MessagePlace)).height;
      await tester.drag(find.byType(MessageCarousel), const Offset(-500, 0), warnIfMissed: false);
      await frames(tester);
      expect(front(tester), 1);
      expect(tester.getSize(find.byType(MessagePlace)).height, height, reason: 'the place never changes height between slides');
      expect(tester.getTopLeft(find.byKey(const Key('below'))).dy, height);
      expect(kit.heard.of('slide').last, 'slide iam_car #1 s1 1');
      // Only the slides near the one in front exist as widgets
      expect(tester.widgetList(find.byType(MessageSurface, skipOffstage: false)).length, lessThanOrEqualTo(3));
      await kit.settle();
      expectNothingEscaped(tester);
    });
  }

  messageTest('it moves by itself every five seconds and goes round; a hand can swipe it at any time', (tester, kit) async {
    kit.source.places['home_top'] = one(carousel('iam_car', 3));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(front(tester), 0);
    await tester.pump(const Duration(milliseconds: 4500));
    expect(front(tester), 0);
    await tester.pump(const Duration(milliseconds: 600));
    await frames(tester);
    expect(front(tester), 1);
    await tester.pump(const Duration(seconds: 5));
    await frames(tester);
    expect(front(tester), 2);
    await tester.pump(const Duration(seconds: 5));
    await frames(tester);
    expect(front(tester), 0, reason: 'after the last slide it goes back to the first');
    await tester.drag(find.byType(MessageCarousel), const Offset(-500, 0), warnIfMissed: false);
    await frames(tester);
    expect(front(tester), 1);
    await kit.settle(const Duration(seconds: 6));
  });

  messageTest('the marketer\'s interval is kept; "swipe only" never moves by itself; without loop it stops at the end',
      (tester, kit) async {
    kit.source.places['a'] = one(carousel('iam_three', 2, settings: {'interval_seconds': 3, 'loop': false}));
    kit.source.places['b'] = one(carousel('iam_swipe', 3, settings: {'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a'), ClikgatePlace('b')]));
    await kit.settle();
    int at(int which) => tester.stateList<CarouselState>(find.byType(MessageCarousel)).elementAt(which).front;
    await tester.pump(const Duration(milliseconds: 3100));
    await frames(tester);
    expect(at(0), 1);
    expect(at(1), 0);
    await tester.pump(const Duration(seconds: 30));
    await frames(tester);
    expect(at(0), 1, reason: 'no loop: it stays on the last slide');
    expect(at(1), 0);
  });

  messageTest('a touch stops it, and it starts again five seconds after the finger lifts', (tester, kit) async {
    kit.source.places['home_top'] = one(carousel('iam_car', 3, settings: {'interval_seconds': 3}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    final gesture = await tester.startGesture(tester.getCenter(find.byType(MessageCarousel)));
    await tester.pump(const Duration(seconds: 20));
    expect(front(tester), 0, reason: 'held: it doesn\'t move');
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 4800));
    await frames(tester, 5);
    expect(front(tester), 0);
    await tester.pump(const Duration(milliseconds: 300));
    await frames(tester);
    expect(front(tester), 1);
    await kit.settle();
  });

  messageTest('it stands still off screen, in the background and under a pop-up, and no timer runs meanwhile', (tester, kit) async {
    kit.source.places['home_top'] = one(carousel('iam_car', 3));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 3000)]));
    await kit.settle();
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    final height = tester.getSize(find.byType(MessagePlace)).height;

    // More than half of it scrolled away
    scroll.jumpTo(height * 0.7);
    await tester.pump();
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump(const Duration(seconds: 20));
    expect(front(tester), 0);
    scroll.jumpTo(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 5100));
    await frames(tester);
    expect(front(tester), 1);

    // The app goes to the background
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 20));
    expect(front(tester), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 5100));
    await frames(tester);
    expect(front(tester), 2);

    // A pop-up is open over it
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog')));
    await kit.settle();
    await tester.pump(const Duration(seconds: 20));
    expect(front(tester), 2);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    await tester.pump(const Duration(milliseconds: 5100));
    await frames(tester);
    expect(front(tester), 0);
    await kit.settle();
  });

  for (final setting in ['animations switched off', 'a screen reader on']) {
    messageTest('with $setting it never moves by itself, and next and previous still work', (tester, kit) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = setting.startsWith('animations')
          ? const FakeAccessibilityFeatures(disableAnimations: true)
          : const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      kit.source.places['home_top'] = one(carousel('iam_car', 3));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      await tester.pump(const Duration(seconds: 30));
      expect(front(tester), 0);
      final state = tester.state<CarouselState>(find.byType(MessageCarousel));
      state.next();
      await frames(tester);
      expect(front(tester), 1);
      state.previous();
      await frames(tester);
      expect(front(tester), 0);
      state.show(2);
      await frames(tester);
      expect(front(tester), 2);
      await kit.settle();
    });
  }

  group('it stands still while focus is inside it', () {
    RenderRequest withButtons() {
      final layout = carouselLayout(3);
      for (final slide in (layout['slides']! as List<Object?>).cast<Map<String, Object?>>()) {
        ((slide['root']! as Map<String, Object?>)['children']! as List<Object?>)
            .add({'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'deep_link', 'path': '/go'}});
      }
      return requestOf('iam_car',
          format: 'inline_carousel',
          layout: layout,
          texts: {...carouselTexts(3), 't_go': 'Go'},
          policy: const ActionPolicy(appSchemes: ['example']));
    }

    messageTest('keyboard or switch focus on a button: it never moves by itself; Enter taps the button', (tester, kit) async {
      kit.performer.closes = false;
      kit.source.places['home_top'] = one(withButtons());
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<MessageCarousel>(), isNotNull);
      await tester.pump(const Duration(seconds: 30));
      await frames(tester);
      expect(front(tester), 0);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await kit.settle();
      expect(kit.performer.done, ['appPath /go']);
      // Focus leaves: it moves again after its interval
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 5100));
      await frames(tester);
      expect(front(tester), 1);
      await kit.settle(const Duration(seconds: 6));
    });

    messageTest('a screen reader\'s focus on a button: it never moves by itself', (tester, kit) async {
      kit.source.places['home_top'] = one(withButtons());
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      final go = find.semantics.byLabel('Go');
      tester.semantics.performAction(go, SemanticsAction.didGainAccessibilityFocus);
      await tester.pump(const Duration(seconds: 30));
      await frames(tester);
      expect(front(tester), 0);
      tester.semantics.performAction(go, SemanticsAction.didLoseAccessibilityFocus);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 5100));
      await frames(tester);
      expect(front(tester), 1);
      await kit.settle(const Duration(seconds: 6));
    });
  });

  for (final (mode, brightness, ink) in [('light', Brightness.light, 0xFF6B7280), ('dark', Brightness.dark, 0xFFD1D5DB)]) {
    messageTest('the indicator is drawn in the $mode colour on a $mode screen', (tester, kit) async {
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      kit.source.places['home_top'] = one(carousel('iam_car', 3));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      final indicator = find.descendant(
          of: find.byType(MessageCarousel),
          matching: find.byWidgetPredicate((widget) => widget is CustomPaint && '${widget.painter.runtimeType}' == '_Indicator'));
      expect(indicator, findsOneWidget);
      expect(
          tester.renderObject(indicator),
          paints
            ..rrect(color: Color(ink))
            ..rrect(color: Color((ink & 0x00FFFFFF) | 0x66000000))
            ..rrect(color: Color((ink & 0x00FFFFFF) | 0x66000000)));
      await kit.settle(const Duration(seconds: 6));
    });
  }

  messageTest('one slide left is a single message without dots; none left closes the place', (tester, kit) async {
    final layout = carouselLayout(3);
    final slides = layout['slides']! as List<Object?>;
    // The first slide has ended (the test's clock stands in 2015), the second hides once a goal is reached
    (slides[0]! as Map<String, Object?>)['ends_at'] = '2010-01-01T00:00:00Z';
    (slides[1]! as Map<String, Object?>)['hide_when_goal'] = 'kyc';
    PlaceContent content(int version) => PlaceContent([
          RenderRequest(
            ref: MessageRef('iam_car', version),
            message: requestOf('x', format: 'inline_carousel', layout: layout, texts: carouselTexts(3)).message,
            texts: carouselTexts(3),
            policy: const ActionPolicy(),
            goalsDone: const {'kyc'},
          ),
        ]);
    kit.source.places['home_top'] = content(1);
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    expect(find.byType(MessageCarousel), findsNothing);
    expect(find.byType(MessageSurface), findsOneWidget);
    expect(spoken(tester), contains('Slide 2'));

    // The last one hasn't started yet
    (slides[2]! as Map<String, Object?>)['starts_at'] = '2999-01-01T00:00:00Z';
    kit.source.places['home_top'] = content(2);
    kit.runtime.invalidate();
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(tester.getSize(find.byType(MessagePlace, skipOffstage: false)).height, 0);
    expect(kit.reports, isEmpty, reason: 'nothing to show now is not an error');
    expect(Safety.live, isEmpty);
  });

  messageTest('a slide swiped past in half a second is not counted; the one stayed on is, once; the carousel is one view',
      (tester, kit) async {
    kit.source.places['home_top'] = one(carousel('iam_car', 4, settings: {'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 300));
    final state = tester.state<CarouselState>(find.byType(MessageCarousel));
    // Past the first three slides, half a second each
    for (var i = 1; i <= 3; i++) {
      state.show(i);
      await frames(tester, 30);
    }
    await tester.pump(const Duration(milliseconds: 1200));
    final slides = [
      for (final event in kit.heard.of('viewed'))
        if (!event.contains(' - ')) event.split(' ')[3],
    ];
    expect(slides, ['s3'], reason: 'only the slide that stayed in front for a second');
    expect(kit.heard.of('viewed').where((e) => e.contains(' - ')), hasLength(1), reason: 'one view for the carousel');
    // Back to a slide already counted: not counted again
    state.show(2);
    await frames(tester, 30);
    await tester.pump(const Duration(milliseconds: 1200));
    state.show(3);
    await frames(tester, 30);
    await tester.pump(const Duration(milliseconds: 1200));
    final again = [
      for (final event in kit.heard.of('viewed'))
        if (!event.contains(' - ')) event.split(' ')[3],
    ];
    expect(again, ['s3', 's2']);
  });

  messageTest('a place that rotates several messages counts each message only while its slide is in front', (tester, kit) async {
    kit.source.places['home_top'] = several([
      for (final id in ['iam_a', 'iam_b', 'iam_c'])
        requestOf(id, layout: cardLayout(children: [
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
        ])),
    ]);
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(kit.heard.of('shown'), ['shown iam_a #1', 'shown iam_b #1', 'shown iam_c #1']);
    await tester.pump(const Duration(milliseconds: 300));
    final state = tester.state<CarouselState>(find.byType(MessageCarousel));
    // All three swiped past within about a second
    state.show(1);
    await frames(tester, 20);
    state.show(2);
    await frames(tester, 20);
    expect(kit.heard.of('viewed'), isEmpty);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(kit.heard.of('viewed').map((e) => e.split(' ')[1]), ['iam_c']);
    await kit.settle(const Duration(seconds: 6));
  });

  messageTest('a carousel drawn again stays on its slide', (tester, kit) async {
    kit.source.places['home_top'] = one(carousel('iam_car', 4, settings: {'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    tester.state<CarouselState>(find.byType(MessageCarousel)).show(2);
    await frames(tester);
    kit.source.places['home_top'] = one(requestOf('iam_car',
        format: 'inline_carousel',
        layout: carouselLayout(4, carousel: {'movement': 'swipe'}),
        texts: {...carouselTexts(4), 't_s2': 'Another language'}));
    kit.runtime.invalidate();
    await kit.settle();
    expect(front(tester), 2);
    expect(spoken(tester), contains('Another language'));
    expect(kit.heard.of('redrawn'), ['redrawn iam_car #1']);
  });

  messageTest('a "peek" carousel shows the edge of the next slide; right-to-left runs the other way', (tester, kit) async {
    kit.source.places['a'] = one(carousel('iam_peek', 3, settings: {'slide_size': 'peek', 'movement': 'swipe'}));
    kit.source.places['b'] = one(carousel('iam_rtl', 3, settings: {'movement': 'swipe'}, rtl: true));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a'), ClikgatePlace('b')]));
    await kit.settle();
    final surfaces = tester.widgetList(find.descendant(of: find.byType(MessageCarousel).first, matching: find.byType(MessageSurface)));
    expect(surfaces.length, greaterThanOrEqualTo(2), reason: 'the next slide is already there at the edge');
    // A slide is the place less the edge of the next one and the gap before it, 600 at most (600 of 800 here,
    // at the start); its design frame is drawn 540 wide at most, in the middle of the slide
    final first = find.descendant(of: find.byType(MessageCarousel).first, matching: find.byType(MessageSurface)).first;
    expect(tester.getSize(first).width, 540);
    expect(tester.getCenter(first).dx, 300);
    // In a right-to-left language the next slide comes from the left
    await tester.drag(find.byType(MessageCarousel).last, const Offset(500, 0), warnIfMissed: false);
    await frames(tester);
    expect(tester.stateList<CarouselState>(find.byType(MessageCarousel)).last.front, 1);
    await kit.settle();
  });

  // The track, in a place 800 wide, where a slide is 600 wide at most and more of its neighbours shows; each
  // slide's 540-wide design frame is drawn in its middle
  messageTest('"centered_peek": the slide in front is centred with a neighbour each side, one pitch apart', (tester, kit) async {
    kit.source.places['a'] = one(carousel('iam_c', 3,
        settings: {'slide_size': 'centered_peek', 'slide_gap': 16, 'side_inset': 40, 'movement': 'swipe', 'loop': true}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
    await kit.settle();
    // 800 - 2 x (40 + 16) = 688, so 600 wide, at x = 100; the pitch is 600 + 16
    expect(slidesAt(tester), containsAllInOrder([(2, -216.0), (0, 400.0), (1, 1016.0)]),
        reason: 'with loop on, the last slide peeks before the first');
    tester.state<CarouselState>(find.byType(MessageCarousel)).show(1);
    await frames(tester);
    expect(front(tester), 1);
    expect(slidesAt(tester), containsAllInOrder([(0, -216.0), (1, 400.0), (2, 1016.0)]));
    await kit.settle();
    expectNothingEscaped(tester);
  });

  messageTest('without loop the ends are empty: nothing before the first slide, nothing after the last', (tester, kit) async {
    kit.source.places['a'] = one(carousel('iam_c', 3, settings: {'slide_size': 'centered_peek', 'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
    await kit.settle();
    // The defaults: 800 - 2 x (24 + 8) = 736, so 600 wide, the pitch 608; the slide in front stays centred at
    // the ends
    expect(slidesAt(tester), [(0, 400.0), (1, 1008.0)]);
    tester.state<CarouselState>(find.byType(MessageCarousel)).show(2);
    await frames(tester);
    expect(slidesAt(tester), [(1, -208.0), (2, 400.0)]);
    await kit.settle();
  });

  messageTest('"peek": the slide in front at the start, the gap before the next; the last one stays at the start',
      (tester, kit) async {
    kit.source.places['a'] =
        one(carousel('iam_p', 3, settings: {'slide_size': 'peek', 'slide_gap': 16, 'side_inset': 40, 'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
    await kit.settle();
    // 800 - 40 - 16 = 744, so 600 wide at x = 0; the next one at 600 + 16 (a slide whose middle is left of -300
    // is off the screen)
    expect(slidesAt(tester).where((s) => s.$2 > -300), [(0, 300.0), (1, 916.0)]);
    tester.state<CarouselState>(find.byType(MessageCarousel)).show(2);
    await frames(tester);
    expect(front(tester), 2);
    expect(slidesAt(tester).where((s) => s.$2 > -300), [(2, 300.0)], reason: 'an empty edge after the last slide');
    await kit.settle();
  });

  messageTest('"peek" with loop: the first slide follows the last one at the end', (tester, kit) async {
    kit.source.places['a'] = one(carousel('iam_p', 3, settings: {'slide_size': 'peek', 'movement': 'swipe', 'loop': true}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
    await kit.settle();
    tester.state<CarouselState>(find.byType(MessageCarousel)).show(2);
    await frames(tester);
    // The defaults: 800 - 32 - 8 = 760, so 600 wide, the pitch 608
    expect(slidesAt(tester).where((s) => s.$2 > -300), [(2, 300.0), (0, 908.0)]);
    await kit.settle();
  });

  messageTest('right to left the track is mirrored: "peek" puts the slide at the right, the next one to its left',
      (tester, kit) async {
    kit.source.places['a'] = one(carousel('iam_r', 3,
        settings: {'slide_size': 'peek', 'slide_gap': 16, 'side_inset': 40, 'movement': 'swipe'}, rtl: true));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
    await kit.settle();
    // 600 wide at x = 800 - 600 (a slide whose middle is right of 1100 is off the screen)
    expect(slidesAt(tester).where((s) => s.$2 < 1100), [(1, -116.0), (0, 500.0)]);
    await tester.drag(find.byType(MessageCarousel), const Offset(500, 0), warnIfMissed: false);
    // The swipe springs to its slide
    await frames(tester, 120);
    expect(front(tester), 1);
    expect(slidesAt(tester).where((s) => s.$2 < 1100), [(2, -116.0), (1, 500.0)]);
    await kit.settle();
  });

  messageTest('the corner radius clips every slide, and nothing is clipped without one', (tester, kit) async {
    kit.source.places['a'] =
        one(carousel('iam_k', 3, settings: {'slide_size': 'centered_peek', 'slide_corner_radius': 12, 'movement': 'swipe'}));
    kit.source.places['b'] = one(carousel('iam_n', 3, settings: {'slide_size': 'centered_peek', 'movement': 'swipe'}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a'), ClikgatePlace('b')]));
    await kit.settle();
    final clips = tester.widgetList<ClipPath>(find.descendant(of: find.byType(MessageCarousel).first, matching: find.byType(ClipPath)));
    expect(clips.length, 2, reason: 'the slide in front and the next one');
    expect(clips.map((c) => ((c.clipper! as ShapeBorderClipper).shape as RoundedRectangleBorder).borderRadius),
        everyElement(BorderRadius.circular(12)));
    // The clip is the whole slide cell, 600 wide, not only the design frame drawn in its middle
    expect(tester.getSize(find.byWidget(clips.first)).width, 600);
    expect(find.descendant(of: find.byType(MessageCarousel).last, matching: find.byType(ClipPath)), findsNothing);
  });

  messageTest('one slide shown: it is as wide as the place, whatever the settings', (tester, kit) async {
    final layout = carouselLayout(2, carousel: {'slide_size': 'centered_peek', 'movement': 'swipe'});
    // The second slide has ended
    ((layout['slides']! as List<Object?>)[1]! as Map<String, Object?>)['ends_at'] = '2001-01-01T00:00:00Z';
    kit.source.places['a'] = one(requestOf('iam_1', format: 'inline_carousel', layout: layout, texts: carouselTexts(2)));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
    await kit.settle();
    final surface = find.byType(MessageSurface);
    expect(surface, findsOneWidget);
    // (600 at most, in the middle of a wider place)
    expect(tester.widget<MessageSurface>(surface).prepared.plan.slideWidth, 600);
    expect(tester.getCenter(surface).dx, 400);
  });

  messageTest('a screen reader reads only the slide in front, never the neighbours at its sides', (tester, kit) async {
    kit.source.places['a'] =
        one(carousel('iam_c', 3, settings: {'slide_size': 'centered_peek', 'movement': 'swipe', 'loop': true}));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('a')]));
    await kit.settle();
    expect(find.byType(MessageSurface), findsAtLeastNWidgets(3), reason: 'both neighbours are drawn');
    expect(spoken(tester).where((s) => s.startsWith('Slide ') && !s.contains(' of ')), ['Slide 0']);
    tester.state<CarouselState>(find.byType(MessageCarousel)).show(1);
    await frames(tester);
    await tester.pump();
    expect(spoken(tester).where((s) => s.startsWith('Slide ') && !s.contains(' of ')), ['Slide 1']);
    await kit.settle();
  });

  messageTest('a slide that fails goes; the others stay and the carousel still moves', (tester, kit) async {
    // A place as wide as a slide may be: only the slide in front is drawn (in a wider place the next one's edge
    // shows, and is painted, before it is moved to)
    tester.view.physicalSize = const Size(600 * 3, 600 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    final painter = BreakablePainter(kit);
    kit.source.places['home_top'] = several([
      requestOf('iam_a', layout: cardLayout(children: [
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
      ])),
      requestOf('iam_bad', layout: cardLayout(children: [
        {'id': 'body', 'type': 'text', 'text': 't_body'},
      ])),
      requestOf('iam_c', layout: cardLayout(children: [
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
      ])),
    ]);
    kit.runtime.painters.register(BlockKind.text, painter);
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle();
    painter.throwInPaint = StateError('in paint');
    tester.state<CarouselState>(find.byType(MessageCarousel)).show(1);
    await frames(tester);
    await kit.settle();
    expect(reasonsFor(kit, 'iam_bad'), ['render_failed']);
    expect(find.byType(MessageCarousel), findsOneWidget);
    expect(kit.heard.of('hidden'), ['hidden iam_bad #1 failed']);
    final state = tester.state<CarouselState>(find.byType(MessageCarousel));
    state.show(0);
    await frames(tester);
    state.next();
    await frames(tester);
    expect(state.front, 1);
    expect(Safety.live.length, 2);
    expectNothingEscaped(tester);
    await kit.settle(const Duration(seconds: 6));
  });
}
