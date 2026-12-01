import 'dart:async';

import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/safety/guard.dart';

/// A message id the server would take: `iam_` and 26 letters or digits.
String messageId(int n) => 'iam_${n.toString().padLeft(26, '0')}';

/// An accepted message with what the manifest said beside it.
Entry entry(
  String id, {
  bool overlay = false,
  Map<String, Object?> limits = const {},
  Map<String, Object?> schedule = const {},
  bool preview = false,
}) =>
    Entry(
      ref: MessageRef(id, 1, placeKey: overlay ? null : 'home_top', preview: preview),
      message: {if (schedule.isNotEmpty) 'schedule': schedule},
      parsed: ParsedMessage(overlay ? MessageFormat.dialog : MessageFormat.inlineBanner, const [],
          const Dismiss(true, false, false), false, null),
      delivery: {'limits': limits},
    );

/// A manifest with the organisation's limits and the goals this person reached.
Catalog catalog({int perDay = 1, int perWeek = 3, int perSession = 1, List<String> goals = const []}) => Catalog({
      'active': true,
      'settings': {
        'limits': {'per_day': perDay, 'per_week': perWeek, 'overlays_per_session': perSession},
      },
      'goals_done': goals,
    });

/// What a rule is asked with: [now] and, for a time zone, the offsets [zones] gives (seconds east of UTC).
RuleContext context(int now,
        {String? appVersion = '3.4.0',
        String app = 'en-NG',
        String phone = 'en-NG',
        int? Function(String zone, int atMs)? zones}) =>
    RuleContext(nowMs: now, appLanguage: app, phoneLanguage: phone, appVersion: appVersion, offsetOf: zones);

/// Lets every waiting future and microtask run.
Future<void> settle() async {
  for (var i = 0; i < 30; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// Timers the test runs by hand: each one waits until [fire] runs it.
class HandTimers {
  final List<HandTimer> armed = [];

  Timer later(void Function() task, Duration delay) {
    final timer = HandTimer(task, delay);
    armed.add(timer);
    return timer;
  }

  /// The timers still waiting.
  List<HandTimer> get active => armed.where((timer) => timer.isActive).toList();

  /// The wait of the one timer still waiting; null when none is.
  Duration? get next {
    final waiting = active;
    return waiting.isEmpty ? null : waiting.single.delay;
  }

  /// Runs the timer that is waiting, as if its time had come, and lets what it started finish.
  Future<void> fire() async {
    final timer = active.first;
    timer._active = false;
    timer.task();
    await settle();
  }
}

class HandTimer implements Timer {
  HandTimer(this.task, this.delay);

  final void Function() task;
  final Duration delay;
  bool _active = true;

  @override
  void cancel() => _active = false;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;
}
