import 'dart:convert';

import '../safety/clock.dart';
import '../safety/files.dart';
import '../safety/guard.dart';
import '../layout/blocks.dart';
import 'contracts.dart';

/// What the phone remembers of one message: views since the limits were last reset, the times of the recent
/// ones, whether it was tapped, the goal moment last used as its trigger, and when it was last seen or tapped.
class _Seen {
  int views = 0;
  List<int> times = [];
  bool tapped = false;
  int goal = 0;
  int last = 0;

  Map<String, Object?> json() => {'n': views, 't': times, if (tapped) 'tap': true, if (goal > 0) 'goal': goal, 'last': last};

  static _Seen? read(Object? value) {
    if (value is! Map<Object?, Object?>) return null;
    final views = value['n'];
    final last = value['last'];
    final goal = value['goal'];
    return _Seen()
      ..views = views is int && views > 0 ? views : 0
      ..times = [
        if (value['t'] case final List<Object?> times)
          for (final at in times.take(Ledger.keptTimes))
            if (at is int) at,
      ]
      ..tapped = value['tap'] == true
      ..goal = goal is int ? goal : 0
      ..last = last is int ? last : 0;
  }

  /// [other] was recorded before the file was read: both count.
  void add(_Seen other) {
    views += other.views;
    times = [...times, ...other.times]..sort();
    tapped = tapped || other.tapped;
    if (other.goal > goal) goal = other.goal;
    if (other.last > last) last = other.last;
  }
}

/// How often this person has seen and tapped each message, kept on the phone in one small file for the app's
/// key and mode. Message ids and times only.
///
/// Days and weeks are the phone's own dates: a day is today's date, a week is today and the six dates before.
/// A view dated later than now (the phone's date was set back) counts as today's, so setting the date back
/// gives no new views; one dated more than [aheadMs] later is from a date that was wrong, and is let go.
/// "At most N times" and "stop after a tap" are counts, not dates, and don't move with the date.
class Ledger implements LedgerPart {
  Ledger(this._files);

  final MsgFiles _files;

  static const String fileName = 'ledger.json';
  static const int _dayMs = 24 * 60 * 60 * 1000;

  /// The view times kept for each message: enough for any day or week limit (a week allows at most 200).
  static const int keptTimes = 200;

  /// Views older than this are of no use to the day and week limits.
  static const int recentMs = 8 * _dayMs;

  /// A view dated this far after now comes from a phone whose date was wrong.
  static const int aheadMs = 8 * _dayMs;

  /// A message that left the manifest is forgotten when it wasn't seen or tapped for this long.
  static const int forgetMs = 90 * _dayMs;

  /// The most messages remembered; past it the one seen longest ago goes first.
  static const int keptMessages = 1000;

  /// The most stories remembered as opened; past it the one opened longest ago goes first.
  static const int keptStories = 200;

  static const int _maxBytes = 4 << 20;

  Map<String, _Seen> _seen = {};

  /// The stories this person opened, as `id:version`, the one opened last at the end; with them the marks of the
  /// messages whose block was revealed or answered.
  final Set<String> _stories = {};
  int _resetAt = 0;
  String? _arrival;
  String? _path;
  bool _read = false;

  // This session only
  int _overlays = 0;
  final Set<String> _shown = {};

  bool _dirty = false;
  Future<void>? _writing;

  @override
  Future<void> open(String folder) async {
    await Guard.async(GuardSite.background, null, () async {
      final path = '$folder/$fileName';
      if (path == _path) return;
      if (_path != null) {
        // Another key or mode: what the one before still has to write goes to its own file first
        await save();
        _seen = {};
        _stories.clear();
        _resetAt = 0;
        _arrival = null;
        newSession();
      }
      // Nothing is written while the file is read: it would be overwritten with less than it holds
      _path = null;
      _read = false;
      final text = await _files.readText(path, _maxBytes);
      final kept = _seen;
      final keptStories = List.of(_stories);
      final keptReset = _resetAt;
      final keptArrival = _arrival;
      _seen = {};
      _stories.clear();
      _resetAt = 0;
      _arrival = null;
      if (text != null && !_load(text)) await _files.remove(path);
      // What was recorded before the file was read counts as well, once
      kept.forEach((id, seen) => (_seen[id] ??= _Seen()).add(seen));
      keptStories.forEach(saw);
      if (keptReset > _resetAt) _resetAt = keptReset;
      _arrival = keptArrival ?? _arrival;
      _path = path;
      _read = true;
      if (kept.isNotEmpty || keptStories.isNotEmpty || keptReset > 0 || keptArrival != null) _dirty = true;
    });
    if (_dirty) await save();
  }

