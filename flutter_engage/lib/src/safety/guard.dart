import 'dart:async';

import 'clock.dart';
import 'log.dart';
import 'reasons.dart';

/// The message (and version) a piece of work belongs to. Internal ids only.
class MessageRef {
  const MessageRef(this.messageId, this.version, {this.variant, this.placeKey, this.preview = false});

  final String messageId;
  final int version;
  final String? variant;
  final String? placeKey;

  /// A draft shown on a paired preview phone: never counted, and a refusal doesn't keep it away (it may be put
  /// right under the same version).
  final bool preview;

  String get key => '$messageId:$version';
}

/// A guarded call on the screen's isolate that held it too long.
class SlowCall implements Exception {
  const SlowCall();
}

/// The framework caught and reported an error inside a message's own part of the tree.
class FrameworkFault implements Exception {
  const FrameworkFault();
}

/// Where `inapp_render_skipped` goes: the message, the reason, and for a signature that didn't hold the check
/// that failed (never anything personal).
typedef SkipReporter = void Function(MessageRef ref, SkipReason reason, String? detail);

/// One showing of one message: from the moment it is picked until it leaves the screen. Everything that works
/// for the message carries its session; work that finishes after the session ended is dropped ([alive] is
/// false), so nothing is ever drawn into a screen that is gone.
///
/// It ends once, by [close] (it left the screen normally) or by [fail] (something went wrong: it is hidden and
/// reported). Both take its widgets down and give back what it holds.
///
/// A failure is found in the middle of something: a build, a layout or a paint of the frame, a touch on its way
/// down. The framework is walking its tree at that moment, and a tree changed there breaks the walk. So a
/// session that fails is dead at once (it paints nothing and takes no touch), but its widgets are taken out on
/// the isolate's next turn, never inside the call that failed.
class MessageSession {
  MessageSession(this.ref) {
    Safety._sessions.add(this);
  }

  final MessageRef ref;
  int _state = 0;
  final List<void Function()> _held = [];

  /// Takes the message's widgets down. Called at most once. Set by whoever shows the message; it must be safe
  /// to call at any moment (it puts off what can't be done inside a frame).
  void Function()? onHide;

  /// Why the session failed, from the moment it did; null while it is alive and after [close].
  SkipReason? failure;

  bool get alive => _state == 0;
  bool get failed => _state == 2;

  /// Hands [release] to the session: it is called when the message leaves. If the session already ended, it is
  /// called at once (false).
  bool hold(void Function() release) {
    if (alive) {
      _held.add(release);
      return true;
    }
    _quietly(release);
    return false;
  }

  /// The message left the screen (dismissed, replaced, its place disposed).
  void close() {
    if (_state != 0) return;
    _state = 1;
    _teardown();
  }

  /// Something went wrong: hide the message and report `inapp_render_skipped`. [expected] failures are refusals
  /// (content this package won't draw, a phone too busy); the others also count toward the circuit breaker.
  void fail(SkipReason reason, {bool expected = false, String? detail}) {
    if (_state != 0) return;
    _state = 2;
    failure = reason;
    Safety.onFailure(ref, reason, expected, detail);
    // On the next turn: whatever pass over the tree found the failure has finished by then
    Guard.always(_teardown);
  }

  void _teardown() {
    final hide = onHide;
    onHide = null;
    if (hide != null) _quietly(hide);
    final items = List<void Function()>.of(_held);
    _held.clear();
    items.forEach(_quietly);
    Safety._sessions.remove(this);
  }

  static void _quietly(void Function() call) {
    try {
      call();
    } catch (_) {
      // Giving something back must never become a failure of its own
    }
  }
}

/// The guard. Every call into the layout engine, an image, an action, a painter or a callback the framework
/// makes runs inside [run] (or, for work that waits, [async]), so whatever goes wrong ends the message instead
/// of reaching the app: the message is hidden, `inapp_render_skipped` is reported with a reason, and the caller
/// gets its fallback value. Nothing here ever throws.
abstract final class Guard {
  /// Nesting of [run] calls, so time is counted once.
  static int _depth = 0;
  static int _start = 0;

  /// A tap was carried out somewhere inside the outermost call that is running, or [untimed] was called there.
  static bool _acting = false;

  /// True while a guarded call is running.
  static bool get inside => _depth > 0;

  /// How many passes of the framework over a message's own part of the tree are running (a build, a layout, a
  /// paint, a hit test).
  static int _passes = 0;

  /// True inside such a pass: an error the framework reports by itself at that moment (it catches what a
  /// child's layout or paint throws) belongs to message code. Not true while the app's own code runs inside
  /// another kind of guarded call (a tap's action, a callback): what the framework reports then is the app's,
  /// and goes to the app's handlers.
  static bool get inPass => _passes > 0;

