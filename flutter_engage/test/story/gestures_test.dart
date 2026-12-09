import 'package:clikgate_engage/src/story/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_time.dart';

class _Heard implements StoryTouches {
  final List<String> events = [];

  @override
  void hold(bool down) => events.add(down ? 'hold' : 'let go');

  @override
  void tap(bool forward) => events.add(forward ? 'tap forward' : 'tap back');

  @override
  void pull(double dy) => events.add('pull ${dy.round()}');

  @override
  void pulledAway() => events.add('pulled away');

  @override
  void side(bool forward) => events.add(forward ? 'next story' : 'previous story');

  @override
  void back() => events.add('back');
}

/// What a touch on a story means, without any widget.
void main() {
  late FakeTime time;
  late _Heard heard;
  late StoryGestures gestures;

  setUp(() {
    time = FakeTime();
    heard = _Heard();
    gestures = StoryGestures(heard, time.post)
      ..width = 360
      ..height = 800;
  });

  void tapAt(double x) {
    gestures.down(1, x, 400, time.now, false);
    time.advance(60);
    gestures.up(1, x, 400, time.now);
  }

  test('a tap on the first third goes back, anywhere else forward', () {
    tapAt(60);
    tapAt(119);
    tapAt(120);
    tapAt(300);
    expect(heard.events, ['tap back', 'tap back', 'tap forward', 'tap forward']);
  });

  test('right to left the sides are mirrored', () {
    gestures.rtl = true;
    tapAt(300);
    tapAt(241);
    tapAt(239);
    tapAt(60);
    expect(heard.events, ['tap back', 'tap back', 'tap forward', 'tap forward']);
  });

  test('a finger held down holds the story; letting go is not a tap', () {
    gestures.down(1, 200, 400, time.now, false);
    time.advance(199);
    expect(heard.events, isEmpty);
    time.advance(1);
    expect(heard.events, ['hold']);
    // Moving while holding changes nothing
    gestures.move(1, 260, 480, true);
    time.advance(3000);
    gestures.up(1, 260, 480, time.now);
    expect(heard.events, ['hold', 'let go']);
    expect(time.pending, 0);
  });

  test('a touch that starts on a button is the button\'s: never a tap and never a hold', () {
    gestures.down(1, 200, 400, time.now, true);
    time.advance(1000);
    gestures.up(1, 200, 400, time.now);
    expect(heard.events, isEmpty);
    expect(time.pending, 0);
  });

  test('a touch that starts on a button can still pull the story down', () {
    gestures.down(1, 200, 400, time.now, true);
    gestures.move(1, 200, 440, true);
    gestures.move(1, 200, 700, true);
    time.advance(900);
    gestures.up(1, 200, 700, time.now);
    expect(heard.events, ['pull 40', 'pull 300', 'pulled away']);
  });

  test('pulled down a quarter of the height the story closes; less and it goes back', () {
    gestures.down(1, 200, 100, time.now, false);
    gestures.move(1, 200, 140, true);
    gestures.move(1, 200, 250, true);
    time.advance(2000);
    gestures.up(1, 200, 250, time.now);
    expect(heard.events, ['pull 40', 'pull 150', 'pull 0']);
    heard.events.clear();
    gestures.down(1, 200, 100, time.now, false);
    gestures.move(1, 200, 320, true);
    time.advance(2000);
    gestures.up(1, 200, 320, time.now);
    expect(heard.events, ['pull 220', 'pulled away']);
  });

  test('a quick flick down closes it too, and a pull never goes above where it started', () {
    gestures.down(1, 200, 100, time.now, false);
    gestures.move(1, 200, 160, true);
    gestures.move(1, 200, 60, true);
    expect(heard.events.last, 'pull 0');
    gestures.move(1, 200, 180, true);
    time.advance(50);
    gestures.up(1, 200, 180, time.now);
    expect(heard.events.last, 'pulled away');
  });

  test('on a part that is scrolled down a drag down is the part\'s, not the story\'s', () {
    gestures.down(1, 200, 100, time.now, false);
    gestures.move(1, 200, 300, false);
    time.advance(500);
    gestures.up(1, 200, 500, time.now);
    expect(heard.events, isEmpty);
  });

  test('a drag up is the part\'s own (it scrolls, if it does)', () {
    gestures.down(1, 200, 500, time.now, false);
    gestures.move(1, 200, 300, true);
    time.advance(500);
    gestures.up(1, 200, 300, time.now);
    expect(heard.events, isEmpty);
  });

  test('a swipe sideways goes to the next or the previous story; a short slow one does nothing', () {
    gestures.down(1, 300, 400, time.now, false);
    gestures.move(1, 200, 405, true);
    time.advance(600);
    gestures.up(1, 200, 405, time.now);
    gestures.down(2, 100, 400, time.now, false);
    gestures.move(2, 200, 395, true);
    time.advance(600);
    gestures.up(2, 200, 395, time.now);
    gestures.down(3, 100, 400, time.now, false);
    gestures.move(3, 140, 400, true);
    time.advance(600);
    gestures.up(3, 140, 400, time.now);
    expect(heard.events, ['next story', 'previous story']);
  });

  test('right to left a swipe to the right brings the next story', () {
    gestures.rtl = true;
    gestures.down(1, 100, 400, time.now, false);
    gestures.move(1, 220, 400, true);
    time.advance(600);
    gestures.up(1, 220, 400, time.now);
    expect(heard.events, ['next story']);
  });

  test('where the phone has no Back, a swipe in from the edge a line starts at closes the story', () {
    gestures.backEdge = 20;
    gestures.down(1, 8, 400, time.now, false);
    gestures.move(1, 120, 400, true);
    time.advance(400);
    gestures.up(1, 120, 400, time.now);
    // From anywhere else the same swipe is "the story before"
    gestures.down(2, 60, 400, time.now, false);
    gestures.move(2, 180, 400, true);
    time.advance(400);
    gestures.up(2, 180, 400, time.now);
    expect(heard.events, ['back', 'previous story']);
    heard.events.clear();
    gestures.rtl = true;
    gestures.down(3, 352, 400, time.now, false);
    gestures.move(3, 240, 400, true);
    time.advance(400);
    gestures.up(3, 240, 400, time.now);
    expect(heard.events, ['back']);
  });

  test('a second finger changes nothing', () {
    gestures.down(1, 200, 400, time.now, false);
    gestures.down(2, 50, 400, time.now, false);
    gestures.up(2, 50, 400, time.now);
    expect(heard.events, isEmpty);
    gestures.up(1, 200, 400, time.now);
    expect(heard.events, ['tap forward']);
  });

  test('a touch that is taken away is no tap: a hold lets go, a pull goes back', () {
    gestures.down(1, 200, 400, time.now, false);
    gestures.cancel(1);
    expect(heard.events, isEmpty);
    gestures.down(2, 200, 400, time.now, false);
    time.advance(300);
    gestures.cancel();
    gestures.down(3, 200, 100, time.now, false);
    gestures.move(3, 200, 200, true);
    gestures.cancel(3);
    expect(heard.events, ['hold', 'let go', 'pull 100', 'pull 0']);
    expect(time.pending, 0);
    expect(gestures.busy, isFalse);
  });
}
