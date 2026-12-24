import 'dart:async';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

OverlayRequest pop(String id, String format, {bool Function()? allowed, void Function(String)? onClosed, Map<String, Object?>? extra}) =>
    OverlayRequest(requestOf(id, format: format, layout: cardLayout(extra: extra)), allowed: allowed, onClosed: onClosed);

void main() {
  for (final format in ['bottom_sheet', 'dialog', 'full_screen']) {
    messageTest('a $format comes up over the app, is one showing, and its close button closes it', (tester, kit) async {
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      final closed = <String>[];
      expect(kit.runtime.overlay.canShow(), isTrue);
      expect(kit.runtime.overlay.show(pop('iam_pop', format, onClosed: closed.add)), isTrue);
      expect(kit.runtime.overlay.canShow(), isFalse, reason: 'one at a time, also while one is on its way');
      await kit.settle();
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.heard.events, ['shown iam_pop #1']);
      expect(kit.runtime.overlay.covering.value, isTrue);
      // The app underneath is not read out while the message is up; the message is, part by part and in order
      expect(spoken(tester), isNot(contains('the app')));
      expect(spoken(tester), containsAllInOrder(<String>['Welcome', 'A short line of text.', 'Got it']));
      // A dialog gets the window less its margins, 480 at most; a sheet the window's width up to 640 and a
      // full-screen message a column up to 600, and a design frame is drawn 540 wide at most, in the middle
      final size = tester.getSize(find.byType(MessageSurface));
      expect(size.width, format == 'dialog' ? 480 : 540);
      expect(tester.getCenter(find.byType(MessageSurface)).dx, 400);

      await tester.tap(find.bySemanticsLabel('Close'));
      await kit.settle();
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.heard.events, ['shown iam_pop #1', 'hidden iam_pop #1 close']);
      expect(closed, ['close']);
      expect(kit.runtime.overlay.covering.value, isFalse);
      expect(spoken(tester), contains('the app'));
      expect(Safety.live, isEmpty);
      expectNothingEscaped(tester);
    });
  }

  messageTest('a tap outside closes a sheet and a dialog when the layout allows it, and never a full-screen message',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_a', 'dialog'));
    await kit.settle();
    // A tap on the message's own words is not a tap outside it
    await tester.tap(find.bySemanticsLabel('Welcome'), warnIfMissed: false);
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await kit.settle();
    expect(kit.heard.events.last, 'hidden iam_a #1 outside');

    kit.runtime.overlay.show(pop('iam_b', 'dialog', extra: {
      'dismiss': {'tap_outside': false}
    }));
    await kit.settle();
    await tester.tapAt(const Offset(10, 10));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();

    kit.runtime.overlay.show(pop('iam_c', 'full_screen'));
    await kit.settle();
    await tester.tapAt(const Offset(400, 590));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget, reason: 'a full-screen message closes by its close button or Back');
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    expectNothingEscaped(tester);
  });

  messageTest('a touch on the app under a pop-up reaches nothing', (tester, kit) async {
    var taps = 0;
    await tester.pumpWidget(kit.app([ElevatedButton(onPressed: () => taps++, child: const Text('under'))]));
    kit.runtime.overlay.show(pop('iam_a', 'dialog', extra: {
      'dismiss': {'tap_outside': false}
    }));
    await kit.settle();
    await tester.tapAt(const Offset(40, 20));
    await kit.settle();
    expect(taps, 0);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    await tester.tapAt(const Offset(40, 20));
    expect(taps, 1);
  });

  messageTest('a sheet is swiped down to close; a short drag settles back', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_sheet', 'bottom_sheet'));
    await kit.settle();
    final surface = find.byType(MessageSurface);
    final top = tester.getTopLeft(surface).dy;
    await tester.drag(surface, const Offset(0, 20), warnIfMissed: false);
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    expect(tester.getTopLeft(surface).dy, top);
    await tester.drag(surface, const Offset(0, 200), warnIfMissed: false);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events.last, 'hidden iam_sheet #1 swipe');
  });

  messageTest('Back closes the pop-up and leaves the page under it where it is (the page on top is asked)',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('home')]));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('second page')))));
    await kit.settle();
    kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);

    // The phone's Back, as the system sends it
    await tester.binding.handlePopRoute();
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events.last, 'hidden iam_pop #1 back');
    expect(find.text('second page'), findsOneWidget, reason: 'the app\'s own page stayed');
    // And the next Back is the app's again
    await tester.binding.handlePopRoute();
    await kit.settle();
    expect(find.text('second page'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  messageTest('Back closes a pop-up also in an app that gave its navigator no observer', (tester, kit) async {
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => ClikgateMessagesHost(child: child!),
      home: const Scaffold(body: Text('home')),
    ));
    kit.runtime.overlay.show(pop('iam_pop', 'full_screen'));
    await kit.settle();
    await tester.binding.handlePopRoute();
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events.last, 'hidden iam_pop #1 back');
  });

  messageTest('a pop-up that is leaving can\'t get stuck: Back during a drag, then a short release', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_sheet', 'bottom_sheet'));
    await kit.settle();
    final gesture = await tester.startGesture(tester.getCenter(find.byType(MessageSurface)));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 40));
    // The finger lifts in the middle of the leave: no settle animation, no second dismissal
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.removePointer();
    // A second Back and a tap outside while it leaves do nothing new
    await tester.binding.handlePopRoute();
    await tester.tapAt(const Offset(10, 10));
    await kit.settle(const Duration(seconds: 1));
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.of('hidden'), ['hidden iam_sheet #1 back']);
    expect(kit.runtime.overlay.canShow(), isTrue);
    expect(Safety.live, isEmpty);
  });

  messageTest('leaving never depends on an animation ending: with the frame\'s clock stopped the message still goes',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
    await kit.settle();
    kit.runtime.overlay.dismiss('close');
    // No frame is drawn at all (animations never tick); only time passes
    await tester.binding.delayed(const Duration(milliseconds: 450));
    expect(kit.heard.events.last, 'hidden iam_pop #1 close');
    expect(kit.runtime.overlay.covering.value, isFalse);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
  });

  messageTest('with animations switched off a pop-up is there and gone in one step', (tester, kit) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_pop', 'bottom_sheet'));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    final bottom = tester.getBottomLeft(find.byType(MessageSurface)).dy;
    expect(bottom, 600);
    kit.runtime.overlay.dismiss('close');
    await tester.pump();
    await tester.pump();
    expect(find.byType(MessageSurface), findsNothing);
    await kit.settle();
  });

  messageTest('Back with animations switched off closes the pop-up in one step, and the page is never changed under its own Back',
      (tester, kit) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(kit.app(const [Text('home')]));
    kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    // The message closes inside the page's own handling of Back: what the page was asked must not change there
    await tester.binding.handlePopRoute();
    expect(kit.heard.events.last, 'hidden iam_pop #1 back');
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expectNothingEscaped(tester);
    // The next pop-up, and its Back, work as the first
    kit.runtime.overlay.show(pop('iam_next', 'bottom_sheet'));
    await kit.settle();
    await tester.binding.handlePopRoute();
    await kit.settle();
    expect(kit.heard.events.last, 'hidden iam_next #2 back');
    expect(find.text('home'), findsOneWidget);
    expectNothingEscaped(tester);
  });

  messageTest('Back in the moment a pop-up comes up, before its first frame, closes it and nothing is thrown', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('home')]));
    final failures = <Object>[];
    final heard = kit.heard;
    kit.runtime.display = _BackWhenShown(heard, () {
      // As the system sends it; whatever it throws would reach the app
      unawaited(tester.binding.handlePopRoute().then<void>((_) {}, onError: (Object error) => failures.add(error)));
    });
    kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
    await kit.settle();
    expect(failures, isEmpty);
    expect(heard.events, ['shown iam_pop #1', 'hidden iam_pop #1 back']);
    expect(find.byType(MessageSurface), findsNothing);
    expect(Safety.live, isEmpty);
    expect(find.text('home'), findsOneWidget);
    expectNothingEscaped(tester);
  });

  messageTest('a page that leaves by its own Back handler while a pop-up is up: both go, and nothing is thrown', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('home')]));
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(navigator.push(MaterialPageRoute<void>(
      builder: (context) => PopScope<Object?>(
        canPop: false,
        // The app's own way of leaving a page: asked not to leave, it leaves by itself
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) Navigator.of(context).pop();
        },
        child: const Scaffold(body: Text('second page')),
      ),
    )));
    await kit.settle();
    kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    await tester.binding.handlePopRoute();
    await kit.settle(const Duration(seconds: 1));
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events.last, 'hidden iam_pop #1 back');
    expect(find.text('second page'), findsNothing);
    expect(find.text('home'), findsOneWidget);
    expectNothingEscaped(tester);
    // Back is the app's again on the page that is on top now
    kit.runtime.overlay.show(pop('iam_next', 'dialog'));
    await kit.settle();
    await tester.binding.handlePopRoute();
    await kit.settle();
    expect(kit.heard.events.last, 'hidden iam_next #2 back');
    expectNothingEscaped(tester);
  });

  messageTest('a message that is ready only after the app went to the background is given up, without a report',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = <String>[];
    expect(kit.runtime.overlay.show(pop('iam_pop', 'dialog', onClosed: closed.add)), isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await kit.settle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await kit.settle();
    expect(closed, ['given_up']);
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events, isEmpty);
    expect(kit.reports, isEmpty);
    expect(Safety.live, isEmpty);
    expect(kit.runtime.overlay.canShow(), isTrue);
  });

  group('the add-on\'s own question', () {
    Question pairing(List<bool> answers) =>
        Question('Preview drafts on this phone?', 'Example will show draft messages on this phone.', 'Pair', 'Not now', answers.add);

    messageTest('is asked over the app, answered once by its buttons, and read out with its words', (tester, kit) async {
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      final answers = <bool>[];
      expect(kit.runtime.overlay.ask(pairing(answers)), isTrue);
      await tester.pump();
      expect(kit.runtime.overlay.covering.value, isTrue);
      expect(spoken(tester), containsAll(<String>['Preview drafts on this phone?', 'Pair', 'Not now']));
      expect(spoken(tester), isNot(contains('the app')), reason: 'the app under it is not read out');
      // A touch beside it answers nothing and reaches nothing
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(answers, isEmpty);
      await tester.tap(find.text('Pair'));
      await tester.pump();
      expect(answers, [true]);
      expect(kit.runtime.overlay.asked.value, isNull);
      expect(kit.runtime.overlay.covering.value, isFalse);
      expect(find.text('Pair'), findsNothing);
      // No is an answer too, and so is Back
      expect(kit.runtime.overlay.ask(pairing(answers)), isTrue);
      await tester.pump();
      await tester.tap(find.text('Not now'));
      await tester.pump();
      expect(kit.runtime.overlay.ask(pairing(answers)), isTrue);
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pump(const Duration(milliseconds: 1));
      expect(answers, [true, false, false]);
      expect(find.text('home'), findsNothing);
      expect(find.text('the app'), findsOneWidget, reason: 'Back answered the question; the app\'s page stayed');
      await tester.pump();
      expectNothingEscaped(tester);
    });

    messageTest('grows with the phone\'s text size, up to twice its own, and scrolls when it is taller than the screen',
        (tester, kit) async {
      double scaleOf(String text) => tester.renderObject<RenderParagraph>(find.text(text)).textScaler.scale(10) / 10;
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      final answers = <bool>[];
      expect(kit.runtime.overlay.ask(pairing(answers)), isTrue);
      await tester.pump();
      expect(scaleOf('Preview drafts on this phone?'), 1);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pump();
      for (final text in ['Preview drafts on this phone?', 'Example will show draft messages on this phone.', 'Pair', 'Not now']) {
        expect(scaleOf(text), 1.5, reason: text);
      }
      // Very large text on a small screen: capped at twice the size, nothing overflows, and "Pair" is reached by
      // scrolling
      tester.view.physicalSize = const Size(320, 260);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 5;
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      await tester.dragUntilVisible(find.text('Pair'), find.byType(SingleChildScrollView), const Offset(0, -40));
      await tester.pump();
      expect(scaleOf('Pair'), 2);
      expect(scaleOf('Preview drafts on this phone?'), 2);
      await tester.tap(find.text('Pair'));
      await tester.pump();
      expect(answers, [true]);
      await tester.pump(const Duration(seconds: 2));
      expectNothingEscaped(tester);
    });

    messageTest('has its two buttons side by side at the end, and one over the other when they do not fit', (tester, kit) async {
      Rect at(String text) => tester.getRect(find.text(text));
      Question asked(String yes, String no) => Question('Preview drafts on this phone?', 'Example will show them.', yes, no, (_) {});
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      expect(kit.runtime.overlay.ask(asked('Pair', 'Not now')), isTrue);
      await tester.pump();
      final sheet = at('Preview drafts on this phone?');
      expect(at('Not now').center.dy, at('Pair').center.dy, reason: 'one row');
      expect(at('Not now').right, lessThan(at('Pair').left), reason: 'no comes first');
      // 14 of padding in the button, and the button's row ends 12 from the sheet's edge where the title starts 20
      expect(at('Pair').right, moreOrLessEquals(sheet.left + 240 - 14));
      await tester.tap(find.text('Pair'));
      await tester.pump();
      // Words too long for one row: each on a row of its own, no first, both at the end
      const yes = 'Yes, pair this phone now', no = 'No, do not pair this phone';
      expect(kit.runtime.overlay.ask(asked(yes, no)), isTrue);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(at(no).bottom, lessThanOrEqualTo(at(yes).top), reason: 'no is above yes');
      expect(at(no).right, moreOrLessEquals(sheet.left + 240 - 14));
      expect(at(yes).right, moreOrLessEquals(sheet.left + 240 - 14));
      await tester.tap(find.text(yes));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expectNothingEscaped(tester);
    });

    messageTest('is not asked without a host, over a pop-up, twice at once or in the background; one that is up goes with its host',
        (tester, kit) async {
      final answers = <bool>[];
      expect(kit.runtime.overlay.ask(pairing(answers)), isFalse, reason: 'no host widget');
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
      await kit.settle();
      expect(kit.runtime.overlay.ask(pairing(answers)), isFalse, reason: 'a pop-up is up');
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(milliseconds: 600));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(kit.runtime.overlay.ask(pairing(answers)), isFalse, reason: 'the app is away');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(kit.runtime.overlay.ask(pairing(answers)), isTrue);
      expect(kit.runtime.overlay.ask(pairing(answers)), isFalse, reason: 'one at a time');
      // No pop-up message comes up over it
      expect(kit.runtime.overlay.canShow(), isFalse);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 1));
      expect(answers, [false], reason: 'it went unanswered: that is a no');
      expectNothingEscaped(tester);
    });
  });

  messageTest('a message whose preparation never ends is given up after its time, and the next pop-up can come',
      (tester, kit) async {
    final assets = await storedPicture(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    // The disk hangs: the picture never comes back
    kit.files.stuck = Completer<void>().future;
    final closed = <String>[];
    final withPicture = RenderRequest(
      ref: const MessageRef('iam_stuck', 1),
      message: requestOf('x', format: 'dialog', layout: pictureLayout()).message,
      texts: const {...cardTexts, 't_alt': 'A picture'},
      policy: const ActionPolicy(),
      assets: assets,
    );
    expect(kit.runtime.overlay.show(OverlayRequest(withPicture, onClosed: closed.add)), isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(kit.runtime.overlay.canShow(), isFalse, reason: 'it is still being got ready');
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(reasonsFor(kit, 'iam_stuck'), ['prepare_timeout']);
    expect(kit.runtime.overlay.canShow(), isTrue, reason: 'nothing waits behind a message that never arrived');
    kit.files.stuck = null;
    expect(kit.runtime.overlay.show(pop('iam_next', 'dialog')), isTrue);
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 600));
  });

  messageTest('no pop-up comes while the keyboard is up, and one on its way is given up when it comes up meanwhile',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    expect(kit.runtime.overlay.canShow(), isFalse);
    expect(kit.runtime.overlay.show(pop('iam_pop', 'dialog')), isFalse);
    tester.view.resetViewInsets();
    await tester.pump();

    final closed = <String>[];
    kit.source.delay = null;
    expect(kit.runtime.overlay.show(pop('iam_pop', 'dialog', onClosed: closed.add)), isTrue);
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['given_up']);
    expect(kit.heard.events, isEmpty);
    expect(kit.reports, isEmpty);
    expect(Safety.live, isEmpty);
  });

  messageTest('the screen is asked about just before the message goes up: a quiet screen gets nothing, without a report',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    var quiet = false;
    final closed = <String>[];
    kit.runtime.overlay.show(pop('iam_pop', 'dialog', allowed: () => !quiet, onClosed: closed.add));
    // The app moves to its PIN screen while the message is being got ready
    quiet = true;
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['given_up']);
    expect(kit.reports, isEmpty);
    // The next screen that isn't quiet gets it
    quiet = false;
    kit.runtime.overlay.show(pop('iam_pop', 'dialog', allowed: () => !quiet));
    await kit.settle();
    expect(find.byType(MessageSurface), findsOneWidget);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('a message on its way can be given up, with its name handed back; one that is up is left alone',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_first', 'dialog'));
    expect(kit.runtime.overlay.cancelPending()?.messageId, 'iam_first');
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.heard.events, isEmpty);
    kit.runtime.overlay.show(pop('iam_second', 'dialog'));
    await kit.settle();
    expect(kit.runtime.overlay.cancelPending(), isNull);
    expect(find.byType(MessageSurface), findsOneWidget);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('an app without the host widget: the message is reported once as having nowhere to go', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')], withHost: false));
    expect(kit.runtime.overlay.canShow(), isFalse);
    expect(kit.runtime.overlay.show(pop('iam_pop', 'dialog')), isFalse);
    expect(kit.runtime.overlay.show(pop('iam_pop', 'dialog')), isFalse);
    expect(kit.reports, ['iam_pop:host_unavailable']);
  });

  messageTest('a pop-up drawn again is noted as being drawn until the new drawing has been up for a moment',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_pop', 'bottom_sheet'));
    await kit.settle(const Duration(milliseconds: 600));
    expect(kit.noted, isEmpty);
    kit.runtime.overlay.redraw(requestOf('iam_pop', format: 'bottom_sheet', texts: {...cardTexts, 't_title': 'Kaabo'}));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(find.bySemanticsLabel('Kaabo'), findsOneWidget);
    expect(kit.noted, contains('iam_pop'), reason: 'the first drawing going does not take the note of the second');
    await tester.pump(const Duration(milliseconds: 300));
    expect(kit.noted, contains('iam_pop'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(kit.noted, isEmpty);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('a pop-up is drawn again in place for another language, and for a new width: the same showing',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_pop', 'bottom_sheet'));
    await kit.settle();
    kit.runtime.overlay.redraw(requestOf('iam_pop', format: 'bottom_sheet', texts: {...cardTexts, 't_title': 'Kaabo'}));
    await kit.settle();
    expect(find.bySemanticsLabel('Kaabo'), findsOneWidget);
    expect(find.bySemanticsLabel('Welcome'), findsNothing);
    expect(kit.heard.events, ['shown iam_pop #1', 'redrawn iam_pop #1']);

    // The phone is turned: narrower
    tester.view.physicalSize = const Size(360 * 3, 700 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await kit.settle();
    await kit.settle();
    expect(tester.getSize(find.byType(MessageSurface)).width, 360);
    // (It has been up for over a second by now, so it was also counted as seen: once, for the one showing)
    expect(kit.heard.events.where((event) => !event.startsWith('viewed')),
        ['shown iam_pop #1', 'redrawn iam_pop #1', 'redrawn iam_pop #1']);
    expect(kit.heard.of('viewed'), hasLength(1));
    expect(Safety.live.length, 1);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
    expect(Safety.live, isEmpty);
  });

  messageTest('a pop-up taller than its room scrolls inside it, paints nothing outside it, and says it doesn\'t fit',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf(
      'iam_tall',
      format: 'dialog',
      layout: cardLayout(children: [
        for (var i = 0; i < 12; i++) {'id': 'h$i', 'type': 'heading', 'text': 't_title', 'style': {'font_size': 60}},
      ]),
    )));
    await kit.settle();
    expect(kit.runtime.overlay.up!.fits, isFalse);
    final scroller = tester.getRect(find.ancestor(of: find.byType(MessageSurface), matching: find.byType(ListView)));
    expect(scroller.height, lessThanOrEqualTo(600));
    expect(tester.getSize(find.byType(MessageSurface)).height, greaterThan(600));
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  messageTest('the host leaving the tree takes its pop-up with it, on the next turn', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
    await kit.settle();
    await tester.pumpWidget(const SizedBox());
    await kit.settle();
    expect(kit.heard.events.last, 'hidden iam_pop #1 gone');
    expect(Safety.live, isEmpty);
    expect(kit.runtime.overlay.covering.value, isFalse);
    expectNothingEscaped(tester);
  });

  messageTest('an off switch takes a pop-up down at once', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_pop', 'dialog'));
    await kit.settle();
    kit.runtime.gate.manifestSays(false, 'paused');
    await tester.pump();
    expect(find.byType(MessageSurface), findsNothing);
    expect(kit.runtime.overlay.canShow(), isFalse, reason: 'and nothing comes up while messages are paused');
    await kit.settle();
  });

  messageTest('a message made for a place is shown to a paired preview phone in a sheet, after a note says where it lives',
      (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    var asked = 0;
    final note = PreviewNote('This message appears on Home (home_top)', 'Show it here', () => asked++);
    kit.runtime.overlay.showNote(note);
    await kit.settle();
    expect(find.text('Show it here'), findsNothing, reason: 'only a paired preview phone shows the note');

    await kit.runtime.gate.pairing();
    await kit.runtime.gate.paired();
    kit.runtime.overlay.showNote(note);
    await kit.settle();
    expect(find.text('This message appears on Home (home_top)'), findsOneWidget);
    // The note covers nothing but itself: the app above it still takes touches
    await tester.tap(find.text('Show it here'));
    await kit.settle();
    expect(asked, 1);
    expect(find.text('Show it here'), findsNothing);

    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_banner', format: 'inline_card', preview: true)));
    await kit.settle();
    expect(kit.runtime.overlay.up!.asked.shape, Presentation.previewSheet);
    expect(find.byType(MessageSurface), findsOneWidget);
    expect(find.text('Preview'), findsNothing, reason: 'a preview carries no mark');
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(seconds: 13));
  });

  messageTest('the keyboard coming up under a sheet lifts it', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(pop('iam_sheet', 'bottom_sheet'));
    await kit.settle();
    expect(tester.getBottomLeft(find.byType(MessageSurface)).dy, 600);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await kit.settle();
    expect(tester.getBottomLeft(find.byType(MessageSurface)).dy, 500);
    kit.runtime.overlay.dismiss('close');
    await kit.settle();
  });

  test('the widths pop-ups are planned for', () {
    // A sheet gets the window's width, 640 at most, and a full-screen message a column of 600 at most (a design
    // frame is drawn 540 wide at most, in the middle of it); a dialog the window less 24 on each side, 480 at
    // most; a message made for a place, shown in a sheet on a preview phone, what a place gets: the window less
    // 16 on each side, 600 at most
    expect(OverlayHost.widthOf(Presentation.sheet, 360), 360);
    expect(OverlayHost.widthOf(Presentation.sheet, 1024), 640);
    expect(OverlayHost.widthOf(Presentation.dialog, 360), 312);
    expect(OverlayHost.widthOf(Presentation.dialog, 1024), 480);
    expect(OverlayHost.widthOf(Presentation.fullScreen, 1024), 600);
    expect(OverlayHost.widthOf(Presentation.previewSheet, 360), 328);
    expect(OverlayHost.widthOf(Presentation.previewSheet, 1024), 600);
    // Never nothing, however small the screen
    expect(OverlayHost.widthOf(Presentation.dialog, 10), 1);
    expect(SystemChannels.navigation.name, 'flutter/navigation');
  });
}

/// Hears a pop-up come up and does something in that very moment; everything is passed on.
class _BackWhenShown extends Heard {
  _BackWhenShown(this.inner, this.then);

  final Heard inner;
  final void Function() then;

  @override
  void onShown(MessageRef ref, int showId) {
    inner.onShown(ref, showId);
    then();
  }

  @override
  void onHidden(MessageRef ref, int showId, String reason) => inner.onHidden(ref, showId, reason);
}
