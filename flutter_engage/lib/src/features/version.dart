import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../assets/http.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import 'contracts.dart';
import 'manifest.dart';

/// Updates without an app restart. A tiny "has anything changed?" check (`GET /v1/sdk/inapp/version`) while the
/// app is in front, and the manifest only when its answer changed, after a random wait of up to 30 seconds:
///
/// - once when the add-on wakes (right after the manifest it asks for then), once when the app comes back to the
///   front unless one succeeded within the interval, once when Clikgate can be reached again after a call
///   couldn't, and every interval while the app is in front;
/// - a tick is skipped while any call to Clikgate succeeded within the interval (events, the manifest, images),
///   but never twice in a row: steady traffic still gets a check at least every second interval;
/// - never while the app is away: the timers are dropped, and a manifest still waiting for its random wait is
///   fetched when the app is back;
/// - a failure waits 60, 120, 240, 480, then 900 seconds, and shows nothing: the stored manifest stays in use.
///   After an error from Clikgate the wait holds when the app comes back to the front or the network changes;
///   with no answer at all, one try in 30 seconds;
/// - the interval is the app's `checkInterval` (60 to 900 seconds, default 180), or Clikgate's remote switch
///   when that is longer; at least 600 seconds while the phone saves data ([saving]). This package doesn't read
///   Data Saver, Low Data Mode or 2G, so [saving] answers false in an app;
/// - a fault anywhere in a tick is caught by the guard, and the next tick is armed before the tick runs, so the
///   next check still comes on time;
/// - Clikgate's time from an answer moves schedules only, when the phone is more than a minute off
///   ([MsgClock.serverTime]); signed windows and stored dates stay on the phone's date;
/// - a paired preview phone also waits on `POST /v1/sdk/inapp/preview/wait` while the app is in front: in a loop
///   while the dashboard has a preview session open, else once per `retry_after_seconds`; `pending` fetches the
///   manifest at once.
///
/// The hourly caps (60 version checks, 240 preview waits) are kept where calls are made ([CallLog]).
class VersionCheck {
  VersionCheck(this.runtime, this.manifest);

  final MessagesRuntime runtime;
  final ManifestClient manifest;

  /// The app's `checkInterval`, in seconds, as it is used (60 to 900).
  int appSeconds = 180;
  int? _clamped;

  /// Clikgate's remote switch: the interval is never shorter than this, in seconds.
  int _floor = 0;

  /// The phone saves data (Data Saver, Low Data Mode, 2G): checks every 600 seconds at most often. This package
  /// doesn't read those settings yet, so it is false in an app; tests set it.
  bool Function() saving = () => false;

  /// The version the manifest this phone holds was asked for after; null until one was seen.
  String? _version;

  /// Told when the time schedules are judged on moved.
  void Function()? moved;

  /// When a version check last succeeded, on [MsgClock.raw] and on the phone's date (which also counts the time
  /// the phone slept).
  int _okAt = _never;
  int _okWall = _never;
  int _fails = 0;

  /// After a failure: when the next try may be made, on [MsgClock.raw].
  int _retryAt = 0;

  /// The version a manifest is still to be fetched for (its random wait was cut short by the app leaving), and
  /// the one a fetch is under way for.
  String? _owed;
  String? _asking;
  bool _on = false;
  bool _busy = false;
  bool _waiting = false;
  bool _skipped = false;

  /// Moves on whenever the app leaves the front or the add-on sleeps: what was on its way is dropped.
  int _turn = 0;
  Timer? _timer;
  Timer? _soon;
  Timer? _wait;

  static const int _never = -(1 << 52);
  static const int _second = 1000000;

  /// `ClikgateMessages.configure(checkInterval:)`. Outside 60 to 900 seconds it is clamped, with one debug line.
  void configure(Duration interval) {
    final seconds = interval.inSeconds;
    appSeconds = seconds.clamp(60, 900);
    _clamped = appSeconds == seconds ? null : seconds;
  }

  /// The interval as it is used now, in seconds.
  int get effective => max(max(appSeconds, _floor), saving() ? 600 : 0);

  /// The add-on woke (the app opened): one check now, after the manifest it asked for at once.
  void start() {
    if (MsgLog.on && _clamped != null) {
      MsgLog.d('checkInterval of $_clamped s is outside 60 to 900 s: $appSeconds s is used');
      _clamped = null;
    }
    stop();
    _version = null;
    _okAt = _never;
    _okWall = _never;
    _fails = 0;
    _owed = null;
    runtime.calls.onBack = () {
      if (_on && _fails > 0) _again(0);
    };
    front();
  }

  /// The app is in front: a check unless one succeeded within the interval, then the timer.
  void front() {
    if (!runtime.ambient.inFront || runtime.http == null) return;
    _on = true;
    // A change that was seen before the app left is fetched now
    final owed = _owed;
    if (owed != null) _fetch(owed);
    _again(effective * _second - max<int>(MsgClock.raw() - _okAt, (MsgClock.wallMs() - _okWall) * 1000));
    preview();
  }

  /// A check now when none is to be waited for: [left] microseconds, or after a failure the rest of its wait.
  void _again(int left) {
    final wait = _fails > 0 ? _retryAt - MsgClock.raw() : left;
    wait <= 0 ? _check() : _arm(wait);
  }

  /// Fetches the manifest for [version], and notes the version once that manifest was taken in.
  void _fetch(String version) {
    final turn = _turn;
    _owed = null;
    _asking = version;
    unawaited(Guard.async(GuardSite.background, null, () async {
      await manifest.fetch();
      if (manifest.taken && turn == _turn) _version = version;
    }).whenComplete(() {
      if (_asking == version) _asking = null;
    }));
  }

