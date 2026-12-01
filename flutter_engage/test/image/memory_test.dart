import 'package:clikgate_engage/src/image/memory.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:flutter_test/flutter_test.dart';

const int mb = 1024 * 1024;

void main() {
  var now = 0;

  setUp(() {
    Safety.reset();
    now = 1000;
    MsgClock.micros = () => now;
  });

  tearDown(() {
    Safety.reset();
    MsgClock.reset();
  });

  test('32 MB for all messages and 16 MB for one; 12 and 8 on a phone with little memory', () {
    final memory = ImageMemory();
    expect(memory.totalLimit, 32 * mb);
    expect(memory.messageLimit, 16 * mb);
    final small = ImageMemory(lowMemory: true);
    expect(small.totalLimit, 12 * mb);
    expect(small.messageLimit, 8 * mb);
  });

  test('a picture is held once, counted once, and given back when its last user lets go', () {
    final memory = ImageMemory();
    final picture = Object();
    var dropped = 0;
    expect(memory.acquire('a:10x10'), isNull);
    expect(memory.put('a:10x10', picture, 400, () => dropped++), isTrue);
    expect(memory.used, 400);
    expect(memory.count, 1);
    expect(memory.bytesOf('a:10x10'), 400);
    expect(memory.bytesOf('other'), 0);
    // A second and a third user share it
    expect(memory.acquire('a:10x10'), same(picture));
    expect(memory.acquire('a:10x10'), same(picture));
    expect(memory.used, 400);
    memory.release('a:10x10');
    memory.release('a:10x10');
    expect(dropped, 0);
    expect(memory.count, 1);
    memory.release('a:10x10');
    expect(dropped, 1);
    expect(memory.used, 0);
    expect(memory.count, 0);
    // Letting go of what isn't held changes nothing
    memory.release('a:10x10');
    memory.release('never');
    expect(dropped, 1);
    expect(memory.used, 0);
  });

  test('another copy under a name that is taken is not taken in', () {
    final memory = ImageMemory();
    final first = Object();
    expect(memory.put('k', first, 100, () {}), isTrue);
    expect(memory.put('k', Object(), 100, () => fail('the second copy is the caller\'s to give back')), isFalse);
    expect(memory.used, 100);
    expect(memory.acquire('k'), same(first));
  });

  test('what doesn\'t fit under the limit for all messages is not taken in', () {
    final memory = ImageMemory();
    expect(memory.fits(32 * mb), isTrue);
    expect(memory.fits(32 * mb + 1), isFalse);
    expect(memory.put('a', Object(), 20 * mb, () {}), isTrue);
    expect(memory.fits(12 * mb), isTrue);
    expect(memory.fits(12 * mb + 1), isFalse);
    expect(memory.put('b', Object(), 12 * mb + 1, () => fail('not taken in')), isFalse);
    expect(memory.put('b', Object(), 12 * mb, () {}), isTrue);
    expect(memory.used, 32 * mb);
    memory.release('a');
    expect(memory.fits(20 * mb), isTrue);
  });

  test('when the phone says memory is short, everything is given back and new pictures are smaller for a minute', () {
    final memory = ImageMemory();
    final dropped = <String>[];
    expect(memory.put('a', Object(), 5 * mb, () => dropped.add('a')), isTrue);
    expect(memory.put('b', Object(), 7 * mb, () => dropped.add('b')), isTrue);
    memory.acquire('a');
    expect(memory.tight, isFalse);
    memory.pressure();
    expect(dropped, ['a', 'b']);
    expect(memory.used, 0);
    expect(memory.count, 0);
    expect(memory.acquire('a'), isNull);
    // Whoever still held one lets go later: nothing is given back twice
    memory.release('a');
    memory.release('a');
    memory.release('b');
    expect(dropped, ['a', 'b']);
    expect(memory.used, 0);
    expect(memory.tight, isTrue);
    now += 59 * 1000 * 1000;
    expect(memory.tight, isTrue);
    now += 1000 * 1000;
    expect(memory.tight, isFalse);
  });

  test('the memory hears the phone\'s warning through the guard, after the messages have come down', () async {
    final memory = ImageMemory();
    final order = <String>[];
    final session = MessageSession(const MessageRef('iam_m', 1));
    expect(memory.put('a', Object(), 100, () => order.add('picture given back')), isTrue);
    session.hold(() {
      order.add('message left');
      memory.release('a');
    });
    Safety.lowMemory(report: false);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(order, ['message left', 'picture given back']);
    expect(memory.used, 0);
    expect(memory.tight, isTrue);
    expect(Safety.live, isEmpty);
  });
}
