import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(MsgClock.reset);

  test('a deadline passes on the clock that only moves forward, and check() then stops the work', () {
    var now = 1000;
    MsgClock.micros = () => now;
    final deadline = Deadline(const Duration(milliseconds: 5));
    expect(deadline.expired, isFalse);
    deadline.check();
    now += 4999;
    expect(deadline.expired, isFalse);
    now += 1;
    expect(deadline.expired, isTrue);
    expect(deadline.check, throwsA(isA<BudgetExceeded>()));
  });

  test('the clock stands still while the app is away, and runs on from where it stopped', () {
    var raw = 1000;
    MsgClock.raw = () => raw;
    addTearDown(MsgClock.reset);
    expect(MsgClock.micros(), 1000);
    raw = 1500;
    MsgClock.freeze();
    raw = 9000000;
    expect(MsgClock.micros(), 1500, reason: 'a step the system froze in the middle of took no time');
    MsgClock.freeze();
    raw = 9000400;
    MsgClock.thaw();
    expect(MsgClock.micros(), 1500);
    raw = 9000900;
    expect(MsgClock.micros(), 2000);
    MsgClock.thaw();
    expect(MsgClock.micros(), 2000);
  });

  testWidgets('a time limit is counted on that clock: the time an app was away is never held against the work',
      (tester) async {
    var raw = 0;
    MsgClock.reset();
    MsgClock.raw = () => tester.binding.clock.now().microsecondsSinceEpoch + raw;
    addTearDown(MsgClock.reset);
    var late = 0;
    final limit = Limit(const Duration(milliseconds: 100), () => late++);
    await tester.pump(const Duration(milliseconds: 60));
    // The app is suspended for an hour in the middle of the work
    MsgClock.freeze();
    raw += 3600 * 1000 * 1000;
    await tester.pump(const Duration(milliseconds: 500));
    expect(late, 0, reason: 'the timer came due while the app was away; the work had 60 ms of its 100');
    MsgClock.thaw();
    await tester.pump(const Duration(milliseconds: 30));
    expect(late, 0);
    await tester.pump(const Duration(milliseconds: 20));
    expect(late, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(late, 1, reason: 'once');
    // A limit that is given up never fires
    final other = Limit(const Duration(milliseconds: 100), () => late++)..cancel();
    await tester.pump(const Duration(seconds: 1));
    expect(late, 1);
    other.cancel();
    limit.cancel();
  });

  test('every reason has a code of lowercase letters, digits and _ of at most 40 characters, each once', () {
    final codes = <String>{};
    for (final reason in SkipReason.values) {
      expect(RegExp(r'^[a-z][a-z0-9_]{1,39}$').hasMatch(reason.code), isTrue, reason: reason.code);
      expect(codes.add(reason.code), isTrue, reason: reason.code);
    }
    // The list every platform shares, with the five names a layout that breaks a shared limit is refused under
    expect(codes.length, 35);
    expect(codes, containsAll(<String>['signature_invalid', 'circuit_open', 'previous_crash', 'prepare_timeout']));
    expect(codes,
        containsAll(<String>['image_size', 'text_too_long', 'too_many_lines', 'frame_too_tall', 'box_out_of_bounds']));
  });
}
