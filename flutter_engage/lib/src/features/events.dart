import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../assets/transport.dart';
import '../safety/clock.dart';
import '../safety/files.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import 'contracts.dart';

/// Sends one batch, `{"events": [...]}` as JSON bytes; null when it couldn't be sent or wasn't answered.
typedef EventSender = Future<HttpAnswer?> Function(List<int> body);

/// Runs a task after a wait; [Guard.later] outside tests.
typedef EventTimer = Timer Function(void Function() task, Duration delay);

/// Views, taps, dismissals, slide views and skipped renders on their way to Clikgate.
///
/// - Kept on the phone in one small file (per SDK key and mode) until the server answered for them, and sent in
///   batches of at most [batchSize]: when a batch is full, [firstWait] after an event, and on [flush].
/// - The file is written at most once every [saveGap] while events come in (with up to 2,000 waiting, writing it
///   for each one would be a few hundred KB each time), and at once on [flush] (the app leaves the front), on
///   [stop] and after a batch was taken. A crash loses at most the events of the last few seconds.
/// - Each event has an id of its own, made on the phone; the server stores each id once, so a batch sent again
///   after an answer that was lost counts nothing twice.
/// - A batch that wasn't taken is tried again later, after a wait that grows with each failure up to
///   [mostWait]. One the server refused as it is (malformed) is let go: sending it again could never work.
/// - At most [kept] events wait, none older than [maxAgeMs]: past either, the oldest go first.
/// - Only the fields the server's schema names ever leave the phone, each only in the shape it allows.
class Events implements EventsPart {
  Events(this._files, this._send, {EventTimer? later, EventTimer? saveLater})
      : _later = later ?? Guard.later,
        _saveLater = saveLater ?? Guard.later;

  final MsgFiles _files;
  final EventSender _send;
  final EventTimer _later;
  final EventTimer _saveLater;

  static const String fileName = 'events.json';
  static const int batchSize = 100;
  static const int kept = 2000;
  static const int maxAgeMs = 7 * 24 * 60 * 60 * 1000;
  static const Duration firstWait = Duration(seconds: 2);
  static const Duration nextWait = Duration(milliseconds: 200);
  static const Duration leastWait = Duration(seconds: 5);
  static const Duration mostWait = Duration(minutes: 5);

  /// The least time between two writes of the file while events come in.
  static const Duration saveGap = Duration(seconds: 3);
  static const int _maxBytes = 4 << 20;

  static const Set<String> types = {
    MessageEvent.view,
    MessageEvent.tap,
    MessageEvent.dismiss,
    MessageEvent.skipped,
    MessageEvent.slideView,
    MessageEvent.storyPart,
    MessageEvent.storyClose,
    MessageEvent.storyComplete,
    // The optional blocks' (the blocks add-on sends them)
    'inapp_question_answered', 'inapp_reveal', 'inapp_code_copied',
  };

  /// The fields of an event as the server takes them.
  static const Set<String> fields = {
    'event_id', 'type', 'message_id', 'version', 'variant', 'slide_id', 'button_id', 'action_type', 'link_id', //
    'detail', 'reason', 'language', 'used_fallback', 'place_key', 'visible_ms', 'visible_percent', 'preview',
    'occurred_at', 'question_id', 'option_ids', 'rating', 'text', 'skipped', 'block_id',
  };

  static final RegExp _messageId = RegExp(r'^iam_[0-9A-Za-z]{26}$');
  static final RegExp _linkId = RegExp(r'^lnk_[0-9A-Za-z]{26}$');
  static final RegExp _variant = RegExp(r'^([a-z]|control)$');
  static final RegExp _eventId = RegExp(r'^[A-Za-z0-9_-]{8,64}$');

  List<Map<String, Object?>> _waiting = [];
  String? _path;
  bool _stopped = false;
  bool _sending = false;
  int _failures = 0;
  int _lastTry = 0;
  Timer? _timer;
  Random? _random;

  bool _dirty = false;
  Future<void>? _writing;

  /// When the file was last written, by [MsgClock.micros]; null before the first write.
  int? _savedAt;
  Timer? _saveTimer;

  /// The events still waiting, oldest first. Tests read this.
  List<Map<String, Object?>> get waiting => List.unmodifiable(_waiting);

