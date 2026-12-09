import 'dart:async';

/// Time in the test's hands: tasks posted for later run when [advance] gets to them, in order.
class FakeTime {
  int now = 1000;
  final List<FakeTimer> _timers = [];

  Timer post(void Function() task, int delayMs) {
    final timer = FakeTimer(this, now + delayMs, task);
    _timers.add(timer);
    return timer;
  }

  /// The timers still waiting.
  int get pending => _timers.where((timer) => timer.isActive).length;

  void advance(int ms) {
    final end = now + ms;
    while (true) {
      FakeTimer? next;
      for (final timer in _timers) {
        if (timer.isActive && timer.due <= end && (next == null || timer.due < next.due)) next = timer;
      }
      if (next == null) break;
      if (next.due > now) now = next.due;
      next.fire();
    }
    now = end;
    _timers.removeWhere((timer) => !timer.isActive);
  }

  /// The clock alone moves (the timers were held back, as when the phone was busy).
  void skip(int ms) => now += ms;
}

class FakeTimer implements Timer {
  FakeTimer(this._time, this.due, this._task);

  final FakeTime _time;
  final int due;
  final void Function() _task;
  bool _active = true;

  void fire() {
    _active = false;
    _task();
  }

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => _time.now >= due ? 1 : 0;
}