  bool _load(String text) {
    try {
      final json = jsonDecode(text);
      if (json is! Map<Object?, Object?>) return false;
      final reset = json['reset'];
      _resetAt = reset is int ? reset : 0;
      _arrival = Entry.text(json['arrival']);
      _stories.addAll(Entry.strings(json['s'], keptStories + keptMessages).where((key) => key.length > 1));
      _trimStories();
      if (json['m'] case final Map<Object?, Object?> all) {
        for (final MapEntry(:key, :value) in all.entries) {
          final seen = _Seen.read(value);
          if (key is String && seen != null) _seen[key] = seen;
        }
      }
      return true;
    } catch (_) {
      _seen = {};
      _stories.clear();
      _resetAt = 0;
      _arrival = null;
      return false;
    }
  }

  /// True once the file was read (or found missing or damaged).
  bool get ready => _read;

  @override
  String? blocked(Entry entry, Catalog catalog, int nowMs, {required bool overlay, bool showing = false}) =>
      Guard.run(GuardSite.callback, null, 'error', () => _blocked(entry, catalog, nowMs, overlay, showing));

  String? _blocked(Entry e, Catalog m, int now, bool overlay, bool showing) {
    // A draft on a paired phone counts toward nothing and is held back by nothing
    if (e.preview) return null;
    final limits = e.limits;
    final goal = Entry.text(limits['goal_key']);
    if (limits['stop_after_goal'] == true && goal != null && m.goalsDone.contains(goal)) return 'goal_reached';
    // The limits below count when a showing starts: one already on the screen stays there
    if (showing) return null;
    // A question is asked once: answered, its message isn't shown again
    if (MessageBlocks.installed != null && _stories.contains('q:${e.id}')) return 'answered';
    final seen = _seen[e.id];
    if (limits['stop_after_tap'] == true && seen != null && seen.tapped) return 'tapped_before';
    final most = _int(limits['max_per_person'], 0);
    if (most > 0 && count(e.id) >= most) return 'max_reached';
    // A message in a place that was seen in this session keeps its place when it comes back to the screen
    if (!overlay && _shown.contains(e.id)) return null;
    final (day, week) = _recent(now);
    // A limit a message carries for itself only narrows the organisation's: the lower of the two counts
    if (day >= _lower(limits['per_day'], m.perDay)) return 'day_limit';
    if (week >= _lower(limits['per_week'], m.perWeek)) return 'week_limit';
    if (overlay && _overlays >= m.perSession) return 'session_limit';
    return null;
  }

  /// The views of every message today and in the last seven dates, by the phone's own date.
  (int, int) _recent(int now) {
    final today = _date(now);
    var day = 0;
    var week = 0;
    for (final seen in _seen.values) {
      for (final at in seen.times) {
        if (at < _resetAt || at > now + aheadMs) continue;
        final date = at > now ? today : _date(at);
        if (date >= today) day++;
        if (date > today - 7) week++;
      }
    }
    return (day, week);
  }

  /// The phone's local date, as days since 1970.
  static int _date(int ms) {
    final local = DateTime.fromMillisecondsSinceEpoch(ms);
    return DateTime.utc(local.year, local.month, local.day).millisecondsSinceEpoch ~/ _dayMs;
  }

  static int _int(Object? value, int otherwise) => value is int ? value : otherwise;

  /// [own] when it is a limit below [organisation]; else [organisation].
  static int _lower(Object? own, int organisation) => own is int && own > 0 && own < organisation ? own : organisation;

  /// The story [key] (`id:version`) was opened: its circle is grey from now on. A new version of it is a story
  /// not seen yet.
  void saw(String key) {
    Guard.call(GuardSite.callback, null, () {
      _stories
        ..remove(key)
        ..add(key);
      _trimStories();
      _dirty = true;
    });
  }

  /// Past [keptStories] stories the one opened longest ago goes first. The marks of a message's block (`r:` revealed,
  /// `q:` answered, then its id) are counted apart, up to [keptMessages]: stories never push them out.
  void _trimStories() {
    var stories = 0;
    for (final key in _stories) {
      if (key[1] != ':') stories++;
    }
    var marks = _stories.length - stories;
    for (final key in _stories.toList()) {
      final mark = key[1] == ':';
      if (mark ? marks <= keptMessages : stories <= keptStories) continue;
      _stories.remove(key);
      mark ? marks-- : stories--;
    }
  }

  /// True when the story [key] (`id:version`) was opened before.
  bool seen(String key) => _stories.contains(key);

  @override
  int count(String messageId) => Guard.run(GuardSite.callback, null, 0, () => _seen[messageId]?.views ?? 0);