  @override
  Future<void> open(String folder) async {
    await Guard.async(GuardSite.background, null, () async {
      final path = '$folder/$fileName';
      _stopped = false;
      if (path == _path) return;
      if (_path != null) {
        // Another key or mode: what waited for the one before stays in its own file
        await _save(now: true);
        _waiting = [];
      }
      // Nothing is written while the file is read
      _path = null;
      final text = await _files.readText(path, _maxBytes);
      final saved = <Map<String, Object?>>[];
      try {
        final list = text == null ? null : jsonDecode(text);
        if (list is List<Object?>) {
          for (final item in list) {
            final event = _clean(item);
            if (event != null) saved.add(event);
          }
        }
      } catch (_) {
        // A damaged file: what it held is lost
        await _files.remove(path);
      }
      final known = {for (final event in saved) event['event_id']};
      _waiting = [...saved, ..._waiting.where((event) => !known.contains(event['event_id']))];
      _path = path;
      if (_waiting.length != saved.length) _dirty = true;
      _tidy();
    });
    unawaited(_save(now: true));
    if (_waiting.isNotEmpty && !_stopped) _arm(firstWait);
  }

  /// An event read back from the file, with only the server's fields; null when it isn't one.
  static Map<String, Object?>? _clean(Object? item) {
    if (item is! Map<Object?, Object?>) return null;
    final id = item['event_id'];
    final message = item['message_id'];
    final at = item['occurred_at'];
    if (id is! String || !_eventId.hasMatch(id) || !types.contains(item['type'])) return null;
    if (message is! String || !_messageId.hasMatch(message) || at is! String || DateTime.tryParse(at) == null) {
      return null;
    }
    return {
      for (final MapEntry(:key, :value) in item.entries)
        if (key is String && fields.contains(key) && (value is String || value is int || value is bool || value is List<Object?>)) key: value,
    };
  }

  @override
  void add(MessageEvent event) {
    Guard.call(GuardSite.callback, null, () {
      final json = _json(event);
      if (json == null) return;
      _waiting.add(json);
      // Too many: the oldest go first (the ones too old go at the next send)
      if (_waiting.length > kept) _waiting.removeRange(0, _waiting.length - kept);
      _dirty = true;
      if (MsgLog.on) MsgLog.d('${event.ref.messageId}: ${event.type}');
      unawaited(_save());
      if (_stopped || _path == null) return;
      if (_waiting.length >= batchSize && _failures == 0 && !_sending) {
        unawaited(flush());
      } else {
        _arm(firstWait);
      }
    });
  }

  /// The event as it is sent; null for one the server would refuse whatever is done to it.
  Map<String, Object?>? _json(MessageEvent e) {
    final ref = e.ref;
    if (!_messageId.hasMatch(ref.messageId) || !types.contains(e.type)) return null;
    final json = <String, Object?>{
      'event_id': _id(),
      'type': e.type,
      'message_id': ref.messageId,
      'occurred_at': DateTime.fromMillisecondsSinceEpoch(e.atMs, isUtc: true).toIso8601String(),
      'preview': ref.preview,
    };
    void put(String key, String? value, int most) {
      if (value != null && value.length <= most) json[key] = value;
    }

    if (ref.version >= 1) json['version'] = ref.version;
    final variant = ref.variant;
    if (variant != null && _variant.hasMatch(variant)) json['variant'] = variant;
    put('place_key', ref.placeKey, 60);
    put('slide_id', e.slideId, 40);
    put('button_id', e.buttonId, 40);
    put('action_type', e.actionType, 20);
    final link = e.linkId;
    if (link != null && _linkId.hasMatch(link)) json['link_id'] = link;
    put('detail', e.detail, 40);
    put('reason', e.reason, 200);
    put('language', e.language, 35);
    if (e.usedFallback) json['used_fallback'] = true;
    final ms = e.visibleMs;
    if (ms != null && ms >= 0) json['visible_ms'] = ms;
    final percent = e.visiblePercent;
    if (percent != null) json['visible_percent'] = percent.clamp(0, 100);
    final extra = e.extra;
    if (extra != null) json.addAll(extra);
    return json;
  }

  /// 128 bits from the system's secure source, as 22 characters of base64url.
  String _id() {
    final random = _random ??= Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64Url.encode(bytes).replaceAll('=', '');
  }

