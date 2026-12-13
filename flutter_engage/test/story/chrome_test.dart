import 'package:clikgate_engage/src/story/chrome.dart';
import 'package:clikgate_engage/src/story/clock.dart';
import 'package:clikgate_engage/src/story/host.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';
import 'rig.dart';

/// The header a story shows over its parts: its bars, words and controls, drawn from what the player says of its
/// time alone.
void main() {
  StoryShowing up(Kit kit) => kit.runtime.stories.shown.value!;

  /// How much of the bar of part [index] is filled (0 to 1).
  double filled(WidgetTester tester, int index) {
    final bars = find.descendant(of: find.byType(StoryFrame), matching: find.byType(FractionallySizedBox));
    if (bars.evaluate().isEmpty) return index < 0 ? 1 : 0;
    return tester.widget<FractionallySizedBox>(bars.first).widthFactor ?? 0;
  }

  StoryHeader header(Kit kit, {String app = 'Wallet', String label = 'Offers', bool rtl = false}) =>
      StoryHeader(kit.runtime, (ref) => (app: app, label: label, rtl: rtl));

  storyTest('the bar of the part that is up fills as its time goes, and stands still with it', (tester, kit) async {
    kit.runtime.storyChrome = header(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 3)]);
    // One bar for each part
    expect(find.descendant(of: find.byType(StoryFrame), matching: find.byType(ClipRRect)), findsNWidgets(3));
    await tester.pump(const Duration(milliseconds: 2500));
    expect(filled(tester, 0), closeTo(0.5, 0.05));
    // Held: the time stands still, and so does the bar, and nothing asks for frames
    up(kit).hold(true);
    await tester.pump();
    final held = filled(tester, 0);
    await tester.pump(const Duration(seconds: 3));
    expect(filled(tester, 0), closeTo(held, 0.001));
    expect(tester.binding.transientCallbackCount, 0, reason: 'a bar that stands still asks for no frame');
    up(kit).hold(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1000));
    expect(filled(tester, 0), greaterThan(held));
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('in the background the header asks for no frame, and its bar goes on from where it stood', (tester, kit) async {
    kit.runtime.storyChrome = header(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 3)]);
    await tester.pump(const Duration(milliseconds: 1000));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(up(kit).clock.pausedFor & Pause.away, Pause.away);
    expect(tester.binding.transientCallbackCount, 0, reason: 'nothing of a story asks for frames');
    await tester.pump(const Duration(hours: 1));
    expect(filled(tester, 0), closeTo(0.2, 0.03));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await arrive(tester);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(filled(tester, 0), closeTo(0.4, 0.05));
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('it shows the app\'s name and the story\'s label, and its controls are named buttons of 48', (tester, kit) async {
    kit.runtime.storyChrome = header(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = await open(tester, kit, [storyOf('iam_s', 2)]);
    expect(find.text('Wallet'), findsOneWidget);
    expect(find.text('Offers'), findsOneWidget);
    expect(tester.getSize(find.bySemanticsLabel('Close')), const Size(48, 48));
    expect(find.bySemanticsLabel('Next'), findsNothing, reason: 'parts move on by themselves');
    // A tap on the close button is the button's: the story closes, and is not moved on by the tap
    await tester.tap(find.bySemanticsLabel('Close'));
    await arrive(tester);
    expect(kit.runtime.stories.showing, isFalse);
    await kit.settle();
    expect(closed, ['close']);
  });

  storyTest('with parts that don\'t move on by themselves, next and back are named buttons reached by a keyboard too',
      (tester, kit) async {
    kit.runtime.storyChrome = header(kit);
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: kit.app(const [Text('the app')]),
    ));
    await open(tester, kit, [storyOf('iam_s', 3)]);
    expect(up(kit).assist, isTrue);
    expect(tester.getSize(find.bySemanticsLabel('Next')), const Size(48, 48));
    expect(tester.getSize(find.bySemanticsLabel('Back')), const Size(48, 48));
    expect(tester.binding.transientCallbackCount, 0, reason: 'no time runs, so no bar moves');
    await tester.tap(find.bySemanticsLabel('Next'));
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 2');
    // A keyboard: the button with focus takes Enter
    final next = find.descendant(of: find.bySemanticsLabel('Next'), matching: find.byType(Focus)).first;
    Focus.of(tester.element(find.descendant(of: next, matching: find.byType(GestureDetector)).first)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 3');
    await tester.tap(find.bySemanticsLabel('Back'));
    await arrive(tester);
    expect(partUp(tester), 'iam_s part 2');
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('written from the right, the close button and next sit on the left', (tester, kit) async {
    kit.runtime.storyChrome = header(kit, rtl: true);
    await tester.pumpWidget(MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: kit.app(const [Text('the app')]),
    ));
    await open(tester, kit, [storyOf('iam_s', 2, rtl: true)]);
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(tester.getCenter(find.bySemanticsLabel('Close')).dx, lessThan(width / 2));
    expect(tester.getCenter(find.bySemanticsLabel('Next')).dx, lessThan(width / 2));
    expect(tester.getCenter(find.bySemanticsLabel('Back')).dx, greaterThan(width / 2));
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });

  storyTest('without words for its header the story still has its bars and close button', (tester, kit) async {
    kit.runtime.storyChrome = StoryHeader(kit.runtime, (_) => null);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    await open(tester, kit, [storyOf('iam_s', 2)]);
    expect(find.bySemanticsLabel('Close'), findsOneWidget);
    expect(find.descendant(of: find.byType(StoryFrame), matching: find.byType(ClipRRect)), findsNWidgets(2));
    expectNothingEscaped(tester);
    kit.runtime.stories.dismiss('close');
    await arrive(tester);
  });
}
