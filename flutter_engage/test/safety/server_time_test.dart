import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:flutter_test/flutter_test.dart';

/// Clikgate's time: for schedules only, only when the phone is more than a minute off, and dropped when the phone
/// sleeps on a clock that stops or its date is changed.
void main() {
  var wall = 0;
  var raw = 0;

  setUp(() {
    MsgClock.reset();
    wall = DateTime.utc(2026, 12, 3).millisecondsSinceEpoch;
    raw = 0;
    MsgClock.wallMs = () => wall;
    MsgClock.raw = () => raw;
  });
  tearDown(MsgClock.reset);

  void pass(int ms, {bool asleep = false}) {
    wall += ms;
    if (!asleep) raw += ms * 1000;
  }

  test('within a minute, the phone\'s date stands', () {
    expect(MsgClock.serverTime(wall + 59000), isFalse);
    expect(MsgClock.skewMs, 0);
  });

  test('more than a minute off: schedules move, dates stay the phone\'s', () {
    expect(MsgClock.serverTime(wall + 3600000), isTrue);
    expect(MsgClock.skewMs, 3600000);
    expect(MsgClock.wallMs(), wall, reason: 'stored dates and signed windows stay on the phone\'s date');
    pass(600000);
    expect(MsgClock.skewMs, 3600000);
    expect(MsgClock.serverTime(wall + 3600000), isFalse, reason: 'the same time again doesn\'t move anything');
    // An answer from the edge's cache (up to 30 s old) or cut to whole seconds redraws nothing
    expect(MsgClock.serverTime(wall + 3600000 - 29000), isFalse);
    expect(MsgClock.skewMs, 3600000 - 29000);
    expect(MsgClock.serverTime(wall + 3600000 + 31000), isTrue);
  });

  test('dropped once the phone\'s date and the running clock move apart: a sleep, or a new date', () {
    MsgClock.serverTime(wall - 7200000);
    pass(4000, asleep: true);
    expect(MsgClock.skewMs, -7200000, reason: 'a few seconds apart is not a sleep');
    pass(8 * 3600000, asleep: true);
    expect(MsgClock.skewMs, 0);
    MsgClock.serverTime(wall + 120000);
    expect(MsgClock.skewMs, 120000);
    wall -= 86400000;
    expect(MsgClock.skewMs, 0);
  });
}