  /// Too old or too many: the oldest go first.
  void _tidy() {
    final oldest = MsgClock.wallMs() - maxAgeMs;
    final before = _waiting.length;
    _waiting.removeWhere((event) {
      final at = DateTime.tryParse(event['occurred_at'] as String? ?? '');
      return at == null || at.millisecondsSinceEpoch < oldest;
    });
    if (_waiting.length > kept) _waiting.removeRange(0, _waiting.length - kept);
    if (_waiting.length == before) return;
    _dirty = true;
    unawaited(_save());
  }

  void _arm(Duration wait) {
    if (_timer?.isActive ?? false) return;
    _timer = _later(() {
      _timer = null;
      unawaited(_flush(true));
    }, wait);
  }

  @override
  Future<void> flush() => _flush(false);

  /// [due]: the wait before it is over. A flush the app asks for right after a failure waits [leastWait].
  Future<void> _flush(bool due) async {
    // Asked for by the app's moments (it leaves the front, it is back) and a full batch: what waits is written now
    if (!due) unawaited(_save(now: true));
    await Guard.async(GuardSite.background, null, () async {
      if (_stopped || _sending || _path == null) return;
      final now = MsgClock.micros();
      if (!due && _failures > 0 && now - _lastTry < leastWait.inMicroseconds) return;
      _tidy();
      if (_waiting.isEmpty) return;
      final batch = _waiting.take(batchSize).toList();
      final ids = {for (final event in batch) event['event_id']};
      _sending = true;
      _lastTry = now;
      _timer?.cancel();
      _timer = null;
      HttpAnswer? answer;
      try {
        answer = await _send(utf8.encode(jsonEncode({'events': batch})));
      } catch (_) {
        // Not sent
      }
      _sending = false;
      final status = answer?.status ?? 0;
      // Taken, or refused as it is: either way the server answered for these, and they never go again
      final done = (status >= 200 && status < 300) || status == 400 || status == 413 || status == 422;
      if (MsgLog.on) MsgLog.d('events: ${ids.length} sent ($status)');
      if (done) {
        _waiting.removeWhere((event) => ids.contains(event['event_id']));
        _failures = 0;
        _dirty = true;
        unawaited(_save(now: true));
      } else {
        _failures++;
      }
      if (_waiting.isEmpty || _stopped) return;
      _timer?.cancel();
      _timer = null;
      _arm(done ? nextWait : _backoff());
    });
  }

  /// 10 s after the first failure, doubling up to five minutes.
  Duration _backoff() {
    final wait = leastWait * (1 << (_failures < 6 ? _failures : 6));
    return wait > mostWait ? mostWait : wait;
  }

  @override
  void stop() {
    Guard.call(GuardSite.callback, null, () {
      _stopped = true;
      _timer?.cancel();
      _timer = null;
      unawaited(_save(now: true));
    });
  }

  /// Writes what waits, one write at a time, only when something changed. Unless [now], not sooner than [saveGap]
  /// after the last write: a later write is set for then instead.
  Future<void> _save({bool now = false}) {
    final last = _savedAt;
    if (!now && _writing == null && _dirty && _path != null && last != null) {
      final since = MsgClock.micros() - last;
      if (since >= 0 && since < saveGap.inMicroseconds) {
        if (!(_saveTimer?.isActive ?? false)) {
          _saveTimer = _saveLater(() {
            _saveTimer = null;
            unawaited(_save(now: true));
          }, Duration(microseconds: saveGap.inMicroseconds - since));
        }
        return Future<void>.value();
      }
    }
    // Started only when there is something to write, so the loop waits at least once before it lets go
    if (_writing == null && _dirty && _path != null) {
      _saveTimer?.cancel();
      _saveTimer = null;
      _writing = _drain();
    }
    return _writing ?? Future<void>.value();
  }

  Future<void> _drain() async {
    var ok = true;
    while (ok && _dirty && _path != null) {
      ok = await Guard.async(GuardSite.background, null, () async {
            final path = _path!;
            _dirty = false;
            _savedAt = MsgClock.micros();
            final written = await _files.writeText(path, jsonEncode(_waiting));
            if (!written) _dirty = true;
            return written;
          }) ??
          false;
    }
    _writing = null;
  }
}
