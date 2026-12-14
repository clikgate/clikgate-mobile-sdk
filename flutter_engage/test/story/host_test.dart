import 'dart:async';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart' show BlockKind;
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/story/clock.dart';
import 'package:clikgate_engage/src/story/host.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';
import 'rig.dart';

/// The story player on the screen: one story over the app at a time, part after part.
void main() {
  StoryShowing up(Kit kit) => kit.runtime.stories.shown.value!;

  /// What was told about stories, without the views counted by the clock.
  List<String> told(Kit kit) => [
        for (final event in kit.heard.events)
          if (!event.startsWith('viewed ')) event,
      ];

  storyTest('a story comes up over the app as one showing, its first part up, and its close button closes it',
      (tester, kit) async {
    final chrome = kit.runtime.storyChrome = TestChrome();
    var taps = 0;
    await tester.pumpWidget(kit.app([ElevatedButton(onPressed: () => taps++, child: const Text('under'))]));
    expect(kit.runtime.stories.canShow(), isTrue);
    final closed = await open(tester, kit, [storyOf('iam_s', 3)]);
    expect(kit.runtime.stories.canShow(), isFalse, reason: 'one at a time');
    expect(find.byType(MessageSurface), findsOneWidget);
    expect(partUp(tester), 'iam_s part 1');
    expect(kit.heard.events, ['shown iam_s #1', 'part iam_s #1 p1 1/3 first']);
    expect(kit.runtime.stories.covering, isTrue);
    expect(kit.runtime.overlay.covering.value, isTrue, reason: 'places under it count nothing and stand still');
    // The app underneath is neither read out nor touched
    expect(spoken(tester), isNot(contains('under')));
    await tester.tapAt(const Offset(60, 30));
    await arrive(tester);
    expect(taps, 0);
    expect(chrome.last!.index, 0, reason: 'a tap on the first part of the first story starts it again');
    expect(chrome.last!.count, 3);
    expect(chrome.last!.durationMs, 5000);
    expect(chrome.last!.running, isTrue);

    await tester.tap(find.bySemanticsLabel('Close story'));
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events.sublist(kit.heard.events.length - 2), ['left iam_s #1 p1 close', 'hidden iam_s #1 close']);
    expect(closed, ['close']);
    expect(kit.runtime.stories.showing, isFalse);
    expect(kit.runtime.overlay.covering.value, isFalse);
    expect(spoken(tester), contains('under'));
    expect(Safety.live, isEmpty);
    expect(kit.runtime.showings, isEmpty);
    expect(kit.runtime.ambient.listening, 0);
    await tester.tapAt(const Offset(60, 30));
    expect(taps, 1, reason: 'the screen is the app\'s again');
    expectNothingEscaped(tester);
  });

  storyTest('each part moves on after its time: 5 seconds unless set, 3 to 15 when set; after the last the story closes',
      (tester, kit) async {
    final chrome = kit.runtime.storyChrome = TestChrome();
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final story = Story(const MessageRef('iam_s', 1), [
      partOf('iam_s', 1),
      partOf('iam_s', 2, ms: 3000),
      partOf('iam_s', 3, ms: 60000),
    ]);
    final closed = await open(tester, kit, [story]);
    await tester.pump(const Duration(milliseconds: 4900));
    expect(partUp(tester), 'iam_s part 1');
    await tester.pump(const Duration(milliseconds: 150));
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 2');
    expect(chrome.last!.durationMs, 3000);
    await tester.pump(const Duration(milliseconds: 3050));
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 3');
    expect(chrome.last!.durationMs, 15000, reason: 'never more than 15 seconds');
    await tester.pump(const Duration(milliseconds: 14500));
    expect(find.byType(MessageSurface), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(told(kit), [
      'shown iam_s #1',
      'part iam_s #1 p1 1/3 first',
      'part iam_s #1 p2 2/3 first',
      'part iam_s #1 p3 3/3 first',
      'left iam_s #1 p3 end watched',
      'hidden iam_s #1 end',
    ]);
    expect(closed, ['end']);
    expect(Safety.live, isEmpty);
  });

  storyTest('a tap on the right goes on, on the left third goes back; going back to a part is not reaching it again',
      (tester, kit) async {
    kit.runtime.storyChrome = TestChrome();
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 3)]);
    await tapStory(tester, 0.8);
    expect(partUp(tester), 'iam_s part 2');
    await tapStory(tester, 0.5);
    expect(partUp(tester), 'iam_s part 3');
    await tapStory(tester, 0.1);
    expect(partUp(tester), 'iam_s part 2');
    await tapStory(tester, 0.1);
    expect(partUp(tester), 'iam_s part 1');
    await tapStory(tester, 0.1);
    expect(partUp(tester), 'iam_s part 1', reason: 'the first part of the first story starts again');
    expect(kit.heard.of('part'), [
      'part iam_s #1 p1 1/3 first',
      'part iam_s #1 p2 2/3 first',
      'part iam_s #1 p3 3/3 first',
      'part iam_s #1 p2 2/3',
      'part iam_s #1 p1 1/3',
      'part iam_s #1 p1 1/3',
    ]);
    // Past the last part by hand: watched to the end
    await tapStory(tester, 0.8);
    await tapStory(tester, 0.8);
    await tapStory(tester, 0.8);
    expect(kit.heard.events.last, 'hidden iam_s #1 end');
    expect(kit.heard.of('left'), ['left iam_s #1 p3 end watched']);
  });

  storyTest('in a right-to-left language the sides are the other way round', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 3, rtl: true)]);
    await tapStory(tester, 0.2);
    expect(partUp(tester), 'iam_s part 2');
    await tapStory(tester, 0.9);
    expect(partUp(tester), 'iam_s part 1');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('a finger held on the story stops its time; letting go starts it again and is not a tap', (tester, kit) async {
    final chrome = kit.runtime.storyChrome = TestChrome();
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    await tester.pump(const Duration(milliseconds: 1000));
    final finger = await tester.startGesture(const Offset(600, 450));
    await tester.pump(const Duration(milliseconds: 250));
    expect(up(kit).clock.pausedFor, Pause.hold);
    expect(chrome.last!.running, isFalse);
    await tester.pump(const Duration(seconds: 20));
    expect(partUp(tester), 'iam_s part 1', reason: 'held for 20 seconds, it is still the first part');
    await finger.up();
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 1', reason: 'letting go is not a tap');
    expect(up(kit).clock.running, isTrue);
    // What was gone before the hold still counts: the part has about 3.7 seconds left
    await tester.pump(const Duration(milliseconds: 3500));
    expect(partUp(tester), 'iam_s part 1');
    await tester.pump(const Duration(milliseconds: 400));
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 2');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('pulled down far enough the story closes; a short pull goes back and its time runs on', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = await open(tester, kit, [storyOf('iam_s', 2)]);
    final top = tester.getTopLeft(find.byType(MessageSurface)).dy;
    var finger = await tester.startGesture(const Offset(400, 100));
    await finger.moveBy(const Offset(0, 30), timeStamp: const Duration(milliseconds: 200));
    await finger.moveBy(const Offset(0, 30), timeStamp: const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.getTopLeft(find.byType(MessageSurface)).dy, top + 60, reason: 'the story follows the finger');
    expect(up(kit).clock.pausedFor, Pause.drag);
    await finger.up(timeStamp: const Duration(milliseconds: 600));
    await arrive(tester);
    expect(tester.getTopLeft(find.byType(MessageSurface)).dy, top);
    expect(up(kit).clock.running, isTrue);
    expect(partUp(tester), 'iam_s part 1');

    finger = await tester.startGesture(const Offset(400, 100));
    await finger.moveBy(const Offset(0, 100), timeStamp: const Duration(milliseconds: 400));
    await finger.moveBy(const Offset(0, 100), timeStamp: const Duration(milliseconds: 800));
    await tester.pump(const Duration(milliseconds: 600));
    await finger.up(timeStamp: const Duration(milliseconds: 1200));
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events.last, 'hidden iam_s #1 swipe');
    expect(closed, ['swipe']);
  });

  storyTest('a swipe sideways goes to the next or the previous story of the row: each is a showing of its own',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = await open(tester, kit, [storyOf('iam_a', 2), storyOf('iam_b', 2), storyOf('iam_c', 1)], start: 1);
    expect(partUp(tester), 'iam_b part 1');
    await tester.timedDragFrom(const Offset(600, 450), const Offset(-300, 0), const Duration(milliseconds: 300));
    await arrive(tester);
    expect(partUp(tester), 'iam_c part 1');
    expect(find.byType(MessageSurface), findsOneWidget);
    await tester.timedDragFrom(const Offset(200, 450), const Offset(300, 0), const Duration(milliseconds: 300));
    await arrive(tester);
    expect(partUp(tester), 'iam_b part 1');
    await tester.timedDragFrom(const Offset(200, 450), const Offset(300, 0), const Duration(milliseconds: 300));
    await arrive(tester);
    expect(partUp(tester), 'iam_a part 1');
    // Before the first story there is nothing: it stays
    await tester.timedDragFrom(const Offset(200, 450), const Offset(300, 0), const Duration(milliseconds: 300));
    await arrive(tester);
    expect(partUp(tester), 'iam_a part 1');
    expect(kit.heard.of('shown'), ['shown iam_b #1', 'shown iam_c #2', 'shown iam_b #3', 'shown iam_a #4']);
    expect(kit.heard.of('hidden'), ['hidden iam_b #1 next', 'hidden iam_c #2 previous', 'hidden iam_b #3 previous']);
    expect(closed, isEmpty, reason: 'the row is still open');
    // Past the last story the row closes
    await tester.timedDragFrom(const Offset(600, 450), const Offset(-300, 0), const Duration(milliseconds: 300));
    await arrive(tester);
    await tester.timedDragFrom(const Offset(600, 450), const Offset(-300, 0), const Duration(milliseconds: 300));
    await arrive(tester);
    expect(partUp(tester), 'iam_c part 1');
    await tester.timedDragFrom(const Offset(600, 450), const Offset(-300, 0), const Duration(milliseconds: 300));
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['end']);
    expect(Safety.live, isEmpty);
  });

  storyTest('after the last part the next story the person has not seen opens; when none is left the story closes',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = await open(tester, kit, [storyOf('iam_a', 1), storyOf('iam_b', 1, seen: true), storyOf('iam_c', 1)]);
    await tester.pump(const Duration(milliseconds: 5050));
    await arrive(tester);
    expect(partUp(tester), 'iam_c part 1', reason: 'the one seen before is passed over');
    await tester.pump(const Duration(milliseconds: 5050));
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(told(kit), [
      'shown iam_a #1',
      'part iam_a #1 p1 1/1 first',
      'left iam_a #1 p1 next watched',
      'hidden iam_a #1 next',
      'shown iam_c #2',
      'part iam_c #2 p1 1/1 first',
      'left iam_c #2 p1 end watched',
      'hidden iam_c #2 end',
    ]);
    expect(closed, ['end']);
  });

  storyTest('a story gone back to from the next one is not opened again by itself at the end', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = await open(tester, kit, [storyOf('iam_a', 1), storyOf('iam_b', 1)]);
    await tapStory(tester, 0.8);
    expect(partUp(tester), 'iam_b part 1');
    await tapStory(tester, 0.1);
    expect(partUp(tester), 'iam_a part 1');
    // Both were opened since the row was opened: after this one nothing follows
    await tapStory(tester, 0.8);
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['end']);
  });

  storyTest('Back closes the story and leaves the page under it where it is', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('home')]));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    // ignore: unawaited_futures
    navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('second page'))));
    await kit.settle();
    final closed = await open(tester, kit, [storyOf('iam_s', 2)]);
    await tester.binding.handlePopRoute();
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['back']);
    expect(kit.heard.events.last, 'hidden iam_s #1 back');
    await kit.settle();
    expect(find.text('second page'), findsOneWidget, reason: 'the app\'s own page stayed');
    await tester.binding.handlePopRoute();
    await kit.settle();
    expect(find.text('second page'), findsNothing, reason: 'the next Back is the app\'s again');
  });

  storyTest('away from the front the story\'s time stands still and no timer waits; back in front it goes on',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    await tester.pump(const Duration(milliseconds: 2000));
    // A call, the notification shade or the app switcher: the app is no longer the one in front
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    final showing = up(kit);
    expect(showing.clock.pausedFor & Pause.away, Pause.away);
    expect(showing.clock.waiting, isFalse, reason: 'nothing wakes the app for a story that stands still');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(minutes: 10));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 1', reason: 'ten minutes away are not ten minutes of the part');
    expect(showing.clock.running, isTrue);
    await tester.pump(const Duration(milliseconds: 2900));
    expect(partUp(tester), 'iam_s part 1');
    await tester.pump(const Duration(milliseconds: 200));
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 2');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  for (final features in const [
    FakeAccessibilityFeatures(disableAnimations: true),
    FakeAccessibilityFeatures(accessibleNavigation: true),
  ]) {
    storyTest('with ${features.disableAnimations ? 'animations off' : 'a screen reader on'} parts never move on by '
        'themselves: next and back buttons are asked for, and move the story', (tester, kit) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = features;
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final chrome = kit.runtime.storyChrome = TestChrome();
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      await open(tester, kit, [storyOf('iam_s', 3)]);
      expect(chrome.last!.assist, isTrue);
      expect(chrome.last!.running, isFalse);
      expect(up(kit).clock.waiting, isFalse, reason: 'no timer exists');
      await tester.pump(const Duration(seconds: 60));
      expect(partUp(tester), 'iam_s part 1');
      // Every part is read: its words, then the controls
      expect(spoken(tester), containsAll(<String>['iam_s part 1', 'Close story', 'Next part', 'Previous part']));
      await tester.tap(find.bySemanticsLabel('Next part'));
      await arrive(tester);
      expect(partUp(tester), 'iam_s part 2');
      await tester.pump(const Duration(seconds: 60));
      expect(partUp(tester), 'iam_s part 2');
      await tester.tap(find.bySemanticsLabel('Previous part'));
      await arrive(tester);
      expect(partUp(tester), 'iam_s part 1');
      // The setting is switched off while the story is up: the parts move again
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures();
      await arrive(tester);
      expect(chrome.last!.assist, isFalse);
      expect(up(kit).clock.running, isTrue);
      kit.runtime.stories.dismiss('close');
      await arrive(tester);
    });
  }

  storyTest('an app that says so through its own widgets gets the same: nothing moves by itself', (tester, kit) async {
    final chrome = kit.runtime.storyChrome = TestChrome();
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: ClikgateMessagesHost(child: child!),
      ),
      home: const Scaffold(body: Text('the app')),
    ));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    expect(chrome.last!.assist, isTrue);
    await tester.pump(const Duration(seconds: 30));
    expect(partUp(tester), 'iam_s part 1');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('all or nothing: a story with one part that cannot be drawn does not open, and says why once',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final built = <int>[];
    final story = Story(const MessageRef('iam_s', 1), [
      partOf('iam_s', 1, built: built),
      partOf('iam_s', 2, built: built),
      // Its picture is not on the phone
      partOf('iam_s', 3, built: built, assets: const {}, children: [
        {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_title'},
      ]),
      partOf('iam_s', 4, built: built),
    ]);
    final closed = await open(tester, kit, [story]);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(built, [1, 2, 3], reason: 'looked at in order, up to the one that can\'t be drawn');
    expect(kit.heard.events, isEmpty, reason: 'nothing was shown, so nothing is counted');
    expect(reasonsFor(kit, 'iam_s'), ['asset_missing']);
    expect(closed, ['failed']);
    expect(kit.runtime.stories.showing, isFalse);
    expect(Safety.live, isEmpty);
  });

  storyTest('a button of a part that this app may not open stops the whole story, like any message', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final story = Story(const MessageRef('iam_s', 1), [
      partOf('iam_s', 1),
      partOf('iam_s', 2, children: [
        {'id': 'go', 'type': 'button', 'text': 't_title', 'action': {'type': 'web', 'url': 'http://example.org/'}},
      ]),
    ]);
    final closed = await open(tester, kit, [story]);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(reasonsFor(kit, 'iam_s'), ['action_unsafe']);
    expect(closed, ['failed']);
  });

  storyTest('a part that fails while it is up ends the story: nothing is shown half, and it is reported once',
      (tester, kit) async {
    final painter = BreakablePainter(kit);
    kit.runtime.painters.register(BlockKind.heading, painter);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = await open(tester, kit, [storyOf('iam_s', 3)]);
    expect(find.byType(MessageSurface), findsOneWidget);
    painter.throwInPaint = StateError('in paint');
    await tapStory(tester, 0.8);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(reasonsFor(kit, 'iam_s'), ['render_failed']);
    expect(kit.heard.events.last, 'hidden iam_s #1 gone');
    expect(closed, ['gone']);
    expect(Safety.live, isEmpty);
    expect(kit.runtime.overlay.covering.value, isFalse);
    expectNothingEscaped(tester);
  });

  storyTest('a tap on a part\'s button stops its time until the next touch on the story, and says which part',
      (tester, kit) async {
    kit.performer.closes = false;
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final story = Story(const MessageRef('iam_s', 1), [
      partOf('iam_s', 1,
          policy: const ActionPolicy(customKeys: ['open_help']),
          texts: const {'t_go': 'Help'},
          children: [
            {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'custom', 'key': 'open_help'}},
          ]),
      partOf('iam_s', 2),
    ]);
    await open(tester, kit, [story]);
    await tester.tap(find.bySemanticsLabel('Help'), warnIfMissed: false);
    await arrive(tester);
    expect(kit.performer.done, ['custom open_help']);
    expect(kit.heard.of('tapped'), ['tapped iam_s #1 go custom']);
    expect(partUp(tester), 'iam_s part 1', reason: 'a tap on a button is not a tap on the story');
    expect(up(kit).clock.pausedFor, Pause.action);
    await tester.pump(const Duration(seconds: 30));
    expect(partUp(tester), 'iam_s part 1');
    // The next touch on the story starts its time again (a hold that is let go moves nothing)
    final finger = await tester.startGesture(const Offset(600, 450));
    await tester.pump(const Duration(milliseconds: 300));
    await finger.up();
    await arrive(tester);
    expect(up(kit).clock.running, isTrue);
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('a button whose action closes takes the story down', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final story = Story(const MessageRef('iam_s', 1), [
      partOf('iam_s', 1, texts: const {'t_go': 'Done'}, children: [
        {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
      ]),
    ]);
    final closed = await open(tester, kit, [story]);
    await tester.tap(find.bySemanticsLabel('Done'), warnIfMissed: false);
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['close']);
  });

  storyTest('a part sits in a column 600 wide at most, in the middle of the window, on its own colour',
      (tester, kit) async {
    tester.view.physicalSize = const Size(1024 * 3, 768 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [
      Story(const MessageRef('iam_s', 1), [partOf('iam_s', 1, mode: 'match_app'), partOf('iam_s', 2)]),
    ]);
    final surface = find.byType(MessageSurface);
    expect(tester.getSize(surface).width, 600);
    expect(tester.getCenter(surface).dx, 512);
    expect(tester.getTopLeft(surface).dy, 0, reason: 'the frame starts at the top');
    // The colour around the column covers the window
    final fill = tester.widget<ColoredBox>(find.descendant(of: find.byType(StoryFrame), matching: find.byType(ColoredBox)).first);
    expect(tester.getSize(find.byWidget(fill)), const Size(1024, 768));
    expect(fill.color, const Color(0xFFFFFFFF));
    // A Custom design is scaled to one and a half times at most
    await tapStory(tester, 0.8);
    expect(tester.getSize(find.byType(MessageSurface)).width, 540);
    expect(tester.getCenter(find.byType(MessageSurface)).dx, 512);
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('when the window changes the part is drawn again for the new width, its time kept: the same showing',
      (tester, kit) async {
    final chrome = kit.runtime.storyChrome = TestChrome();
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    expect(tester.getSize(find.byType(MessageSurface)).width, 540);
    await tester.pump(const Duration(milliseconds: 3000));
    // The phone is turned, or the window is made narrow in split screen
    tester.view.physicalSize = const Size(360 * 3, 640 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await arrive(tester);
    await arrive(tester);
    expect(tester.getSize(find.byType(MessageSurface)).width, 360);
    expect(partUp(tester), 'iam_s part 1');
    expect(kit.heard.of('shown'), ['shown iam_s #1'], reason: 'nothing is counted again');
    expect(kit.heard.of('part'), ['part iam_s #1 p1 1/2 first', 'part iam_s #1 p1 1/2']);
    expect(chrome.last!.elapsedMs, inInclusiveRange(3000, 3100), reason: 'the time that was gone is kept');
    await tester.pump(const Duration(milliseconds: 1800));
    expect(partUp(tester), 'iam_s part 1');
    await tester.pump(const Duration(milliseconds: 300));
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 2');
    expect(kit.runtime.stories.partsHeld, lessThanOrEqualTo(2));
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
    expect(Safety.live, isEmpty);
  });

  storyTest('a part taller than the window scrolls from its top, and a drag on it scrolls it before it pulls the story',
      (tester, kit) async {
    // A phone held sideways
    tester.view.physicalSize = const Size(844 * 3, 390 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final story = Story(const MessageRef('iam_s', 1), [
      partOf('iam_s', 1, children: [
        for (var i = 0; i < 12; i++) {'id': 'h$i', 'type': 'heading', 'text': 't_title', 'style': {'font_size': 40}},
      ]),
    ]);
    final closed = await open(tester, kit, [story]);
    final showing = up(kit);
    expect(showing.fits, isFalse);
    final surface = find.byType(MessageSurface);
    expect(tester.getTopLeft(surface).dy, 0);
    expect(tester.getSize(surface).height, greaterThan(390));
    await tester.timedDragFrom(const Offset(400, 300), const Offset(0, -200), const Duration(milliseconds: 400));
    await arrive(tester);
    expect(tester.getTopLeft(surface).dy, lessThan(-100), reason: 'the part scrolled');
    expect(find.byType(MessageSurface), findsOneWidget);
    // Scrolled down, a drag down scrolls back and never closes the story
    await tester.timedDragFrom(const Offset(400, 100), const Offset(0, 150), const Duration(milliseconds: 400));
    await arrive(tester);
    expect(closed, isEmpty);
    expect(find.byType(MessageSurface), findsOneWidget);
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('no story opens while the keyboard is up; one that is up stands still while it is', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(kit.runtime.stories.canShow(), isFalse);
    expect(kit.runtime.stories.show(StoryRequest([storyOf('iam_s', 2)])), isFalse);
    tester.view.resetViewInsets();
    await tester.pump();
    await open(tester, kit, [storyOf('iam_s', 2)]);
    expect(up(kit).clock.running, isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await arrive(tester);
    expect(up(kit).clock.pausedFor, Pause.keyboard);
    tester.view.resetViewInsets();
    await arrive(tester);
    expect(up(kit).clock.running, isTrue);
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('one thing over the app at a time: no pop-up over a story, no story over a pop-up', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    expect(kit.runtime.overlay.canShow(), isFalse);
    expect(kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog'))), isFalse);
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
    expect(kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog'))), isTrue);
    expect(kit.runtime.stories.canShow(), isFalse, reason: 'also while a pop-up is on its way');
    await kit.settle();
    expect(kit.runtime.stories.show(StoryRequest([storyOf('iam_s', 2)])), isFalse);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    expect(kit.runtime.stories.canShow(), isTrue);
  });

  storyTest('the moment a story would come up it is asked once more, and given up without a report when the answer is no',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    var asked = 0;
    final closed = await open(tester, kit, [
      storyOf('iam_s', 2, allowed: () {
        asked++;
        return false;
      }),
    ]);
    await kit.settle();
    expect(asked, 1);
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events, isEmpty);
    expect(kit.reports, isEmpty);
    expect(closed, ['given_up']);
    expect(Safety.live, isEmpty);
  });

  storyTest('a story of more than 10 parts, or of none, is not opened', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    expect(kit.runtime.stories.show(StoryRequest([storyOf('iam_big', 11)])), isFalse);
    expect(kit.runtime.stories.show(StoryRequest([storyOf('iam_none', 0)])), isFalse);
    expect(reasonsFor(kit, 'iam_big'), ['limit_exceeded']);
    expect(kit.runtime.stories.show(StoryRequest([storyOf('iam_ten', 10)])), isTrue);
    await arrive(tester);
    expect(partUp(tester), 'iam_ten part 1');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('without a host widget in the app a story has nowhere to go, and that is said once', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')], withHost: false));
    expect(kit.runtime.stories.show(StoryRequest([storyOf('iam_s', 2)])), isFalse);
    expect(kit.runtime.stories.show(StoryRequest([storyOf('iam_s', 2)])), isFalse);
    expect(reasonsFor(kit, 'iam_s'), ['host_unavailable']);
  });

  storyTest('the story goes with the host widget, and with every off switch', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    var closed = await open(tester, kit, [storyOf('iam_s', 2)]);
    await tester.pumpWidget(const SizedBox());
    await arrive(tester);
    expect(closed, ['gone']);
    expect(kit.runtime.stories.showing, isFalse);
    expect(Safety.live, isEmpty);

    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await arrive(tester);
    closed = await open(tester, kit, [storyOf('iam_t', 2)]);
    expect(find.byType(MessageSurface), findsOneWidget);
    // Everything is taken down: the breaker, "Pause all", the app switching messages off
    Safety.hideAll();
    await arrive(tester);
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['gone']);
    expect(kit.heard.events.last, 'hidden iam_t #2 gone');
    expect(kit.runtime.overlay.covering.value, isFalse);
    expectNothingEscaped(tester);
  });

  storyTest('given up while it is being got ready, a story leaves nothing behind', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = await open(tester, kit, [storyOf('iam_s', 5)], settle: false);
    expect(kit.runtime.stories.showing, isTrue);
    kit.runtime.stories.dismiss('close');
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['given_up']);
    expect(kit.heard.events, isEmpty);
    expect(kit.reports, isEmpty);
    expect(Safety.live, isEmpty);
    expect(kit.runtime.stories.canShow(), isTrue);
  });

  storyTest('a story that follows another and cannot be drawn ends the row; one gone back to that cannot leaves the '
      'story that is up', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    Story broken(String id) => Story(MessageRef(id, 1), [
          partOf(id, 1, assets: const {}, children: [
            {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_title'},
          ]),
        ]);
    final closed = await open(tester, kit, [broken('iam_x'), storyOf('iam_a', 1), broken('iam_y')], start: 1);
    await tester.timedDragFrom(const Offset(200, 450), const Offset(300, 0), const Duration(milliseconds: 300));
    await kit.settle(const Duration(milliseconds: 100));
    expect(partUp(tester), 'iam_a part 1', reason: 'the story before can\'t be shown: this one stays');
    expect(kit.runtime.stories.shown.value!.clock.running, isTrue);
    expect(closed, isEmpty);
    await tester.timedDragFrom(const Offset(600, 450), const Offset(-300, 0), const Duration(milliseconds: 300));
    await kit.settle(const Duration(milliseconds: 100));
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.of('hidden'), ['hidden iam_a #1 end']);
    expect(closed, ['end']);
    expect(Safety.live, isEmpty);
  });

  storyTest('a story is counted as seen once it has been up for a second, like any pop-up', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    expect(kit.heard.of('viewed'), isEmpty);
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump();
    expect(kit.heard.of('viewed').single, startsWith('viewed iam_s #1 - '));
    await tapStory(tester, 0.8);
    await tester.pump(const Duration(milliseconds: 1500));
    expect(kit.heard.of('viewed'), hasLength(1), reason: 'one view for the story, whatever its parts');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('each part has its own note of being drawn: the part before leaving does not take it off', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 3)]);
    expect(kit.noted, contains('iam_s'));
    // On to part 2 while part 1's own note still stands: part 1 goes, and its note with it
    await tapStory(tester, 0.8);
    expect(partUp(tester), 'iam_s part 2');
    expect(kit.noted, contains('iam_s'), reason: 'part 2 is in its first frames: an app that closed now must be known');
    await tester.pump(const Duration(milliseconds: 300));
    expect(kit.noted, contains('iam_s'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(kit.noted, isEmpty, reason: 'part 2 has been up for a moment, and part 3 only waits');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('a part made ahead is not noted while it waits, and is noted again as it comes up', (tester, kit) async {
    final assets = await storedPicture(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    // Part 2 takes long to get ready: the disk hangs from the moment it is made ahead (the second time it is asked for)
    final disk = Completer<void>();
    var asked = 0;
    final second = partOf('iam_s', 2, assets: assets, texts: const {'t_alt': 'A picture'}, children: [
      {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_alt', 'style': {'width': 120, 'height': 120}},
    ]);
    final story = Story(const MessageRef('iam_s', 1), [
      partOf('iam_s', 1),
      StoryPart('p2', () {
        if (++asked == 2) kit.files.stuck = disk.future;
        return second.build();
      }),
    ]);
    kit.runtime.storyChrome = TestChrome();
    expect(kit.runtime.stories.show(StoryRequest([story])), isTrue);
    await settleReal(tester, kit);
    expect(partUp(tester), 'iam_s part 1');
    await tester.pump(const Duration(milliseconds: 600));
    expect(asked, 2);
    expect(kit.noted, isEmpty, reason: 'part 1 has been up for a moment');
    // Part 1 stays up (a screen reader, a held finger) and part 2 gets ready behind it
    final showing = kit.runtime.stories.shown.value!;
    showing.clock.pause(Pause.hold);
    kit.files.stuck = null;
    disk.complete();
    await settleReal(tester, kit);
    await tester.pump(const Duration(seconds: 2));
    expect(kit.runtime.stories.partsHeld, 2, reason: 'part 2 is ready');
    expect(partUp(tester), 'iam_s part 1');
    expect(kit.noted, isEmpty, reason: 'nothing of part 2 is being drawn: an app that closes now is not its doing');
    showing.clock.resume(Pause.hold);
    await tester.tap(find.bySemanticsLabel('Close story'), warnIfMissed: false);
    await arrive(tester);
  });

  storyTest('a part that waited is noted from the moment it comes up until it has been up for a moment', (tester, kit) async {
    kit.runtime.storyChrome = TestChrome();
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(kit.noted, isEmpty);
    await tapStory(tester, 0.8);
    expect(partUp(tester), 'iam_s part 2');
    expect(kit.noted, contains('iam_s'));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    expect(kit.noted, isEmpty);
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  test('the column of a story is the window up to 600', () {
    expect(StoryHost.columnOf(360), 360);
    expect(StoryHost.columnOf(600), 600);
    expect(StoryHost.columnOf(1024), LayoutEngine.columnMaxWidth);
    expect(StoryHost.columnOf(0), 1);
  });
}
