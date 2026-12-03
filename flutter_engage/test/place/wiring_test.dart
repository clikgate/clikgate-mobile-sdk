import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/carousel/carousel.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// What the places and pop-ups do with the layout engine's shared rules: text size by design mode, messages
/// that rotate in one place, and what changes by the clock alone.
void main() {
  String iso(int ms) {
    final at = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)}T${two(at.hour)}:${two(at.minute)}:${two(at.second)}Z';
  }

  messageTest('"Match my app" grows with the phone\'s text size up to twice; a design stops at the organisation\'s cap',
      (tester, kit) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    kit.source.places['match'] = one(requestOf('iam_match', layout: cardLayout(mode: 'match_app')));
    kit.source.places['design'] = one(requestOf('iam_design'));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('match'), ClikgatePlace('design')]));
    await kit.settle();
    final scales = {
      for (final surface in tester.widgetList<MessageSurface>(find.byType(MessageSurface)))
        surface.prepared.session.ref.messageId: surface.prepared.plan.frames.first.textScale,
    };
    expect(scales['iam_match'], closeTo(1.8, 1e-9));
    expect(scales['iam_design'], closeTo(1.3, 1e-9));

    tester.platformDispatcher.textScaleFactorTestValue = 3;
    await kit.settle();
    final larger = {
      for (final surface in tester.widgetList<MessageSurface>(find.byType(MessageSurface)))
        surface.prepared.session.ref.messageId: surface.prepared.plan.frames.first.textScale,
    };
    expect(larger['iam_match'], closeTo(2, 1e-9));
    expect(larger['iam_design'], closeTo(1.3, 1e-9));
  });

  messageTest('the messages a place rotates share the tallest one\'s height, each laid out to it', (tester, kit) async {
    tester.view.physicalSize = const Size(360 * 3, 800 * 3);
    addTearDown(tester.view.resetPhysicalSize);
    final tall = cardLayout(children: [
      for (var i = 0; i < 4; i++) {'id': 'line$i', 'type': 'text', 'text': 't_body'},
    ]);
    kit.source.places['home_top'] = several([requestOf('iam_short'), requestOf('iam_tall', layout: tall)]);
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    // Every message the place rotates, also the ones that aren't in front
    final plans = {
      for (final page in tester.widget<MessageCarousel>(find.byType(MessageCarousel)).pages)
        page.prepared.session.ref.messageId: page.prepared.plan.frames.first,
    };
    expect(plans.keys, containsAll(<String>['iam_short', 'iam_tall']));
    final short = plans['iam_short']!;
    final long = plans['iam_tall']!;
    expect(short.heightUnits, long.heightUnits);
    // Its root fills the shared height, as a slide's does: nothing is left under it in another colour
    expect(short.blocks.first.h, short.heightUnits);
    expect(kit.reports, isEmpty);
  });

  messageTest('one of the messages a place rotates can\'t be drawn: it is left out with its reason, the others show',
      (tester, kit) async {
    final broken = cardLayout(children: [
      {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTUREMISSING000000000', 'alt': 't_title'},
    ]);
    kit.source.places['home_top'] =
        several([requestOf('iam_good'), requestOf('iam_broken', layout: broken), requestOf('iam_other')]);
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    expect(kit.heard.of('shown'), ['shown iam_good #1', 'shown iam_other #1']);
    expect(reasonsFor(kit, 'iam_broken'), ['asset_missing']);
    expectNothingEscaped(tester);
  });

  messageTest('a countdown that leaves at its end is gone at that moment, with its gap, as the same showing',
      (tester, kit) async {
    final end = MsgClock.wallMs() + 5000;
    final layout = cardLayout(children: [
      {'id': 'title', 'type': 'heading', 'text': 't_title'},
      {'id': 'left', 'type': 'countdown', 'to': iso(end)},
    ]);
    kit.source.places['home_top'] = one(requestOf('iam_count', layout: layout));
    await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), SizedBox(height: 400)]));
    await kit.settle();
    final before = tester.getSize(find.byType(MessageSurface)).height;
    expect(kit.heard.of('shown'), ['shown iam_count #1']);
    // Past its end (a whole second, as the date is written in seconds)
    await kit.settle(const Duration(seconds: 7));
    final after = tester.getSize(find.byType(MessageSurface)).height;
    expect(after, lessThan(before - 10), reason: 'its box and its gap are gone');
    expect(kit.heard.of('shown'), hasLength(1));
    expect(kit.heard.of('hidden'), isEmpty);
    expect(kit.heard.of('redrawn'), ['redrawn iam_count #1']);
    // Nothing waits for another change
    await kit.settle(const Duration(seconds: 30));
    expect(kit.heard.of('redrawn'), hasLength(1));
    expectNothingEscaped(tester);
  });

  messageTest('a pop-up with such a countdown is drawn again at that moment, and stays up', (tester, kit) async {
    final end = MsgClock.wallMs() + 5000;
    final layout = cardLayout(children: [
      {'id': 'title', 'type': 'heading', 'text': 't_title'},
      {'id': 'left', 'type': 'countdown', 'to': iso(end)},
    ]);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    kit.runtime.overlay.show(OverlayRequest(requestOf('iam_pop', format: 'dialog', layout: layout)));
    await kit.settle();
    final before = tester.getSize(find.byType(MessageSurface)).height;
    await kit.settle(const Duration(seconds: 7));
    expect(kit.runtime.overlay.up, isNotNull);
    expect(tester.getSize(find.byType(MessageSurface)).height, lessThan(before - 10));
    expect(kit.heard.of('redrawn'), ['redrawn iam_pop #1']);
    kit.runtime.overlay.dismiss('close');
    await kit.settle(const Duration(milliseconds: 600));
  });

  test('the carousel settings a rotating place uses are the shared ones', () {
    const rotation = CarouselSettings(false, true, 5, true, 0, true);
    expect(rotation.intervalSeconds, 5);
    expect(CarouselSettings.indicators[rotation.indicator], 'pill');
    expect(const PlaceContent([], rotation: rotation).rotation, same(rotation));
  });
}