  /// Runs [block]. Anything it throws ends [session] (or counts as a failure with no message) and [fallback] is
  /// returned. Also times the outermost call: one that holds the isolate for [MainBudget.hardMicros] or more
  /// takes its message down, so it can't block a frame again. The one exception is a call that carried out a
  /// tap ([GuardSite.action]): what a tap sets off is the app's own code.
  @pragma('vm:never-inline')
  static T run<T>(GuardSite site, MessageSession? session, T fallback, T Function() block) {
    final outer = _depth++ == 0;
    if (outer) _start = MsgClock.micros();
    final pass = site == GuardSite.build || site == GuardSite.paint;
    if (pass) _passes++;
    try {
      Faults.at(site);
      final result = block();
      _leave(site, session, outer);
      return result;
    } catch (error) {
      _depth--;
      if (outer) _acting = false;
      failed(site, session, error);
      return fallback;
    } finally {
      if (pass) _passes--;
    }
  }

  /// [run] for calls with no result. False when the call failed.
  @pragma('vm:never-inline')
  static bool call(GuardSite site, MessageSession? session, void Function() block) => run(site, session, false, () {
        block();
        return true;
      });

  static void _leave(GuardSite site, MessageSession? session, bool outer) {
    _depth--;
    if (site == GuardSite.action) _acting = true;
    if (!outer) return;
    final tap = _acting;
    _acting = false;
    final micros = MsgClock.micros() - _start;
    MainBudget.record(site, micros);
    if (!tap && MainBudget.enforce && micros >= MainBudget.hardMicros) failed(site, session, const SlowCall());
  }

  /// A pass of the framework over a message's own part of the tree (its build, layout, paint or hit test), which
  /// [body] hands on to the framework. Nothing is caught here: the framework catches what a child's layout or
  /// paint throws by itself and only reports it, and catching in the middle of its pass would leave its tree
  /// half done. Instead the pass is marked as the message's own, so that such a report is known to be about this
  /// message (see [frameworkFault]) and is kept from the app's error handlers; the pass is timed like any other
  /// guarded call, and when it is over a message that had a fault in it, or that held the frame too long, comes
  /// down on the next turn.
  static T scoped<T>(GuardSite site, MessageSession? session, T Function() body) {
    final outer = _depth++ == 0;
    if (outer) _start = MsgClock.micros();
    final before = _fault;
    _fault = false;
    _passes++;
    try {
      return body();
    } finally {
      _passes--;
      final fault = _fault;
      _fault = before;
      if (fault) {
        _depth--;
        if (outer) _acting = false;
        failed(site, session, const FrameworkFault());
      } else {
        _leave(site, session, outer);
      }
    }
  }

  /// The framework reported an error of its own while a guarded call was running: it is message code's.
  static void frameworkFault() => _fault = true;
  static bool _fault = false;

  /// Inside a guarded call: what it does was asked for by a person testing the app (a picture of a message for
  /// the dashboard), so the time it takes is not held against a message. It is still timed and counted.
  static void untimed() {
    if (_depth > 0) _acting = true;
  }

  /// Work that waits (a download, a file, another isolate): [body] runs in a zone of its own, so an error in
  /// any of its steps, also one nobody awaits, ends [session] instead of reaching the app's error handlers.
  /// Completes with null when it failed.
  @pragma('vm:never-inline')
  static Future<T?> async<T>(GuardSite site, MessageSession? session, Future<T> Function() body) {
    final done = Completer<T?>();
    runZonedGuarded(() {
      Faults.at(site);
      body().then((value) {
        if (!done.isCompleted) done.complete(value);
      });
    }, (error, _) {
      failed(site, session, error);
      if (!done.isCompleted) done.complete(null);
    });
    return done.future;
  }

  /// The app's own function, asked for something a message can do without ([body] calls it): it runs in a zone
  /// of its own, and whatever it throws, in any of its steps, gives null and goes no further. Nothing of it is
  /// logged or counted (what it threw may hold what the app keeps to itself), and it is never held against a
  /// message. Completes once, with what [body] gave or with null.
  @pragma('vm:never-inline')
  static Future<T?> quiet<T>(FutureOr<T> Function() body) {
    final done = Completer<T?>();
    void give(T? value) {
      if (!done.isCompleted) done.complete(value);
    }

    runZonedGuarded(() {
      Future<T>.sync(body).then(give, onError: (Object _) => give(null));
    }, (_, __) => give(null));
    return done.future;
  }

