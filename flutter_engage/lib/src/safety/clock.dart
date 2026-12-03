import 'reasons.dart';

/// The two clocks every part of the package reads, so tests can move time and nothing reads the system by itself.
abstract final class MsgClock {
  static final Stopwatch _running = Stopwatch()..start();

  /// Microseconds on a clock that only moves forward (not the date: setting the phone's date doesn't move it),
  /// and that stands still while the app is not in front ([freeze], [thaw]). Limits, waits and time on screen
  /// are counted on this one, so the time an app spent suspended is never held against a message: a step the
  /// system froze in the middle of doesn't come back as one that took too long.
  static int Function() micros = _monotonic;

  /// The clock under [micros]; tests replace it to move time.
  static int Function() raw = _stopwatch;

  /// When the clock was stopped ([raw] time); -1 while it runs. And the time it has stood still in all.
  static int _frozenAt = -1;
  static int _stood = 0;

  /// The app left the front: the clock stops.
  static void freeze() {
    if (_frozenAt < 0) _frozenAt = raw();
  }

  /// The app is in front again: the clock runs on from where it stopped.
  static void thaw() {
    if (_frozenAt < 0) return;
    _stood += raw() - _frozenAt;
    _frozenAt = -1;
  }

  static int _stopwatch() => _running.elapsedMicroseconds;

  /// Milliseconds since 1970 by the phone's date. Only for what is a date: a message's signed window (always on
  /// the phone's date, whatever Clikgate says), the age of a stored file; a schedule adds [skewMs].
  static int Function() wallMs = _wall;

  static int _monotonic() => (_frozenAt < 0 ? raw() : _frozenAt) - _stood;

  /// How far Clikgate's time was ahead of the phone's date at its last answer, when that was more than a minute
  /// ([serverTime]): for schedules only. It is dropped once the phone's date and [raw] move apart by more than
  /// 5 seconds (the phone slept with a clock that stopped, or its date was changed), until the next answer.
  static int _skew = 0;
  static int _skewWall = 0;
  static int _skewRaw = 0;

  static int get skewMs {
    if (_skew != 0 && ((wallMs() - _skewWall) - (raw() - _skewRaw) ~/ 1000).abs() > 5000) _skew = 0;
    return _skew;
  }

  /// Clikgate's time [ms] from an answer. True when the time schedules are judged on moved by more than 30 seconds
  /// (an answer from the edge's cache, or cut to whole seconds, redraws nothing).
  static bool serverTime(int ms) {
    final before = skewMs;
    _skewWall = wallMs();
    _skewRaw = raw();
    final off = ms - _skewWall;
    _skew = off.abs() > 60000 ? off : 0;
    return (_skew - before).abs() > 30000;
  }

  static int _wall() => DateTime.now().millisecondsSinceEpoch;

  /// Tests only: both clocks as at launch.
  static void reset() {
    micros = _monotonic;
    wallMs = _wall;
    raw = _stopwatch;
    _frozenAt = -1;
    _stood = 0;
    _skew = 0;
  }
}

/// A time limit for one piece of work. [check] is called between steps (every block, every word, every file
/// chunk), so work that takes too long stops at the next step instead of running on.
class Deadline {
  Deadline(Duration limit) : _end = MsgClock.micros() + limit.inMicroseconds;

  final int _end;

  bool get expired => MsgClock.micros() >= _end;

  /// Microseconds left; zero or less once it has passed.
  int get left => _end - MsgClock.micros();

  void check() {
    if (expired) throw const BudgetExceeded();
  }

  /// Planning one message or one carousel slide: reading the layout, styles, measuring and placing.
  static const Duration plan = Duration(milliseconds: 400);

  /// Decoding one image.
  static const Duration decode = Duration(milliseconds: 1500);

  /// Getting a whole message ready, images included.
  static const Duration prepare = Duration(seconds: 6);

  /// One piece of work in the background isolate (checking a manifest, a checksum).
  static const Duration background = Duration(seconds: 15);

  /// One call to the server, from the first byte sent to the last byte read.
  static const Duration call = Duration(seconds: 60);
}

/// What the screen's own isolate may spend on message code.
abstract final class MainBudget {
  /// A frame is blocked when one call takes this long: the message that did it comes down.
  static const int hardMicros = 100 * 1000;

  /// What one slice of planning or building may take before the rest waits for the next frame.
  static const int sliceMicros = 4 * 1000;

  /// False only where nothing waits for a frame (drawing for a test's golden picture): a slow call is then
  /// still timed but doesn't end its message.
  static bool enforce = true;

  /// The time guarded calls took in all, the longest one and where it was. The startup and freeze checks read
  /// these.
  static int totalMicros = 0;
  static int worstMicros = 0;
  static GuardSite? worstSite;

  static void record(GuardSite site, int micros) {
    totalMicros += micros;
    if (micros > worstMicros) {
      worstMicros = micros;
      worstSite = site;
    }
  }

  static void reset() {
    totalMicros = 0;
    worstMicros = 0;
    worstSite = null;
    enforce = true;
  }
}

/// Every place where message code is entered. Each call into the layout engine, an image, an action, a painter
/// or a callback the framework makes goes through the guard under one of these; the fault tests break each of
/// them in turn. [reason] is reported when the failure doesn't say more itself.
enum GuardSite {
  // Getting a message ready
  parse(SkipReason.invalidLayout),
  style(SkipReason.layoutFailed),
  measure(SkipReason.layoutFailed),
  plan(SkipReason.layoutFailed),
  asset(SkipReason.assetMissing),
  decode(SkipReason.imageDecodeFailed),
  actionCheck(SkipReason.actionUnsafe),
  background(SkipReason.internalError),

  // Putting it on the screen
  build(SkipReason.renderFailed),
  mount(SkipReason.renderFailed),
  present(SkipReason.renderFailed),

  // What the framework calls back
  layout(SkipReason.renderFailed),
  paint(SkipReason.renderFailed),
  touch(SkipReason.renderFailed),
  state(SkipReason.renderFailed),
  animation(SkipReason.renderFailed),
  timer(SkipReason.renderFailed),

  // A tap
  action(SkipReason.actionFailed),

  // The app and the system
  lifecycle(SkipReason.internalError),
  callback(SkipReason.internalError);

  const GuardSite(this.reason);

  final SkipReason reason;
}

/// Test hook: called before every guarded block and at every marked step inside one. Null outside tests, where
/// it costs one comparison.
abstract final class Faults {
  static void Function(GuardSite site)? hook;

  /// Marks a step inside a block that is already guarded: the fault tests can break it there, and the guard
  /// around it catches the error.
  static void at(GuardSite site) {
    final h = hook;
    if (h != null) h(site);
  }
}
