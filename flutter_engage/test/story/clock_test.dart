import 'package:clikgate_engage/src/story/clock.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_time.dart';

/// The time of a story's part: it runs only while nothing holds it, ends once, and leaves no timer behind.
void main() {
  late FakeTime time;
  late StoryClock clock;
  var ended = 0;
  var changed = 0;

  setUp(() {
    time = FakeTime();
    ended = 0;
    changed = 0;
    clock = StoryClock(() => time.now, time.post, () => ended++, () => changed++);
  });

  test('a part stays 5 seconds unless set, and a set time is kept between 3 and 15 seconds', () {
    expect(StoryClock.duration(0), 5000);
    expect(StoryClock.duration(-4), 5000);
    expect(StoryClock.duration(1000), 3000);
    expect(StoryClock.duration(3000), 3000);
    expect(StoryClock.duration(8000), 8000);
    expect(StoryClock.duration(15000), 15000);
    expect(StoryClock.duration(60000), 15000);
  });

  test('the part ends once, when its time is up, with one timer and none after', () {
    clock.start(5000);
    expect(clock.running, isTrue);
    expect(time.pending, 1);
    time.advance(4999);
    expect(ended, 0);
    expect(clock.elapsedMs, 4999);
    time.advance(1);
    expect(ended, 1);
    expect(clock.running, isFalse);
    expect(clock.elapsedMs, 5000);
    expect(time.pending, 0);
    time.advance(60000);
    expect(ended, 1);
  });

  test('every reason holds the time by itself; it runs again only when none is left', () {
    clock.start(5000);
    time.advance(1000);
    clock.pause(Pause.hold);
    expect(clock.running, isFalse);
    expect(time.pending, 0, reason: 'no timer waits while the part stands still');
    time.advance(30000);
    expect(clock.elapsedMs, 1000);
    clock.pause(Pause.away);
    clock.resume(Pause.hold);
    expect(clock.running, isFalse);
    expect(clock.pausedFor, Pause.away);
    clock.resume(Pause.away);
    expect(clock.running, isTrue);
    time.advance(3999);
    expect(ended, 0);
    time.advance(1);
    expect(ended, 1);
  });

  test('pausing twice for one reason and resuming once runs it again; a reason that does not hold changes nothing', () {
    clock.start(3000);
    final before = changed;
    clock.resume(Pause.keyboard);
    expect(changed, before);
    clock.pause(Pause.drag);
    clock.pause(Pause.drag);
    clock.resume(Pause.drag);
    expect(clock.running, isTrue);
  });

  test('with auto off no part ends by itself and no timer exists', () {
    clock.auto = false;
    clock.start(5000);
    expect(clock.running, isFalse);
    expect(time.pending, 0);
    time.advance(60000);
    expect(ended, 0);
    expect(clock.elapsedMs, 0);
    clock.auto = true;
    expect(clock.running, isTrue);
    time.advance(5000);
    expect(ended, 1);
  });

  test('a part drawn again keeps the time that is gone', () {
    clock.start(5000);
    time.advance(2000);
    final gone = clock.elapsedMs;
    clock.pause(Pause.loading);
    clock.start(5000, gone);
    expect(clock.running, isFalse, reason: 'still being got ready');
    clock.resume(Pause.loading);
    time.advance(2999);
    expect(ended, 0);
    time.advance(1);
    expect(ended, 1);
  });

  test('a timer that wakes early waits for the rest; a clock that stood still gives the part its whole time', () {
    clock.start(5000);
    // The timer fires though the clock moved only half way (it stood still while the app was away)
    time.now -= 2500;
    time.advance(2500);
    time.advance(2499);
    expect(ended, 0);
    time.advance(2501);
    expect(ended, 1);
  });

  test('stop leaves nothing behind, whatever was going on', () {
    clock.start(5000);
    clock.pause(Pause.hold);
    clock.stop();
    expect(time.pending, 0);
    expect(clock.pausedFor, 0);
    clock.start(5000);
    clock.stop();
    expect(time.pending, 0);
    expect(clock.waiting, isFalse);
    time.advance(60000);
    expect(ended, 0);
  });

  test('time that is gone never passes the part\'s time, however late the timer is', () {
    clock.start(3000);
    time.skip(10000);
    expect(clock.elapsedMs, 3000);
    time.advance(0);
    expect(ended, 1);
  });

  test('whoever draws progress is told at every change, and nothing ticks in between', () {
    clock.start(5000);
    final after = changed;
    time.advance(4000);
    expect(changed, after);
    clock.pause(Pause.hold);
    expect(changed, after + 1);
  });
}
