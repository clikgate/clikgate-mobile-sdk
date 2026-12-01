import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';
import 'walk.dart';

void main() {
  messageTest('the life of messages goes through every guarded step', (tester, kit) async {
    final reached = <GuardSite>{};
    Faults.hook = reached.add;
    await life(tester, kit);
    Faults.hook = null;
    expect(kit.heard.of('shown').map((e) => e.split(' ')[1]), containsAll(<String>['iam_card', 'iam_car', 'iam_sheet']));
    expect(kit.reports, isEmpty);
    for (final site in GuardSite.values) {
      if (notWalked.contains(site)) continue;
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
    if (notWalked.contains(site)) continue;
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
        // Whatever is on the screen belongs to a message that is alive; nothing is half there. Also when the
        // step that broke is the timers: what takes a dead message's widgets out is never skipped
        await kit.settle();
        for (final surface in tester.widgetList<MessageSurface>(find.byType(MessageSurface))) {
          expect(surface.prepared.session.alive, isTrue);
        }
        if (Safety.tripped) expect(find.byType(MessageSurface), findsNothing);
        expect(kit.runtime.overlay.up == null || kit.runtime.overlay.up!.session.alive, isTrue);
        expect(kit.runtime.overlay.covering.value, kit.runtime.overlay.up != null);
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
