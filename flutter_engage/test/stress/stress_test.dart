import 'dart:math';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/carousel/carousel.dart';
import 'package:clikgate_engage/src/host/ambient.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';
import 'walk.dart';

/// Everything the framework says was made and not given back yet (controllers, tickers, focus nodes, overlay
/// entries, text painters, pictures, layers, notifiers), counted by kind.
class _Made {
  final Map<Object, String> _alive = Map<Object, String>.identity();

  void _on(ObjectEvent event) {
    if (event is ObjectCreated) {
      _alive[event.object] = '${event.library} ${event.className}';
    } else if (event is ObjectDisposed) {
      _alive.remove(event.object);
    }
  }

  void start() => FlutterMemoryAllocations.instance.addListener(_on);

  void stop() => FlutterMemoryAllocations.instance.removeListener(_on);

  Map<String, int> get byKind {
    final out = <String, int>{};
    for (final kind in _alive.values) {
      out[kind] = (out[kind] ?? 0) + 1;
    }
    return out;
  }
}

/// One round of a stress test.
typedef Round = Future<void> Function(int round);

/// The screen with nothing of the app's on it, and everything that was on its way arrived or dropped.
Future<void> _empty(WidgetTester tester, Kit kit) async {
  // In front: an app in the background draws no frame, so nothing would leave its screen
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(const SizedBox());
  await settleReal(tester, kit);
  // Showings kept for a place that might come back have run out by now
  await kit.settle(const Duration(seconds: 6));
}

void _expectNothingLeft(WidgetTester tester, Kit kit) {
  final runtime = kit.runtime;
  expect([for (final session in Safety.live) session.ref.messageId], isEmpty, reason: 'no message is still held');
  expect(runtime.showings, isEmpty);
  expect(runtime.places, isEmpty);
  expect(runtime.overlay.up, isNull);
  expect(runtime.overlay.covering.value, isFalse);
  // ignore: invalid_use_of_protected_member
  expect(runtime.overlay.covering.hasListeners, isFalse);
  expect(runtime.ambient.listening, 0);
  expect(runtime.memory?.used ?? 0, 0, reason: 'every decoded picture was given back');
  expect(runtime.memory?.count ?? 0, 0);
  expect(find.byType(MessageSurface), findsNothing);
  expectNothingEscaped(tester);
}

/// A stress test: [rounds] rounds of what [prepare] returns, with three things watched all the way.
///
/// - **Nothing escapes:** after every round nothing reached the app's error handlers.
/// - **Nothing leaks:** after the first [warm] rounds the screen is emptied and what the framework still holds is
///   counted; after all the rounds it is counted again and must be the same, and the add-on itself holds no
///   message, no showing, no place, no listener and no decoded picture.
/// - **Nothing freezes:** every guarded call is timed with the real clock (the test's own time stands still
///   while code runs), and the longest one must be shorter than the time that takes a message down. Slow calls
///   don't end messages here, so the first two are counted for every round. The machine the tests run on can
///   stall by itself (it compiles as it goes, and it may be short of memory), so the rounds are run up to
///   three times and the best run counts: a call that is slow because of what it does is slow every time.
void stressTest(String description,
    {required int rounds, required int warm, required Future<Round> Function(WidgetTester tester, Kit kit) prepare}) {
  testWidgets(description, (tester) async {
    final semantics = tester.ensureSemantics();
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    var worst = 0;
    GuardSite? where;
    try {
      for (var attempt = 0; attempt < 3; attempt++) {
        final kit = await Kit.start(tester);
        final real = Stopwatch()..start();
        MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch + real.elapsedMicroseconds;
        MainBudget.enforce = false;
        final made = _Made()..start();
        try {
          final round = await prepare(tester, kit);
          for (var i = 0; i < warm; i++) {
            await round(i);
            expectNothingEscaped(tester);
          }
          await _empty(tester, kit);
          _expectNothingLeft(tester, kit);
          final before = made.byKind;
          for (var i = warm; i < rounds; i++) {
            await round(i);
            expectNothingEscaped(tester);
          }
          await _empty(tester, kit);
          _expectNothingLeft(tester, kit);
          expect(made.byKind, before, reason: 'what ${rounds - warm} more rounds made was all given back');
        } finally {
          made.stop();
          kit.runtime.ambient.stop();
          kit.runtime.assets?.stop();
          tester.view.reset();
          tester.platformDispatcher.clearAllTestValues();
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        }
        worst = MainBudget.worstMicros;
        where = MainBudget.worstSite;
        // ignore: avoid_print
        print('stress: $rounds rounds, the longest guarded call took ${(worst / 1000).toStringAsFixed(1)} ms '
            '(${where?.name}), all of them together ${(MainBudget.totalMicros / 1000).round()} ms');
        if (worst < MainBudget.hardMicros) break;
      }
      expect(worst, lessThan(MainBudget.hardMicros),
          reason: 'the longest guarded call (${where?.name}) must leave the frame its time');
    } finally {
      ErrorNet.remove();
      semantics.dispose();
    }
  });
}

