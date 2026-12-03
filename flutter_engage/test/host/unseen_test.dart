import 'dart:async';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/carousel/carousel.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// A view is billed, and uses up "at most once a day". So a message nobody can see is never counted: not in a
/// tab that is kept alive but not shown, not under the app's own dialog or sheet, not while the app is away.
void main() {
  /// The app with [body] as its only page, inside the host.
  Widget app(Kit kit, Widget body) => MaterialApp(
        navigatorObservers: [kit.runtime.routes],
        builder: (context, child) => ClikgateMessagesHost(child: child!),
        home: Scaffold(body: body),
      );

  final hidden = <String, Widget Function(bool shown, Widget place)>{
    'in a tab that is kept alive but not shown': (shown, place) =>
        IndexedStack(index: shown ? 1 : 0, children: [const Text('first tab'), ListView(children: [place])]),
    'under a parent that keeps it offstage': (shown, place) => Offstage(offstage: !shown, child: ListView(children: [place])),
    'kept for its state only': (shown, place) => Visibility(
        visible: shown, maintainState: true, maintainAnimation: true, maintainSize: true, child: ListView(children: [place])),
    'in a panel that is closed': (shown, place) => ListView(children: [
          const Text('a panel'),
          ClipRect(child: Align(alignment: Alignment.topCenter, heightFactor: shown ? 1 : 0, child: place)),
        ]),
  };
  hidden.forEach((where, build) {
    messageTest('a place $where is never counted; shown again, it is counted after its own full second', (tester, kit) async {
      kit.source.places['home_top'] = one(requestOf('iam_card'));
      await tester.pumpWidget(app(kit, build(false, const ClikgatePlace('home_top'))));
      await kit.settle(const Duration(seconds: 5));
      expect(kit.heard.of('shown'), ['shown iam_card #1'], reason: 'it is there, drawn and ready');
      expect(kit.heard.of('viewed'), isEmpty, reason: 'and nobody can see it');
      // Shown: nothing tells the place, so it finds out by looking again
      await tester.pumpWidget(app(kit, build(true, const ClikgatePlace('home_top'))));
      await tester.pump(const Duration(milliseconds: 600));
      expect(kit.heard.of('viewed'), isEmpty, reason: 'its second starts when it can be seen');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      expect(kit.heard.of('viewed'), hasLength(1));
      await tester.pumpWidget(const SizedBox());
      await kit.settle();
    });
  });

  messageTest('nothing polls for a place that was scrolled away: the scroll itself says when it is back', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 3000)]));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    tester.state<ScrollableState>(find.byType(Scrollable).first).position.jumpTo(1500);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    // No timer of the add-on's is left running for it
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(seconds: 30));
    expect(kit.heard.of('viewed'), isEmpty);
  });

  for (final cover in ['a dialog of the app\'s own', 'a bottom sheet of the app\'s own']) {
    messageTest('a place under $cover is not counted while it is covered', (tester, kit) async {
      kit.source.places['home_top'] = one(requestOf('iam_card'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 1));
      }
      final context = tester.element(find.byType(ListView));
      if (cover.startsWith('a dialog')) {
        unawaited(showGeneralDialog<void>(
            context: context, pageBuilder: (_, __, ___) => const ColoredBox(color: Color(0xFF000000), child: Text('PIN'))));
      } else {
        unawaited(showModalBottomSheet<void>(context: context, builder: (_) => const SizedBox(height: 200, child: Text('pay'))));
      }
      await tester.pump();
      await kit.settle(const Duration(seconds: 4));
      expect(kit.heard.of('viewed'), isEmpty);
      // Closed: the place's page is in front again
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await kit.settle(const Duration(milliseconds: 600));
      expect(kit.heard.of('viewed'), isEmpty);
      await kit.settle(const Duration(milliseconds: 900));
      expect(kit.heard.of('viewed'), hasLength(1));
    });
  }

  messageTest('a pop-up that was up when the app left for a moment is counted once the app is back', (tester, kit) async {
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog')));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 300));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 3));
    expect(kit.heard.of('viewed'), isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    expect(kit.heard.of('viewed'), isEmpty, reason: 'a new full second, counted from its return');
    await tester.pump(const Duration(milliseconds: 200));
    expect(kit.heard.of('viewed'), ['viewed iam_pop #1 - 1000ms']);
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 600));
  });

  messageTest('a pop-up taller than twice its room is still counted: its room is full of it', (tester, kit) async {
    tester.view.physicalSize = const Size(400 * 3, 300 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final tall = cardLayout(children: [
      for (var i = 0; i < 12; i++) {'id': 'line$i', 'type': 'text', 'text': 't_body', 'style': {'font_size': 28}},
    ]);
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_tall', format: 'dialog', layout: tall)));
    await kit.settle(const Duration(milliseconds: 1500));
    expect(kit.runtime.overlay.up?.fits, isFalse);
    expect(kit.heard.of('viewed'), hasLength(1));
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 600));
  });

  messageTest('a draft on a preview phone is never counted, whoever listens', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_draft', preview: true));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle(const Duration(seconds: 5));
    expect(find.byType(MessageSurface), findsOneWidget);
    expect(kit.heard.of('viewed'), isEmpty);
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_draft_pop', format: 'dialog', preview: true)));
    await kit.settle(const Duration(seconds: 5));
    expect(kit.heard.of('shown'), hasLength(2));
    expect(kit.heard.of('viewed'), isEmpty);
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 600));
  });

  group('a carousel', () {
    PlaceContent slides() => one(requestOf('iam_car',
        format: 'inline_carousel', layout: carouselLayout(3, carousel: {'interval_seconds': 3}), texts: carouselTexts(3)));

    messageTest('in a tab that isn\'t shown stands still and counts nothing; shown, it moves on and counts', (tester, kit) async {
      kit.source.places['car'] = slides();
      Widget tabs(int index) => app(
          kit,
          IndexedStack(index: index, children: [
            const Text('first tab'),
            ListView(children: const [ClikgatePlace('car')]),
          ]));
      await tester.pumpWidget(tabs(0));
      await kit.settle(const Duration(seconds: 20));
      expect(kit.heard.of('shown'), hasLength(1));
      expect(kit.heard.of('slide'), ['slide iam_car #1 s0 0'], reason: 'it never moved by itself');
      expect(kit.heard.of('viewed'), isEmpty);
      await tester.pumpWidget(tabs(1));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 1100));
      // The carousel as one message, and the slide in front, each seen for its own second
      expect(kit.heard.of('viewed').map((e) => e.split(' ').take(4).join(' ')),
          unorderedEquals(<String>['viewed iam_car #1 -', 'viewed iam_car #1 s0']));
      await tester.pump(const Duration(milliseconds: 3100));
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.state<CarouselState>(find.byType(MessageCarousel)).front, 1);
      await tester.pumpWidget(const SizedBox());
      await kit.settle();
    });

    messageTest('keeps its counts when its parent is built again and again', (tester, kit) async {
      // Two messages a place rotates, written without const, under a parent that rebuilds twice a second
      kit.source.places['home_top'] = several([requestOf('iam_a'), requestOf('iam_b')]);
      final tick = ValueNotifier<int>(0);
      addTearDown(tick.dispose);
      await tester.pumpWidget(app(
        kit,
        ValueListenableBuilder<int>(
          valueListenable: tick,
          // ignore: prefer_const_constructors
          builder: (_, value, __) => ListView(children: [Text('$value'), ClikgatePlace('home_top')]),
        ),
      ));
      for (var i = 0; i < 16; i++) {
        tick.value++;
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(kit.heard.of('viewed'), isNotEmpty, reason: 'a rebuild starts nobody\'s second again');
      expect(kit.heard.of('viewed').first, startsWith('viewed iam_a #1'));
      expect(Safety.live, hasLength(2));
      await tester.pumpWidget(const SizedBox());
      await kit.settle();
    });
  });
}