  /// Runs [task] on a later turn of the isolate (after [delay]), guarded. For anything that must not happen
  /// inside the call that asked for it: taking widgets out, telling listeners.
  @pragma('vm:never-inline')
  static Timer later(void Function() task, [Duration delay = Duration.zero, MessageSession? session]) =>
      Timer(delay, () => call(GuardSite.timer, session, task));

  /// A timer for what must happen whatever else goes wrong: taking a dead message's widgets out, closing a
  /// pop-up that is leaving, giving memory back. [task] runs as it is and is never skipped.
  @pragma('vm:never-inline')
  static Timer always(void Function() task, [Duration delay = Duration.zero]) => Timer(delay, () => release(task));

  /// Runs [body], which gives things back (listeners, timers, held messages) or takes widgets out. It is never
  /// skipped and never fails: whatever goes wrong inside it is counted and goes no further, and nothing it does
  /// is ever asked for again because of that.
  @pragma('vm:never-inline')
  static void release(void Function() body) {
    try {
      body();
    } catch (error) {
      try {
        MsgLog.failure(GuardSite.state.name, SkipReason.internalError.code, error);
        Safety.onFailure(null, SkipReason.internalError, false, null);
      } catch (_) {
        // Nothing more to do
      }
    }
  }

  /// Ends [session] (or counts a failure with no message) for [error]. Never throws.
  static void failed(GuardSite site, MessageSession? session, Object error) {
    try {
      var reason = site.reason;
      String? detail;
      var expected = site == GuardSite.action;
      if (error is Refused) {
        reason = error.reason;
        detail = error.detail;
        expected = true;
      } else if (error is BudgetExceeded) {
        reason = SkipReason.layoutTimeout;
      } else if (error is SlowCall) {
        reason = SkipReason.renderTimeout;
      } else if (error is OutOfMemoryError) {
        reason = SkipReason.outOfMemory;
      }
      MsgLog.failure(site.name, reason.code, error);
      if (session != null) {
        session.fail(reason, expected: expected, detail: detail);
      } else {
        Safety.onFailure(null, reason, expected, null);
      }
      // After the message that ran out of memory has its own report: everything else comes down too
      if (error is OutOfMemoryError) Safety.lowMemory(report: true);
    } catch (_) {
      // Reporting a failure must never become one
    }
  }
}

/// A time limit counted on the add-on's own clock, which stands still while the app is away: [late] is called
/// once [limit] has passed on that clock and not before. A timer by itself runs on while the app is suspended
/// and would fire the moment the app comes back, for work that never had its time.
class Limit {
  Limit(Duration limit, this._late) : _deadline = Deadline(limit) {
    _wait(limit);
  }

  final void Function() _late;
  final Deadline _deadline;
  Timer? _timer;

  void _wait(Duration time) {
    _timer = Guard.always(() {
      final left = _deadline.left;
      if (left > 0) return _wait(Duration(microseconds: left + 1000));
      _late();
    }, time);
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}

/// What the guard does after a failure, for the whole package:
/// - reports each (message, version, reason, detail) once per launch, and at most [maxReports] in a launch;
/// - keeps a failed message version off the screen for the rest of the launch (for [pauseMs] when it only ran
///   short of memory or time, or one of its images was gone; not at all for a previewed draft that was refused);
/// - opens the circuit breaker after [breakerFailures] unexpected failures within [breakerWindowMs]: nothing
///   more is drawn until the next launch;
/// - on a low-memory signal, takes everything down and gives all image memory back.
abstract final class Safety {
  static const int breakerFailures = 3;
  static const int breakerWindowMs = 10 * 60 * 1000;
  static const int maxReports = 40;
  static const int _maxWaiting = 50;
  static const int _thisLaunch = -1;

  /// How long a message that came down for lack of memory or time stays off the screen.
  static const int pauseMs = 5 * 60 * 1000;

  static final Set<String> _reported = {};

  /// Message versions kept off the screen, and until when ([_thisLaunch]: until the next launch).
  static final Map<String, int> _blocked = {};
  static final List<(MessageRef, SkipReason, String?)> _waiting = [];
  static final List<int> _failures = [];
  static final Set<MessageSession> _sessions = {};
  static SkipReporter? _reporter;

  /// True once the circuit breaker opened: nothing more is drawn in this launch.
  static bool tripped = false;

  /// Gives image memory back (set by the image memory).
  static void Function()? onMemoryPressure;

  /// Told when the breaker opens (set by the gate).
  static void Function()? onTripped;

