import 'dart:async';

/// Why the part of a story that is up isn't counting down. Several can hold at once; time runs when none does.
abstract final class Pause {
  /// A finger is held on the story.
  static const int hold = 1;

  /// The app is not in front: in the background, or behind a call, the notification shade or a system dialog.
  static const int away = 2;

  /// A button or a tappable block of the part was tapped.
  static const int action = 4;

  /// The part isn't up yet: it is being got ready, or drawn again for a new size, language or look.
  static const int loading = 8;

  /// The story is being pulled down.
  static const int drag = 16;
  static const int keyboard = 32;

  /// The part waits on the person: a question is being answered.
  static const int answer = 64;
}

/// The time of the part of a story that is up. One timer at most, for the moment the part ends; none while the
/// part stands still, so nothing wakes the app for a story that isn't moving. It never ends a part by itself
/// when [auto] is off.
///
/// [now] is a clock in milliseconds that only moves forward (and stands still while the app is away); [post]
/// puts a task on a later turn of the isolate after a delay and gives the timer to cancel it by.
class StoryClock {
  StoryClock(this._now, this._post, this._onEnd, this._onChange);

  final int Function() _now;
  final Timer Function(void Function() task, int delayMs) _post;

  /// The part's time ran out.
  final void Function() _onEnd;

  /// The part, how much of it is gone, or whether it runs changed.
  final void Function() _onChange;

  static const int defaultMs = 5000;
  static const int minMs = 3000;
  static const int maxMs = 15000;

  /// How long a part with [ms] set stays: 5 seconds when nothing is set, never under 3 or over 15.
  static int duration(int ms) => ms <= 0 ? defaultMs : (ms < minMs ? minMs : (ms > maxMs ? maxMs : ms));

  int _duration = 0;
  int _elapsed = 0;
  int _since = 0;
  bool _started = false;
  bool _running = false;
  bool _auto = true;
  int _paused = 0;
  Timer? _timer;

  int get durationMs => _duration;

  /// True while the part's time is running.
  bool get running => _running;

  /// The reasons ([Pause]) the time is standing still for.
  int get pausedFor => _paused;

  /// True while a timer waits for the part's end (the tests' leak checks read this).
  bool get waiting => _timer != null;

  int get elapsedMs {
    final gone = _elapsed + (_running ? (_now() - _since).clamp(0, _duration) : 0);
    return gone > _duration ? _duration : gone;
  }

  /// False: parts don't move on by themselves (animations are off on the phone, or a screen reader is in use):
  /// time stands still.
  bool get auto => _auto;
  set auto(bool value) {
    if (_auto == value) return;
    _auto = value;
    _update();
  }

  /// A part came up: it has [durationMs], of which [elapsedMs] are gone already (a part drawn again).
  void start(int durationMs, [int elapsedMs = 0]) {
    _halt();
    _duration = durationMs;
    _elapsed = elapsedMs.clamp(0, durationMs);
    _started = true;
    _update();
  }

  void pause(int reason) {
    if (_paused | reason == _paused) return;
    _paused |= reason;
    _update();
  }

  void resume(int reason) {
    if (_paused & ~reason == _paused) return;
    _paused &= ~reason;
    _update();
  }

  /// The story is over: no timer is left behind.
  void stop() {
    _halt();
    _started = false;
    _paused = 0;
  }

  void _halt() {
    if (_running) {
      _elapsed = elapsedMs;
      _running = false;
    }
    _timer?.cancel();
    _timer = null;
  }

  void _update() {
    final run = _started && _auto && _paused == 0;
    if (run && !_running) {
      _since = _now();
      _running = true;
      _wait(_duration - _elapsed);
    } else if (!run) {
      _halt();
    }
    _onChange();
  }

  void _wait(int ms) {
    _timer?.cancel();
    _timer = _post(_fire, ms < 0 ? 0 : ms);
  }

  void _fire() {
    _timer = null;
    if (!_running) return;
    final left = _duration - elapsedMs;
    // Woken early (the clock stood still for a while): wait for the rest
    if (left > 0) return _wait(left);
    _elapsed = _duration;
    _running = false;
    _started = false;
    _onEnd();
  }
}
