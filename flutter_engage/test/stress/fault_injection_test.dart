import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/carousel/carousel.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/picture.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

/// One whole life of messages, through every guarded step: a card with a picture in a place (read, checked,
/// planned, decoded, drawn, tapped), a carousel (swiped), a bottom sheet (shown, drawn again, closed by Back),
/// the app going to the background and coming back, and a picture taken for a preview.
Future<void> life(WidgetTester tester, Kit kit) async {
  await kit.runtime.gate.pairing();
  await kit.runtime.gate.paired();
  final assets = await storedPicture(kit);
  // Reading a layout is a guarded step of its own, as it is where manifests are read
  RenderRequest? read(RenderRequest Function() make) => Guard.run<RenderRequest?>(GuardSite.parse, null, null, make);
  final card = read(() => RenderRequest(
        ref: const MessageRef('iam_card', 1),
        message: requestOf('x', layout: cardLayout(children: [
          {'id': 'pic', 'type': 'image', 'asset_id': assets.keys.first, 'alt': 't_alt', 'style': {'width': 60, 'height': 60}},
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
        ])).message,
        texts: const {...cardTexts, 't_alt': 'A picture'},
        policy: const ActionPolicy(),
        assets: assets,
      ));
  final slides = read(() => requestOf('iam_car',
      format: 'inline_carousel', layout: carouselLayout(3, carousel: {'interval_seconds': 3}), texts: carouselTexts(3)));
  final sheet = read(() => requestOf('iam_sheet', format: 'bottom_sheet'));
  kit.source.places['card'] = card == null ? null : one(card);
  kit.source.places['car'] = slides == null ? null : one(slides);
  await tester.pumpWidget(kit.app(const [ClikgatePlace('card'), ClikgatePlace('car'), SizedBox(height: 40)]));
  await settleReal(tester, kit);

  final button = find.bySemanticsLabel('Got it');
  if (button.evaluate().isNotEmpty) await tester.tap(button.first, warnIfMissed: false);
  await kit.settle();
  final carousel = find.byType(MessageCarousel);
  if (carousel.evaluate().isNotEmpty) {
    await tester.drag(carousel, const Offset(-500, 0), warnIfMissed: false);
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    // And once by itself
    await tester.pump(const Duration(milliseconds: 3100));
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
  await tester.runAsync(() => MessagePictures.take(kit.runtime, 1));

  if (sheet != null && kit.runtime.overlay.show(OverlayRequest(sheet, allowed: () => true, onClosed: (_) {}))) {
    await kit.settle();
    kit.runtime.overlay.redraw(sheet);
    await kit.settle();
    await tester.binding.handlePopRoute();
    await kit.settle();
  }
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await tester.pump(const Duration(milliseconds: 50));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await kit.settle(const Duration(milliseconds: 1500));
}

/// The steps the hook can't break from inside: a pass of the framework is marked, not caught (what the
/// framework reports inside it is tested with the error net), and the one background call is made only when
/// the add-on doesn't start.
const _notWalked = [GuardSite.layout, GuardSite.background];

void main() {
  messageTest('the life of messages goes through every guarded step', (tester, kit) async {
    final reached = <GuardSite>{};
    Faults.hook = reached.add;
    await life(tester, kit);
    Faults.hook = null;
    expect(kit.heard.of('shown').map((e) => e.split(' ')[1]), containsAll(<String>['iam_card', 'iam_car', 'iam_sheet']));
    expect(kit.reports, isEmpty);
    for (final site in GuardSite.values) {
      if (_notWalked.contains(site)) continue;
      expect(reached, contains(site), reason: 'a guarded step the walk never reaches can\'t be shown to be safe');
    }
    expectNothingEscaped(tester);
  });

  final kinds = <String, void Function(Kit kit)>{
    'an error': (_) => throw StateError('injected'),
    'a stack that ran out': (_) => throw StackOverflowError(),
    'memory that ran out': (_) => throw OutOfMemoryError(),
    'a phone that is slow there': (kit) => kit.spin(const Duration(milliseconds: 130)),
  };
  for (final site in GuardSite.values) {
    if (_notWalked.contains(site)) continue;
    kinds.forEach((name, fault) {
      messageTest('$name in the step "${site.name}": nothing escapes, messages are gone or whole, and the next launch works',
          (tester, kit) async {
        var hits = 0;
        Faults.hook = (at) {
          if (at != site) return;
          hits++;
          fault(kit);
        };
        await life(tester, kit);
        Faults.hook = null;
        expect(hits, greaterThan(0));
        expectNothingEscaped(tester);
        // Whatever is on the screen belongs to a message that is alive; nothing is half there
        if (site != GuardSite.timer) {
          await kit.settle();
          for (final surface in tester.widgetList<MessageSurface>(find.byType(MessageSurface))) {
            expect(surface.prepared.session.alive, isTrue);
          }
          if (Safety.tripped) expect(find.byType(MessageSurface), findsNothing);
        }
        expectNothingEscaped(tester);

        // The next launch: the same life, with nothing broken
        await tester.pumpWidget(const SizedBox());
        await kit.settle(const Duration(seconds: 2));
        kit.runtime.ambient.stop();
        kit.runtime.assets?.stop();
        final next = await Kit.start(tester);
        await life(tester, next);
        expect(next.heard.of('shown').map((e) => e.split(' ')[1]), containsAll(<String>['iam_card', 'iam_car', 'iam_sheet']));
        expect(next.reports, isEmpty);
        expectNothingEscaped(tester);
        await tester.pumpWidget(const SizedBox());
        await next.settle(const Duration(seconds: 2));
      });
    });
  }
}
