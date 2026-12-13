import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/story/clock.dart';
import 'package:clikgate_engage/src/story/host.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';
import '../stress/stress_test.dart' show stressTest;
import 'memory_test.dart' show pictured;
import 'rig.dart';

/// Stories opened and closed in every way, again and again: nothing reaches the app, nothing is left behind
/// (no message held, no listener, no decoded picture, nothing the framework made), and no call of the add-on's
/// own holds a frame for 100 ms.
void main() {
  stressTest('50 stories opened and closed in every way: nothing escapes, leaks or freezes', rounds: 50, warm: 10,
      prepare: (tester, kit) async {
    final assets = await storedPicture(kit);
    final host = kit.runtime.stories;
    kit.runtime.storyChrome = TestChrome();
    kit.performer.closes = false;
    return (int i) async {
      final kind = i % 10;
      if (find.byType(ClikgateMessagesHost).evaluate().isEmpty) {
        await tester.pumpWidget(kit.app(const [Text('home')]));
        await tester.pump();
      }
      final withPictures = i % 3 == 0;
      final row = [
        withPictures ? pictured('iam_a_${i % 4}', 3, assets) : storyOf('iam_a_${i % 4}', 3),
        storyOf('iam_b_${i % 4}', 2),
      ];
      final closed = <String>[];
      expect(host.show(StoryRequest(row, onClosed: closed.add)), isTrue, reason: 'round $i');
      if (kind == 0) {
        // Given up while it is being got ready
        host.dismiss(StoryHost.closed);
        await kit.settle();
        expect(closed, ['given_up']);
        expect(Safety.live, isEmpty);
        return;
      }
      await (withPictures ? settleReal(tester, kit) : arrive(tester));
      expect(host.covering, isTrue, reason: 'round $i');
      switch (kind) {
        case 1:
          host.dismiss(StoryHost.closed);
        case 2:
          await tester.binding.handlePopRoute();
        case 3:
          await tester.tap(find.bySemanticsLabel('Close story'), warnIfMissed: false);
        case 4:
          // Through every part and on through the next story, by hand
          for (var tap = 0; tap < 5 && host.covering; tap++) {
            await tapStory(tester, 0.8);
            if (withPictures) await settleReal(tester, kit);
          }
        case 5:
          // Left to play to its end
          for (var wait = 0; wait < 30 && host.covering; wait++) {
            await tester.pump(const Duration(milliseconds: 1000));
            await (withPictures ? settleReal(tester, kit) : arrive(tester));
          }
        case 6:
          // The screen turns, and turns back, in the middle of a part
          tester.view.physicalSize = const Size(700 * 3, 360 * 3);
          await arrive(tester);
          await (withPictures ? settleReal(tester, kit) : arrive(tester));
          tester.view.resetPhysicalSize();
          await arrive(tester);
          await (withPictures ? settleReal(tester, kit) : arrive(tester));
          host.dismiss(StoryHost.closed);
        case 7:
          // Away and back, then pulled down
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          await tester.pump(const Duration(seconds: 30));
          expect(host.shown.value!.clock.waiting, isFalse);
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await arrive(tester);
          await tester.timedDragFrom(const Offset(300, 100), const Offset(0, 400), const Duration(milliseconds: 300));
        case 8:
          // Sideways to the next story, back again, then its host widget goes
          await tester.timedDragFrom(const Offset(600, 450), const Offset(-300, 0), const Duration(milliseconds: 200));
          await arrive(tester);
          await tester.timedDragFrom(const Offset(200, 450), const Offset(300, 0), const Duration(milliseconds: 200));
          await (withPictures ? settleReal(tester, kit) : arrive(tester));
          await tester.pumpWidget(const SizedBox());
        case 9:
          // Held, let go, tapped back and forth quickly, then everything is switched off
          final finger = await tester.startGesture(const Offset(600, 450));
          await tester.pump(const Duration(milliseconds: 400));
          await finger.up();
          await tapStory(tester, 0.8);
          await tapStory(tester, 0.1);
          await tapStory(tester, 0.8);
          Safety.hideAll();
      }
      await (withPictures ? settleReal(tester, kit) : kit.settle());
      await kit.settle(const Duration(milliseconds: 600));
      expect(host.showing, isFalse, reason: 'round $i (kind $kind)');
      expect(closed, hasLength(1), reason: 'round $i (kind $kind): told once that the row is over');
      expect(find.byType(MessageSurface), findsNothing, reason: 'round $i');
      expect(Safety.live, isEmpty, reason: 'round $i (kind $kind)');
      expect(kit.runtime.overlay.covering.value, isFalse);
    };
  });

  storyTest('in the background no timer of a story is left: an hour away wakes nothing and moves nothing',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 3)]);
    // The part made ahead has arrived; the note that a part was being drawn has run out
    await tester.pump(const Duration(milliseconds: 1000));
    final showing = kit.runtime.stories.shown.value!;
    expect(showing.clock.waiting, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(showing.clock.waiting, isFalse);
    expect(showing.clock.pausedFor & Pause.away, Pause.away);
    expect(tester.binding.transientCallbackCount, 0, reason: 'nothing of a story asks for frames');
    final events = kit.heard.events.length;
    await tester.pump(const Duration(hours: 1));
    expect(kit.heard.events.length, events);
    expect(showing.part, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await arrive(tester);
    expect(showing.clock.waiting, isTrue);
    expect(showing.clock.elapsedMs, inInclusiveRange(1000, 1100), reason: 'the hour away is not the part\'s');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
    expect(showing.clock.waiting, isFalse);
  });
}