  @override
  void viewed(Entry entry, int nowMs) => _record(entry, nowMs, (seen) {
        seen.views++;
        seen.times.add(nowMs);
        _trim(seen, nowMs);
        if (!entry.overlay) _shown.add(entry.id);
      });

  @override
  void tapped(Entry entry, int nowMs) => _record(entry, nowMs, (seen) => seen.tapped = true);

  @override
  void overlayShown(Entry entry, int nowMs) {
    Guard.call(GuardSite.callback, null, () {
      if (!entry.preview) _overlays++;
    });
  }

  void _record(Entry entry, int nowMs, void Function(_Seen seen) change) {
    Guard.call(GuardSite.callback, null, () {
      // A preview leaves no trace in what the phone remembers
      if (entry.preview) return;
      final seen = _seen[entry.id] ??= _Seen();
      change(seen);
      if (nowMs > seen.last) seen.last = nowMs;
      _dirty = true;
      if (_seen.length > keptMessages) _dropOldest();
    });
  }

  void _dropOldest() {
    String? oldest;
    var at = 0;
    _seen.forEach((id, seen) {
      if (oldest == null || seen.last < at) {
        oldest = id;
        at = seen.last;
      }
    });
    _seen.remove(oldest);
  }

  /// Only the view times a day or week limit can still use.
  static void _trim(_Seen seen, int now) {
    seen.times.removeWhere((at) => at < now - recentMs || at > now + aheadMs);
    if (seen.times.length > keptTimes) seen.times.removeRange(0, seen.times.length - keptTimes);
  }

  /// A new session (the app came back after a long time away): its own pop-up allowance, and the messages in
  /// places start their showings again.
  void newSession() {
    Guard.call(GuardSite.callback, null, () {
      _overlays = 0;
      _shown.clear();
    });
  }

  @override
  void reset(int atMs) {
    Guard.call(GuardSite.callback, null, () {
      if (atMs <= _resetAt) return;
      _resetAt = atMs;
      for (final seen in _seen.values) {
        // Views are counted again from the reset on (the older times are not kept, so nothing older counts)
        seen.views = seen.times.where((at) => at >= atMs).length;
        seen.tapped = false;
      }
      _overlays = 0;
      _shown.clear();
      _dirty = true;
    });
  }

  @override
  void forget(Set<String> live, int nowMs) {
    Guard.call(GuardSite.callback, null, () {
      final before = _seen.length;
      // A message last seen far in the future comes from a phone whose date was wrong: it goes too
      _seen.removeWhere((id, seen) => !live.contains(id) && (nowMs - seen.last).abs() > forgetMs);
      var changed = _seen.length != before;
      for (final seen in _seen.values) {
        final count = seen.times.length;
        _trim(seen, nowMs);
        changed = changed || seen.times.length != count;
      }
      if (changed) _dirty = true;
    });
  }

  /// True the first time the goal moment [atMs] is seen for [messageId]: each moment brings its message up once.
  bool takeGoal(String messageId, int atMs) => Guard.run(GuardSite.callback, null, false, () {
        final seen = _seen[messageId] ??= _Seen();
        if (seen.goal >= atMs) return false;
        seen.goal = atMs;
        if (atMs > seen.last) seen.last = atMs;
        _dirty = true;
        return true;
      });

  /// True the first time the link open [clickId] is seen: each one is asked about once.
  bool takeArrival(String clickId) => Guard.run(GuardSite.callback, null, false, () {
        if (_arrival == clickId) return false;
        _arrival = clickId;
        _dirty = true;
        return true;
      });

  @override
  Future<void> save() {
    // Started only when there is something to write, so the loop waits at least once before it lets go
    if (_writing == null && _dirty && _path != null) _writing = _drain();
    return _writing ?? Future<void>.value();
  }

  Future<void> _drain() async {
    // What changes while a write is on its way is written by the next turn of this loop. A write that fails is
    // tried again at the next save, never in a loop
    var ok = true;
    while (ok && _dirty && _path != null) {
      ok = await Guard.async(GuardSite.background, null, () async {
            final path = _path!;
            _dirty = false;
            final written = await _files.writeText(path, _encode());
            if (!written) _dirty = true;
            return written;
          }) ??
          false;
    }
    _writing = null;
  }

  String _encode() => jsonEncode({
        'reset': _resetAt,
        if (_arrival != null) 'arrival': _arrival,
        if (_stories.isNotEmpty) 's': _stories.toList(),
        'm': {for (final MapEntry(:key, :value) in _seen.entries) key: value.json()},
      });
}
