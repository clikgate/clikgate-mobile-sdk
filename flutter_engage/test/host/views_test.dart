import 'dart:async';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// A view is a message at least half visible, in front, for a full second by the clock; once per showing.
/// Views are what an organisation pays for, so every way of counting one too many, or one too early, is here.
void main() {
  OverlayRequest pop(String id, String format) => OverlayRequest(requestOf(id, format: format));

  messageTest('0.9 seconds on screen is no view; the full second is one, with the time measured', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    // Got ready, opened (200 ms), and looked at for the first time 280 ms after it came up
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    await tester.pump(const Duration(milliseconds: 280));
    await tester.pump(const Duration(milliseconds: 900));
    expect(kit.heard.of('viewed'), isEmpty);
    await tester.pump(const Duration(milliseconds: 150));
    final viewed = kit.heard.of('viewed');
    expect(viewed, hasLength(1));
    final ms = int.parse(RegExp(r'(\d+)ms').firstMatch(viewed.single)!.group(1)!);
    expect(ms, inInclusiveRange(1000, 1100));
    // Nothing more is counted however long it stays, or however often it is drawn again
    kit.source.places['home_top'] = one(requestOf('iam_card', look: 'again'));
    kit.runtime.invalidate();
    await kit.settle(const Duration(seconds: 5));
    expect(kit.heard.of('viewed'), hasLength(1));
  });

  messageTest('a message that goes away within its second and comes back starts a new full second', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 2000)]));
    await kit.settle(const Duration(milliseconds: 500));
    // Scrolled off the screen after about half a second
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    scroll.jumpTo(1000);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(kit.heard.of('viewed'), isEmpty);
    scroll.jumpTo(0);
    await tester.pump();
    await kit.settle(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 700));
    expect(kit.heard.of('viewed'), isEmpty, reason: 'the half second before it left does not count');
    await tester.pump(const Duration(milliseconds: 500));
    expect(kit.heard.of('viewed'), hasLength(1));
  });

  messageTest('a banner nobody scrolled to is never counted; half of it on screen is enough', (tester, kit) async {
    kit.source.places['low'] = one(requestOf('iam_low'));
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => ClikgateMessagesHost(child: child!),
      home: const Scaffold(
        body: SingleChildScrollView(child: Column(children: [SizedBox(height: 900), ClikgatePlace('low'), SizedBox(height: 900)])),
      ),
    ));
    await kit.settle(const Duration(seconds: 3));
    expect(kit.heard.of('shown'), ['shown iam_low #1']);
    expect(kit.heard.of('viewed'), isEmpty);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    final height = tester.getSize(find.byType(ClikgatePlace)).height;
    // A third of it shows: not yet
    scroll.jumpTo(300 + height / 3);
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(kit.heard.of('viewed'), isEmpty);
    scroll.jumpTo(300 + height * 0.6);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(kit.heard.of('viewed'), hasLength(1));
  });

  messageTest('a dialog and a banner up together are two showings, each counted once from its own widgets', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_banner'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    kit.runtime.overlay.show(pop('iam_dialog', 'dialog'));
    await kit.settle(const Duration(milliseconds: 1500));
    expect(kit.heard.of('shown'), unorderedEquals(['shown iam_banner #1', 'shown iam_dialog #2']));
    // The dialog is counted; the banner under it counts no time while the dialog is up
    expect(kit.heard.of('viewed').map((e) => e.split(' ')[1]), ['iam_dialog']);
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 600));
    expect(kit.heard.of('viewed'), hasLength(1), reason: 'the banner\'s second starts when the dialog has gone');
    await tester.pump(const Duration(milliseconds: 800));
    expect(kit.heard.of('viewed').map((e) => e.split(' ')[1]), ['iam_dialog', 'iam_banner']);
  });

  messageTest('closing a dialog early doesn\'t stop the banner\'s count, and the dialog itself isn\'t counted', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_banner'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle(const Duration(milliseconds: 100));
    kit.runtime.overlay.show(pop('iam_dialog', 'dialog'));
    await kit.settle(const Duration(milliseconds: 300));
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 1500));
    expect(kit.heard.of('viewed').map((e) => e.split(' ')[1]), ['iam_banner']);
  });

  messageTest('a banner under a full-screen message is never counted while it is covered', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_banner'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    kit.runtime.overlay.show(pop('iam_full', 'full_screen'));
    await kit.settle(const Duration(seconds: 4));
    expect(kit.heard.of('viewed').map((e) => e.split(' ')[1]), ['iam_full']);
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 1500));
  });

  messageTest('no time on screen is counted while the app is in the background', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    await kit.settle(const Duration(milliseconds: 100));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 5));
    expect(kit.heard.of('viewed'), isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await kit.settle(const Duration(milliseconds: 900));
    expect(kit.heard.of('viewed'), isEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    expect(kit.heard.of('viewed'), hasLength(1));
  });

  messageTest('a banner on a page that another page covers is not counted', (tester, kit) async {
    kit.source.places['home_top'] = one(requestOf('iam_card'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    unawaited(tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('over')))));
    // The new page slides in over a few frames
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await kit.settle(const Duration(seconds: 3));
    expect(kit.heard.of('viewed'), isEmpty);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await kit.settle(const Duration(milliseconds: 1500));
    expect(kit.heard.of('viewed'), hasLength(1));
  });
}