  /// The app left the front, or the add-on sleeps: nothing is asked for until it is back.
  void stop() {
    _on = false;
    _busy = false;
    _waiting = false;
    _turn++;
    _timer?.cancel();
    _soon?.cancel();
    _wait?.cancel();
  }

  /// The next tick in [micros]. The timer itself can't be skipped: it arms the tick after this one first (a
  /// whole interval on), then runs the tick guarded, so a fault in the tick never stops the checks.
  void _arm(int micros) {
    _timer?.cancel();
    _timer = Guard.always(() {
      _timer = null;
      if (!_on) return;
      _arm(effective * _second);
      Guard.call(GuardSite.timer, null, () {
        // Skipped while Clikgate answered something else within the interval (not while retrying a failure, and
        // never twice in a row)
        final quiet = runtime.calls.okAt + effective * _second - MsgClock.raw();
        if (_fails == 0 && quiet > 0 && !_skipped) {
          _skipped = true;
          return _arm(quiet);
        }
        _skipped = false;
        _check();
      });
    }, Duration(microseconds: micros));
  }

  void _check() {
    final http = runtime.http;
    // No key of the app's fits this mode: nothing it could fetch would ever show
    if (!_on || _busy || http == null || !manifest.usable) return;
    _busy = true;
    final turn = _turn;
    // Whatever happens to this check, the next one is armed
    _arm(effective * _second);
    unawaited(Guard.async<bool>(GuardSite.background, null, () async {
      Faults.at(GuardSite.background);
      // No If-None-Match: every answer carries the remote switch and Clikgate's time
      final answer = await http.call('GET', '${MessageHttp.prefix}version',
          headers: {'X-Clikgate-Check-Interval': '$appSeconds'}, maxBytes: 4096);
      if (turn != _turn) return true;
      _busy = false;
      Faults.at(GuardSite.background);
      final json = answer?.status == 200 ? read(answer!.body) : null;
      final version = json?['version'];
      if (version is! String) {
        // 60, 120, 240, 480, then 900 seconds; back to normal after the next success
        final wait = min(60 << _fails, 900) * _second;
        _arm(wait);
        _retryAt = MsgClock.raw() + (answer == null ? min(wait, 30 * _second) : wait);
        if (_fails < 5) _fails++;
        return true;
      }
      _fails = 0;
      _okAt = MsgClock.raw();
      _okWall = MsgClock.wallMs();
      final floor = json!['min_interval_seconds'];
      // Clikgate may slow the checks down, to one an hour at the most
      _floor = floor is int ? floor.clamp(0, 3600) : 0;
      // Clikgate's time, in UTC only, for schedules; never for the time a message was signed for
      final time = json['server_time'];
      final ms = time is String && time.endsWith('Z') ? Entry.time(time) : 0;
      // A time that can't be read is no time at all (never 1970)
      if (ms > 0 && MsgClock.serverTime(ms)) moved?.call();
      // A manifest that keeps failing waits 60, 120, 240, 480, then 900 seconds between tries
      if ((version != _version || !manifest.taken) && version != _asking && manifest.due) {
        // The manifest that was just asked for at the app's opening is already this version's
        if (_version == null && manifest.taken) {
          _version = version;
        } else {
          _soon?.cancel();
          _owed = version;
          _soon = Guard.later(() => _fetch(version), Duration(milliseconds: Random.secure().nextInt(30001)));
        }
      }
      _arm(effective * _second);
      return true;
    }).then((done) {
      // It failed in the middle: the next tick (already armed) may try again
      if (done == null && turn == _turn) _busy = false;
    }));
  }

  void _waitAgain(int seconds) {
    _wait?.cancel();
    _wait = Guard.later(preview, Duration(seconds: seconds));
  }

  /// A paired preview phone in front waits for the dashboard's word, while it has a preview session open.
  void preview() {
    final id = runtime.gate.previewId;
    final http = runtime.http;
    if (!_on || _waiting || id == null || http == null || !manifest.usable) return;
    _waiting = true;
    _wait?.cancel();
    final turn = _turn;
    unawaited(Guard.async<bool>(GuardSite.background, null, () async {
      final answer = await http.call('POST', '${MessageHttp.prefix}preview/wait',
          body: utf8.encode(jsonEncode({'preview_id': id})), maxBytes: 4096);
      if (turn != _turn) return true;
      _waiting = false;
      Faults.at(GuardSite.background);
      final json = answer?.status == 200 ? read(answer!.body) : null;
      var next = 60;
      if (json?['session_open'] == true) {
        // Something waits for this phone: its manifest now, with no random wait
        if (json!['pending'] == true) unawaited(manifest.fetch());
        next = 1;
      } else if (json != null) {
        final after = json['retry_after_seconds'];
        next = after is int ? after.clamp(10, 900) : effective;
      }
      _waitAgain(next);
      return true;
    }).then((done) {
      // It failed in the middle: the loop goes on a minute later
      if (done == null && turn == _turn) {
        _waiting = false;
        _waitAgain(60);
      }
    }));
  }

  /// [body] as a JSON object; null when it isn't one.
  static Map<Object?, Object?>? read(List<int> body) {
    try {
      final value = jsonDecode(utf8.decode(body));
      return value is Map<Object?, Object?> ? value : null;
    } catch (_) {
      return null;
    }
  }
}
