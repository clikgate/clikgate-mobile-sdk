import 'dart:async';

import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';

void main() {
  late TestClock clock;
  late List<String> reports;

  setUp(() {
    freshStart();
    clock = TestClock();
    reports = [];
    Safety.setReporter((ref, reason, detail) => reports.add('${ref.key}:${reason.code}${detail == null ? '' : ':$detail'}'));
  });

  const ref = MessageRef('iam_a', 2);

  group('the guard', () {
    test('whatever a guarded call throws ends the message, is reported once, and never reaches the caller', () async {
      for (final Object thrown in [
        StateError('x'),
        Exception('y'),
        ArgumentError('z'),
        const FormatException(),
        StackOverflowError(),
        'a string',
        42,
      ]) {
        Safety.reset();
        Safety.setReporter((r, reason, detail) => reports.add('${r.key}:${reason.code}'));
        reports.clear();
        final session = MessageSession(ref);
        var hidden = 0;
        session.onHide = () => hidden++;
        final result = Guard.run(GuardSite.paint, session, 'fallback', () => throw thrown);
        expect(result, 'fallback');
        expect(session.alive, isFalse, reason: 'dead at once: it paints nothing and takes no touch');
        expect(session.failure, SkipReason.renderFailed);
        expect(hidden, 0, reason: 'its widgets are not taken out inside the call that failed');
        await pumpEventQueue();
        expect(hidden, 1, reason: 'but on the next turn');
        expect(reports, ['iam_a:2:render_failed']);
        expect(Safety.live, isEmpty);
      }
    });

    test('a refusal says its own reason and detail, and is not held against the renderer', () async {
      final session = MessageSession(ref);
      Guard.call(GuardSite.parse, session, () => throw const Refused(SkipReason.unknownBlock));
      expect(session.failure, SkipReason.unknownBlock);
      for (var i = 0; i < 10; i++) {
        Guard.call(GuardSite.parse, MessageSession(MessageRef('iam_$i', 1)),
            () => throw const Refused(SkipReason.signatureInvalid, 'wrong_app'));
      }
      expect(Safety.tripped, isFalse);
      expect(reports, contains('iam_3:1:signature_invalid:wrong_app'));
    });

    test('out of time is layout_timeout; out of memory takes everything down and is reported per message', () async {
      final slow = MessageSession(ref);
      Guard.call(GuardSite.plan, slow, () => throw const BudgetExceeded());
      expect(slow.failure, SkipReason.layoutTimeout);

      final other = MessageSession(const MessageRef('iam_other', 1));
      final hungry = MessageSession(const MessageRef('iam_hungry', 1));
      var givenBack = 0;
      Safety.onMemoryPressure = () => givenBack++;
      Guard.call(GuardSite.decode, hungry, () => throw OutOfMemoryError());
      expect(hungry.failure, SkipReason.outOfMemory);
      expect(other.failure, SkipReason.memoryLow);
      await pumpEventQueue();
      expect(givenBack, 1);
      // Both may be tried again a little later, not only in the next launch
      expect(Safety.mayShow(other.ref), isFalse);
      clock.advance(const Duration(minutes: 6));
      expect(Safety.mayShow(other.ref), isTrue);
      expect(Safety.mayShow(hungry.ref), isTrue);
    });

    test('a call that holds the screen for 100 ms takes its message down as render_timeout', () async {
      final session = MessageSession(ref);
      Guard.call(GuardSite.paint, session, () => clock.advance(const Duration(milliseconds: 99)));
      expect(session.alive, isTrue);
      Guard.call(GuardSite.paint, session, () => clock.advance(const Duration(milliseconds: 101)));
      expect(session.failure, SkipReason.renderTimeout);
      expect(MainBudget.worstMicros, 101000);
      expect(MainBudget.worstSite, GuardSite.paint);
      expect(MainBudget.totalMicros, 200000);
    });

    test('nested calls are timed once, for the outermost one', () {
      final session = MessageSession(ref);
      Guard.call(GuardSite.layout, session, () {
        Guard.call(GuardSite.paint, session, () => clock.advance(const Duration(milliseconds: 60)));
        Guard.call(GuardSite.paint, session, () => clock.advance(const Duration(milliseconds: 60)));
      });
      expect(session.failure, SkipReason.renderTimeout);
      expect(MainBudget.totalMicros, 120000);
    });

    test('what a tap sets off is the app\'s own time and the app\'s own errors', () async {
      final session = MessageSession(ref);
      Guard.call(GuardSite.touch, session, () {
        Guard.call(GuardSite.action, session, () => clock.advance(const Duration(milliseconds: 400)));
      });
      expect(session.alive, isTrue, reason: 'a slow handler of the app\'s does not take the message down');
      for (var i = 0; i < 5; i++) {
        Guard.call(GuardSite.action, null, () => throw StateError('the app\'s handler'));
      }
      expect(Safety.tripped, isFalse, reason: 'and its errors do not count toward the breaker');
    });

    test('a picture asked for by a tester is not held to the frame limit', () {
      final session = MessageSession(ref);
      Guard.call(GuardSite.paint, session, () {
        Guard.untimed();
        clock.advance(const Duration(milliseconds: 300));
      });
      expect(session.alive, isTrue);
    });

    test('nothing is timed as a frame where no frame waits', () {
      MainBudget.enforce = false;
      final session = MessageSession(ref);
      Guard.call(GuardSite.background, session, () => clock.advance(const Duration(seconds: 2)));
      expect(session.alive, isTrue);
    });

    test('work that waits: an error in any step, also one nobody awaits, ends the message and not the zone above', () async {
      final above = <Object>[];
      await runZonedGuarded(() async {
        final session = MessageSession(ref);
        final result = await Guard.async<int>(GuardSite.asset, session, () async {
          await Future<void>.delayed(Duration.zero);
          // Nobody awaits this one
          Future<void>.delayed(Duration.zero, () => throw StateError('stray'));
          await Future<void>.delayed(const Duration(milliseconds: 1));
          return 1;
        });
        await Future<void>.delayed(const Duration(milliseconds: 5));
        expect(result == null || result == 1, isTrue);
        expect(session.alive, isFalse);
        expect(session.failure, SkipReason.assetMissing);

        final second = MessageSession(const MessageRef('iam_b', 1));
        expect(await Guard.async<int>(GuardSite.decode, second, () async => throw const Refused(SkipReason.memoryLow)), isNull);
        expect(second.failure, SkipReason.memoryLow);
      }, (error, _) => above.add(error));
      expect(above, isEmpty, reason: 'the app\'s own error handlers never hear of it');
    });

    test('a pass of the framework is marked, not caught: a fault it reports inside ends the message afterwards', () async {
      final session = MessageSession(ref);
      expect(Guard.inside, isFalse);
      final value = Guard.scoped(GuardSite.layout, session, () {
        expect(Guard.inside, isTrue);
        Guard.frameworkFault();
        return 7;
      });
      expect(value, 7);
      expect(Guard.inside, isFalse);
      expect(session.failure, SkipReason.renderFailed);
      // What the pass itself throws goes on (the framework's own pass must not be left half done by us)
      expect(() => Guard.scoped<void>(GuardSite.paint, null, () => throw StateError('framework')), throwsStateError);
      expect(Guard.inside, isFalse);
      // A slow pass is the message's time
      final slow = MessageSession(const MessageRef('iam_slow', 1));
      Guard.scoped(GuardSite.paint, slow, () => clock.advance(const Duration(milliseconds: 130)));
      expect(slow.failure, SkipReason.renderTimeout);
    });

    test('the fault hook can break any guarded step, and a marked step inside one', () {
      final sites = <GuardSite>[];
      Faults.hook = (site) {
        sites.add(site);
        if (site == GuardSite.measure) throw StateError('injected');
      };
      final session = MessageSession(ref);
      Guard.call(GuardSite.plan, session, () => Faults.at(GuardSite.measure));
      expect(sites, [GuardSite.plan, GuardSite.measure]);
      expect(session.failure, SkipReason.layoutFailed);
    });
  });

  group('after a failure', () {
    test('a failed version stays off the screen for the launch; another version may show', () {
      Guard.call(GuardSite.paint, MessageSession(ref), () => throw StateError('x'));
      expect(Safety.mayShow(ref), isFalse);
      clock.advance(const Duration(hours: 5));
      expect(Safety.mayShow(ref), isFalse);
      expect(Safety.mayShow(const MessageRef('iam_a', 3)), isTrue);
    });

    test('what passes by itself is tried again after five minutes', () {
      for (final reason in [SkipReason.memoryLow, SkipReason.prepareTimeout, SkipReason.assetMissing]) {
        final r = MessageRef('iam_${reason.name}', 1);
        MessageSession(r).fail(reason, expected: true);
        expect(Safety.mayShow(r), isFalse);
        clock.advance(const Duration(minutes: 5, seconds: 1));
        expect(Safety.mayShow(r), isTrue);
      }
    });

    test('a draft being previewed that was refused may be put right under the same version', () {
      const draft = MessageRef('iam_draft', 1, preview: true);
      MessageSession(draft).fail(SkipReason.invalidLayout, expected: true);
      expect(Safety.mayShow(draft), isTrue);
      // One that breaks the renderer is still kept away
      MessageSession(draft).fail(SkipReason.renderFailed);
      expect(Safety.mayShow(draft), isFalse);
    });

    test('three unexpected failures within ten minutes open the breaker: everything comes down, on the next turn', () async {
      var tripped = 0;
      Safety.onTripped = () => tripped++;
      final bystander = MessageSession(const MessageRef('iam_fine', 1));
      for (var i = 0; i < 2; i++) {
        MessageSession(MessageRef('iam_$i', 1)).fail(SkipReason.renderFailed);
      }
      clock.advance(const Duration(minutes: 11));
      MessageSession(const MessageRef('iam_2', 1)).fail(SkipReason.renderFailed);
      expect(Safety.tripped, isFalse, reason: 'the first two are more than ten minutes old');
      MessageSession(const MessageRef('iam_3', 1)).fail(SkipReason.renderFailed);
      MessageSession(const MessageRef('iam_4', 1)).fail(SkipReason.renderFailed);
      expect(Safety.tripped, isTrue);
      expect(bystander.alive, isTrue, reason: 'not inside the call that failed');
      await pumpEventQueue();
      expect(bystander.alive, isFalse);
      expect(tripped, 1);
      expect(Safety.mayShow(const MessageRef('iam_new', 1)), isFalse);
    });

    test('each message, version, reason and detail is reported once, at most forty reports a launch', () {
      for (var i = 0; i < 3; i++) {
        Safety.note(ref, SkipReason.signatureInvalid, 'expired');
        Safety.note(ref, SkipReason.signatureInvalid, 'wrong_app');
      }
      expect(reports, ['iam_a:2:signature_invalid:expired', 'iam_a:2:signature_invalid:wrong_app']);
      for (var i = 0; i < 60; i++) {
        Safety.note(MessageRef('iam_n$i', 1), SkipReason.assetStoreFull);
      }
      expect(reports.length, Safety.maxReports);
    });

    test('reports wait for a listener and are then delivered; a listener that throws loses only its report', () {
      Safety.setReporter(null);
      Safety.note(ref, SkipReason.assetStoreFull);
      final late = <String>[];
      Safety.setReporter((r, reason, detail) => late.add(reason.code));
      expect(late, ['asset_store_full']);
      Safety.setReporter((r, reason, detail) => throw StateError('listener'));
      Safety.note(const MessageRef('iam_z', 1), SkipReason.assetStoreFull);
    });

    test('low memory in the background takes messages down without a report; in front it is said', () async {
      final quiet = MessageSession(const MessageRef('iam_bg', 1));
      Safety.lowMemory(report: false);
      expect(quiet.alive, isFalse);
      expect(quiet.failure, isNull);
      expect(reports, isEmpty);
      expect(Safety.mayShow(quiet.ref), isTrue);
      final seen = MessageSession(const MessageRef('iam_fg', 1));
      Safety.lowMemory(report: true);
      expect(seen.failure, SkipReason.memoryLow);
      expect(reports, ['iam_fg:1:memory_low']);
      await pumpEventQueue();
    });
  });

  group('a session', () {
    test('gives back what it holds when it ends, once; what is handed to an ended session goes back at once', () {
      final session = MessageSession(ref);
      var released = 0;
      session.hold(() => released++);
      session.hold(() => throw StateError('a release that fails'));
      session.hold(() => released++);
      session.close();
      session.close();
      expect(released, 2);
      expect(session.hold(() => released++), isFalse);
      expect(released, 3);
      expect(Safety.live, isEmpty);
    });

    test('ends once: a failure after a close changes nothing', () async {
      final session = MessageSession(ref);
      session.close();
      session.fail(SkipReason.renderFailed);
      expect(session.failed, isFalse);
      expect(reports, isEmpty);
    });
  });
}