  /// Sends waiting reports to [sink] and every later one as it happens.
  static void setReporter(SkipReporter? sink) {
    _reporter = sink;
    if (sink == null) return;
    final pending = List.of(_waiting);
    _waiting.clear();
    for (final (ref, reason, detail) in pending) {
      _deliver(sink, ref, reason, detail);
    }
  }

  /// False for a message version that failed in this launch, and for everything once the breaker opened.
  static bool mayShow(MessageRef ref) {
    if (tripped) return false;
    final until = _blocked[ref.key];
    if (until == null) return true;
    if (until == _thisLaunch) return false;
    if (MsgClock.micros() < until) return false;
    _blocked.remove(ref.key);
    return true;
  }

  /// Keeps [ref] off the screen for the rest of the launch and reports [reason] (once).
  static void refuse(MessageRef ref, SkipReason reason) => onFailure(ref, reason, true, null);

  static void onFailure(MessageRef? ref, SkipReason reason, bool expected, String? detail) {
    if (ref != null) {
      // What passes by itself: memory, a busy phone, an image that has to be fetched again
      final passing = reason == SkipReason.memoryLow ||
          reason == SkipReason.outOfMemory ||
          reason == SkipReason.prepareTimeout ||
          reason == SkipReason.assetMissing;
      // A draft being previewed keeps its version while it is worked on: a refusal doesn't keep it away. Nor
      // does a button this app can't open yet (an action it registers later), or a block it draws once its
      // add-on is put in: the message is looked at again
      final later = reason == SkipReason.actionUnavailable || reason == SkipReason.blockNotDrawn;
      if (!(ref.preview && expected) && !later && _blocked[ref.key] != _thisLaunch) {
        _blocked[ref.key] = passing ? MsgClock.micros() + pauseMs * 1000 : _thisLaunch;
      }
      _report(ref, reason, detail);
    }
    if (expected || tripped) return;
    final now = MsgClock.micros();
    _failures.add(now);
    _failures.removeWhere((at) => now - at > breakerWindowMs * 1000);
    if (_failures.length < breakerFailures) return;
    tripped = true;
    MsgLog.w('in-app messages paused until the next launch (repeated errors)');
    // Not here: this runs inside the call that failed, which may be in the middle of a frame
    Guard.always(() {
      hideAll();
      final told = onTripped;
      if (told != null) Guard.call(GuardSite.callback, null, told);
    });
  }

  /// Reports [reason] for [ref] (once) without keeping the message off the screen and without counting a
  /// failure: a signature that didn't hold, or a message that only has to wait.
  static void note(MessageRef ref, SkipReason reason, [String? detail]) => _report(ref, reason, detail);

  static void _report(MessageRef ref, SkipReason reason, String? detail) {
    final key = '${ref.key}:${reason.code}:${detail ?? ''}';
    if (_reported.length >= maxReports || !_reported.add(key)) return;
    final sink = _reporter;
    if (sink != null) {
      _deliver(sink, ref, reason, detail);
    } else {
      if (_waiting.length >= _maxWaiting) _waiting.removeAt(0);
      _waiting.add((ref, reason, detail));
    }
  }

  static void _deliver(SkipReporter sink, MessageRef ref, SkipReason reason, String? detail) {
    try {
      sink(ref, reason, detail);
    } catch (_) {
      // The report is the listener's to lose
    }
  }

  /// Sessions still showing or being prepared. The leak checks in the tests read this.
  static List<MessageSession> get live => _sessions.where((s) => s.alive).toList();

  /// Takes every message down without reporting (an off switch, the breaker, the app's memory running out
  /// while it is in the background).
  static void hideAll() {
    for (final session in live) {
      session.close();
    }
  }

  /// Memory is critically low: every message comes down and the image memory is given back. [report] true while
  /// the app is in front (the person loses a message: it is reported and kept away for [pauseMs]); false in the
  /// background, where nothing was on show and nothing failed.
  static void lowMemory({required bool report}) {
    for (final session in live) {
      if (report) {
        session.fail(SkipReason.memoryLow, expected: true);
      } else {
        session.close();
      }
    }
    // After the widgets are out (those of a failed message go on the next turn). If giving memory back fails as
    // well there is nothing left to try: it is never asked for again because of that
    Guard.always(() => onMemoryPressure?.call());
  }

  /// Tests only: as at launch.
  static void reset() {
    _reported.clear();
    _blocked.clear();
    _waiting.clear();
    _failures.clear();
    _sessions.clear();
    _reporter = null;
    tripped = false;
    onMemoryPressure = null;
    onTripped = null;
    Guard._depth = 0;
    Guard._passes = 0;
    Guard._acting = false;
    Guard._fault = false;
  }
}
