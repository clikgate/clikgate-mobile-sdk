import 'package:clikgate_engage/src/safety/clock.dart';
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

  test('every reason has a code of lowercase letters, digits and _ of at most 40 characters, each once', () {
    final codes = <String>{};
    for (final reason in SkipReason.values) {
      expect(RegExp(r'^[a-z][a-z0-9_]{1,39}$').hasMatch(reason.code), isTrue, reason: reason.code);
      expect(codes.add(reason.code), isTrue, reason: reason.code);
    }
    // The list every platform shares
    expect(codes.length, 30);
    expect(codes, containsAll(<String>['signature_invalid', 'circuit_open', 'previous_crash', 'prepare_timeout']));
  });
}