/// A card with a picture, a heading, a line of text and a button that closes.
Map<String, Object?> _richLayout(String assetId) => cardLayout(children: [
      {'id': 'pic', 'type': 'image', 'asset_id': assetId, 'alt': 't_alt', 'style': {'width': 60, 'height': 60}},
      {'id': 'title', 'type': 'heading', 'text': 't_title'},
      {'id': 'body', 'type': 'text', 'text': 't_body'},
      {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
    ]);

RenderRequest _request(String id, String format, Map<String, Object?>? assets, {String title = 'Welcome'}) => RenderRequest(
      ref: MessageRef(id, 1),
      message: LayoutParser.parse(format, assets == null ? cardLayout() : _richLayout(assets.keys.first)),
      texts: {...cardTexts, 't_alt': 'A picture', 't_title': title},
      policy: const ActionPolicy(),
      assets: assets,
    );

const _formats = ['bottom_sheet', 'dialog', 'full_screen'];
const _sizes = [Size(360, 640), Size(412, 900), Size(800, 600), Size(320, 568)];

void main() {
  stressTest('pop-ups shown and closed in every way, 132 times: nothing escapes, leaks or freezes', rounds: 132, warm: 24,
      prepare: (tester, kit) async {
    final assets = await storedPicture(kit);
    final host = kit.runtime.overlay;
    return (int i) async {
      final kind = i % 12;
      final format = _formats[i % 3];
      final picture = i % 4 == 3;
      final id = kind == 9 ? 'iam_low_$i' : 'iam_pop_${i % 5}';
      if (find.byType(ClikgateMessagesHost).evaluate().isEmpty) {
        await tester.pumpWidget(kit.app(const [Text('home')]));
        await tester.pump();
      }
      final closed = <String>[];
      expect(host.show(OverlayRequest(_request(id, format, picture ? assets : null), onClosed: closed.add)), isTrue,
          reason: 'round $i');
      if (kind == 0) {
        // Given up while it is being got ready: nothing was shown, and nobody is told it closed
        host.cancelPending();
        await kit.settle();
        expect(host.up, isNull);
        expect(closed, isEmpty);
        expect(Safety.live, isEmpty);
        return;
      }
      await (picture ? settleReal(tester, kit) : kit.settle());
      expect(host.up, isNotNull, reason: 'round $i');
      switch (kind) {
        case 1:
          host.dismiss('close');
        case 2:
          await tester.binding.handlePopRoute();
        case 3:
          await tester.tapAt(const Offset(3, 3));
        case 4:
          await tester.tap(find.bySemanticsLabel('Got it'), warnIfMissed: false);
        case 5:
          await tester.drag(find.byType(MessageSurface), const Offset(0, 400), warnIfMissed: false);
        case 6:
          host.redraw(_request(id, format, picture ? assets : null, title: 'Hello again'));
          await (picture ? settleReal(tester, kit) : kit.settle());
          host.back();
        case 7:
          // The screen turns, and turns back
          tester.view.physicalSize = const Size(700 * 3, 360 * 3);
          await tester.pump();
          await (picture ? settleReal(tester, kit) : kit.settle());
          tester.view.resetPhysicalSize();
          await tester.pump();
        case 8:
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          await tester.pump(const Duration(milliseconds: 50));
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
        case 9:
          // The phone runs short of memory while the message is up
          tester.binding.handleMemoryPressure();
        case 10:
          // One at a time, and nothing is closed twice
          expect(host.show(OverlayRequest(_request('iam_other', format, null))), isFalse);
          host.dismiss('close');
          host.dismiss('outside');
          expect(host.show(OverlayRequest(_request('iam_other', format, null))), isFalse);
        case 11:
          // The host widget itself goes
          await tester.pumpWidget(const SizedBox());
      }
      await kit.settle();
      // A full-screen message has no outside, and a dialog no swipe
      if (host.up != null) host.dismiss('close');
      await kit.settle(const Duration(milliseconds: 600));
      expect(host.up, isNull, reason: 'round $i');
      expect(closed, hasLength(1), reason: 'round $i: told once that it closed');
      expect(Safety.live, isEmpty, reason: 'round $i');
      expect(kit.runtime.showings, isEmpty);
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.reports.where((report) => !report.endsWith(':memory_low')), isEmpty);
    };
  });

  stressTest('places mounted, resized, restyled, scrolled, changed and removed, 100 times: nothing escapes, leaks or freezes',
      rounds: 100, warm: 20, prepare: (tester, kit) async {
    final assets = await storedPicture(kit);
    const scales = [1.0, 1.3, 0.85, 2.0];
    final slides = requestOf('iam_car',
        format: 'inline_carousel', layout: carouselLayout(4, carousel: {'interval_seconds': 3}), texts: carouselTexts(4));
    return (int i) async {
      tester.view.physicalSize = _sizes[i % 4] * 3;
      tester.platformDispatcher.textScaleFactorTestValue = scales[(i ~/ 2) % 4];
      tester.platformDispatcher.platformBrightnessTestValue = i % 3 == 0 ? Brightness.dark : Brightness.light;
      kit.source.places['top'] = one(_request('iam_top_${i % 3}', 'inline_card', null, title: 'Round $i'));
      kit.source.places['mid'] = i.isEven ? one(_request('iam_pic', 'inline_card', assets)) : null;
      kit.source.places['car'] = i % 5 == 4
          ? several([for (final id in ['iam_a', 'iam_b', 'iam_c']) _request(id, 'inline_card', null)])
          : one(slides);
      await tester.pumpWidget(kit.app(const [
        ClikgatePlace('top'),
        SizedBox(height: 200),
        ClikgatePlace('mid'),
        ClikgatePlace('car'),
        SizedBox(height: 1400),
      ]));
      await settleReal(tester, kit);
      expect(find.byType(MessageSurface), findsWidgets, reason: 'round $i');
      // Scrolled away and back
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      scroll.jumpTo(700);
      await tester.pump();
      scroll.jumpTo(0);
      await tester.pump();
      // Another message in the same place
      kit.source.places['top'] = one(_request('iam_top_${(i + 1) % 3}', 'inline_card', null));
      kit.runtime.invalidate();
      await kit.settle();
      if (i % 4 == 1) {
        // Nothing is eligible any more: the places close
        kit.source.places['top'] = null;
        kit.source.places['car'] = null;
        kit.runtime.invalidate();
        await kit.settle();
      }
      if (i % 3 == 2) {
        // The screen goes, and every place with it
        await tester.pumpWidget(kit.app(const [SizedBox(height: 10)]));
        await kit.settle();
        expect(Safety.live, isEmpty, reason: 'round $i');
        expect(kit.runtime.showings, isEmpty);
        expect(kit.runtime.places, isEmpty);
        expect(find.byType(MessageSurface), findsNothing);
      }
      expect(kit.reports, isEmpty, reason: 'round $i');
    };
  });

  stressTest('a carousel moved 200 times by hand, by itself, under a pop-up and in the background: nothing escapes, leaks or freezes',
      rounds: 200, warm: 32, prepare: (tester, kit) async {
    kit.source.places['car'] = one(requestOf('iam_car',
        format: 'inline_carousel', layout: carouselLayout(5, carousel: {'interval_seconds': 3}), texts: carouselTexts(5)));
    final host = kit.runtime.overlay;
    Future<void> frames(int count) async {
      for (var i = 0; i < count; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    return (int i) async {
      if (find.byType(MessageCarousel).evaluate().isEmpty) {
        await tester.pumpWidget(kit.app(const [SizedBox(height: 40), ClikgatePlace('car'), SizedBox(height: 300)]));
        await kit.settle();
      }
      expect(find.byType(MessageCarousel), findsOneWidget, reason: 'round $i');
      CarouselState carousel() => tester.state<CarouselState>(find.byType(MessageCarousel));
      final before = carousel().front;
      // It moves by itself only while nothing says it shouldn't
      final still = Ambient.stillness || Ambient.screenReader;
      switch (i % 8) {
        case 0:
        case 1:
        case 2:
          await tester.drag(find.byType(MessageCarousel), const Offset(-500, 0), warnIfMissed: false);
          await frames(25);
          expect(carousel().front, isNot(before), reason: 'round $i: a swipe moves it');
        case 3:
          await tester.drag(find.byType(MessageCarousel), const Offset(500, 0), warnIfMissed: false);
          await frames(25);
          expect(carousel().front, isNot(before), reason: 'round $i: a swipe moves it');
        case 4:
          // Long enough for it to start again after a touch, and to move
          await tester.pump(const Duration(milliseconds: 5200));
          await frames(25);
          await tester.pump(const Duration(milliseconds: 3100));
          await frames(25);
          expect(carousel().front, still ? before : isNot(before), reason: 'round $i: by itself');
        case 5:
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          await tester.pump(const Duration(seconds: 7));
          await frames(25);
          expect(carousel().front, before, reason: 'round $i: nothing moves in the background');
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
        case 6:
          expect(host.show(OverlayRequest(_request('iam_over_${i % 3}', 'bottom_sheet', null))), isTrue);
          await kit.settle();
          await tester.pump(const Duration(seconds: 7));
          await frames(25);
          expect(carousel().front, before, reason: 'round $i: nothing moves under a pop-up');
          host.dismiss('close');
          await kit.settle(const Duration(milliseconds: 600));
          expect(host.up, isNull);
        case 7:
          // Animations switched off on the phone, a screen reader switched on, and back
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(disableAnimations: i % 16 == 7, accessibleNavigation: i % 32 == 15);
          await tester.pump(const Duration(seconds: 7));
          await frames(25);
          if (Ambient.stillness || Ambient.screenReader) {
            expect(carousel().front, before, reason: 'round $i: it stands still for whoever asked for no motion');
          }
      }
      expect(carousel().front, inInclusiveRange(0, 4), reason: 'round $i');
      expect(kit.reports, isEmpty, reason: 'round $i');
    };
  });

  stressTest('600 things at random, one into the other: nothing escapes, leaks or freezes', rounds: 600, warm: 150,
      prepare: (tester, kit) async {
    final random = Random(20261201);
    final assets = await storedPicture(kit);
    final host = kit.runtime.overlay;
    final gate = kit.runtime.gate;
    const reasons = ['close', 'outside', 'swipe', 'back', 'action'];
    RenderRequest some() => _request('iam_${random.nextInt(6)}', random.nextBool() ? 'inline_card' : 'inline_banner',
        random.nextInt(3) == 0 ? assets : null,
        title: 'Title ${random.nextInt(3)}');
    void fill() {
      final slides = requestOf('iam_car',
          format: 'inline_carousel', layout: carouselLayout(3, carousel: {'interval_seconds': 3}), texts: carouselTexts(3));
      kit.source.places['top'] = random.nextInt(5) == 0 ? null : one(some());
      kit.source.places['mid'] = random.nextInt(3) == 0 ? several([some(), _request('iam_z', 'inline_card', null)]) : one(some());
      kit.source.places['car'] = random.nextBool() ? one(slides) : null;
    }

    fill();
    return (int i) async {
      // The app is always there; what is in it changes
      if (find.byType(ClikgateMessagesHost).evaluate().isEmpty) {
        await tester.pumpWidget(kit.app(const [ClikgatePlace('top'), SizedBox(height: 120), ClikgatePlace('mid')]));
      }
      final op = random.nextInt(19);
      printOnFailure('step $i: $op, live ${[for (final session in Safety.live) session.ref.messageId]}');
      switch (op) {
        case 0:
        case 1:
        case 2:
          host.show(OverlayRequest(_request('iam_pop_${random.nextInt(6)}', _formats[random.nextInt(3)],
              random.nextInt(3) == 0 ? assets : null)));
        case 3:
          host.dismiss(reasons[random.nextInt(reasons.length)]);
        case 4:
          await tester.binding.handlePopRoute();
        case 5:
          // Somewhere on the screen, or on a button of a message when one is there
          final buttons = find.bySemanticsLabel('Got it');
          if (random.nextBool() && buttons.evaluate().isNotEmpty) {
            await tester.tap(buttons.first, warnIfMissed: false);
          } else {
            await tester.tapAt(Offset(random.nextInt(300) + 10, random.nextInt(500) + 10));
          }
        case 6:
          await tester.dragFrom(Offset(random.nextInt(300) + 10, random.nextInt(400) + 60),
              Offset(random.nextInt(600) - 300, random.nextInt(600) - 300));
        case 7:
          await tester.pumpWidget(kit.app(const [
            ClikgatePlace('top'),
            SizedBox(height: 120),
            ClikgatePlace('mid'),
            ClikgatePlace('car'),
            SizedBox(height: 900),
          ]));
        case 8:
          await tester.pumpWidget(kit.app(const [SizedBox(height: 300), ClikgatePlace('mid'), ClikgatePlace('top')]));
        case 9:
          await tester.pumpWidget(kit.app(const [SizedBox(height: 10)]));
        case 10:
          tester.view.physicalSize = _sizes[random.nextInt(4)] * 3;
        case 11:
          tester.platformDispatcher.platformBrightnessTestValue = random.nextBool() ? Brightness.dark : Brightness.light;
          tester.platformDispatcher.textScaleFactorTestValue = random.nextBool() ? 1.0 : 1.3;
        case 12:
          tester.binding.handleAppLifecycleStateChanged(
              kit.runtime.ambient.inFront ? AppLifecycleState.paused : AppLifecycleState.resumed);
        case 13:
          // In the background nothing is on show: memory is given back and nobody loses a message
          if (!kit.runtime.ambient.inFront) tester.binding.handleMemoryPressure();
        case 14:
          fill();
          kit.runtime.invalidate();
        case 15:
          host.redraw();
        case 16:
          host.cancelPending();
        case 17:
          gate.setEnabled(random.nextInt(3) != 0);
        case 18:
          gate.manifestSays(random.nextInt(3) != 0, 'paused');
      }
      await tester.pump(Duration(milliseconds: random.nextInt(140)));
      // Now and then a picture gets the time to arrive
      if (random.nextInt(5) == 0) await settleReal(tester, kit);
      // The background and the off switches don't last: most of the time messages can show
      if (random.nextInt(4) == 0) {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        gate.setEnabled(true);
        gate.manifestSays(true, null);
      }
      expect(Safety.live.length, lessThanOrEqualTo(12), reason: 'step $i');
      expect(kit.reports, isEmpty, reason: 'step $i');
      if (i == 599) {
        // The steps did put messages on the screen and take them off, in every way
        final shown = kit.heard.of('shown').length;
        final hidden = kit.heard.of('hidden');
        printOnFailure('shown $shown, hidden ${hidden.length}, taps ${kit.heard.of('tapped').length}');
        expect(shown, greaterThan(100));
        expect(kit.heard.of('tapped'), isNotEmpty);
        for (final reason in ['close', 'back', 'gone', 'replaced', 'action']) {
          expect(hidden.where((event) => event.endsWith(' $reason')), isNotEmpty, reason: reason);
        }
      }
    };
  });

  testWidgets('faults at random moments over 60 launches: nothing ever escapes, and nothing half-shown stays', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      var thrown = 0;
      for (var seed = 0; seed < 60; seed++) {
        final kit = await Kit.start(tester);
        final random = Random(seed);
        Faults.hook = (site) {
          if (notWalked.contains(site) || random.nextInt(100) >= 4) return;
          thrown++;
          final kind = random.nextInt(4);
          printOnFailure('launch $seed: ${site.name} $kind');
          if (kind == 3) return kit.spin(const Duration(milliseconds: 130));
          throw kind == 0 ? StateError('injected') : (kind == 1 ? StackOverflowError() : OutOfMemoryError());
        };
        await life(tester, kit);
        Faults.hook = null;
        expectNothingEscaped(tester);
        await kit.settle();
        // Whatever is on the screen belongs to a message that is alive, and a pop-up that is gone covers nothing
        for (final surface in tester.widgetList<MessageSurface>(find.byType(MessageSurface))) {
          final session = surface.prepared.session;
          expect(session.alive, isTrue, reason: 'launch $seed: ${session.ref.messageId} ${session.failure?.code}');
        }
        if (Safety.tripped) expect(find.byType(MessageSurface), findsNothing, reason: 'launch $seed');
        final up = kit.runtime.overlay.up;
        expect(up == null || up.session.alive, isTrue, reason: 'launch $seed');
        expect(kit.runtime.overlay.covering.value, up != null, reason: 'launch $seed');
        // And when the screen goes, nothing of a message is left behind, whatever broke on the way
        await tester.pumpWidget(const SizedBox());
        await kit.settle(const Duration(seconds: 2));
        expect([for (final session in Safety.live) session.ref.messageId], isEmpty, reason: 'launch $seed');
        expect(kit.runtime.showings, isEmpty, reason: 'launch $seed');
        expect(kit.runtime.places, isEmpty, reason: 'launch $seed');
        expect(kit.runtime.overlay.up, isNull, reason: 'launch $seed');
        kit.runtime.ambient.stop();
        kit.runtime.assets?.stop();
        expectNothingEscaped(tester);
      }
      expect(thrown, greaterThan(100), reason: 'the launches did meet faults');
    } finally {
      Faults.hook = null;
      ErrorNet.remove();
      semantics.dispose();
    }
  });

  messageTest('what was counted as seen is forgotten with its showing, however long the app runs', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('home')]));
    final host = kit.runtime.overlay;
    for (var i = 0; i < 260; i++) {
      expect(host.show(OverlayRequest(requestOf('iam_pop_${i % 4}', format: 'dialog'))), isTrue, reason: 'round $i');
      await kit.settle(const Duration(milliseconds: 1500));
      host.dismiss('close');
      await kit.settle(const Duration(milliseconds: 600));
    }
    expect(kit.heard.of('viewed'), hasLength(260));
    expect(kit.runtime.counted.length, lessThanOrEqualTo(201));
    expect(kit.reports, isEmpty);
    expectNothingEscaped(tester);
  });
}
