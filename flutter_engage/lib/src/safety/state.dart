import 'dart:convert';

import 'clock.dart';
import 'files.dart';
import 'guard.dart';

/// The add-on's own small state, kept for good in one file outside the cache (never in backups on Android):
/// the in-code switch, the mode and key it last ran with, a pairing, and the crash notes. A file that can't be
/// read is deleted and the add-on starts as if it weren't there.
class StateStore {
  StateStore(this.files, this.path);

  final MsgFiles files;
  final String path;
  Map<String, Object?> _data = {};
  Future<void> _last = Future<void>.value();

  static const String fileName = 'state.json';

  Future<void> load() async {
    final text = await files.readText(path, 256 * 1024);
    if (text == null) return;
    try {
      _data = (jsonDecode(text) as Map<Object?, Object?>).cast<String, Object?>();
    } catch (_) {
      _data = {};
      await files.remove(path);
    }
  }

  Object? operator [](String key) => _data[key];

  int number(String key) {
    final value = _data[key];
    return value is int ? value : 0;
  }

  /// The object kept under [key] (a copy that may be changed and put back).
  Map<String, Object?> map(String key) {
    final value = _data[key];
    return value is Map<Object?, Object?> ? Map<String, Object?>.from(value) : {};
  }

  /// Sets [key] (null removes it) and writes the file. Completes with false when it couldn't be written.
  Future<bool> put(String key, Object? value) {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
    return save();
  }

  /// Drops everything except [keys] (a change of SDK key or mode: what was stored belongs to another one).
  void keepOnly(List<String> keys) => _data.removeWhere((key, _) => !keys.contains(key));

  /// Writes the file; writes follow each other in the order they were asked for.
  Future<bool> save() {
    final text = jsonEncode(_data);
    final done = _last.then((_) => files.writeText(path, text));
    _last = done.then((_) {}, onError: (Object _) {});
    return done;
  }
}

/// What a guard can't catch: the app closing while a message is being drawn (a crash in the engine, a freeze the
/// system ends, the app killed for memory). A note is written before a message's widgets are built and removed
/// once the message has been on screen for a moment, or has left. A note found at the next start means that
/// launch ended in between: the message version is kept off this phone for a week (ten minutes with a test
/// key), and two such launches within a day switch the add-on off on this phone for 24 hours.
class CrashSentinel {
  CrashSentinel(this.store);

  final StateStore store;

  /// How long a message stays noted after its widgets are on screen: the opening animation and a few frames.
  static const Duration settle = Duration(milliseconds: 400);
  static const int liveBlockMs = 7 * 24 * 60 * 60 * 1000;
  static const int testBlockMs = 10 * 60 * 1000;
  static const int safeModeMs = 24 * 60 * 60 * 1000;

  static const String _notes = 'drawing';
  static const String _blocked = 'blocked';
  static const String _strike = 'last_strike';
  static const String safeUntilKey = 'safe_until';

  int blockForMs = liveBlockMs;

  /// The messages that were being drawn when the launch before ended, each to be reported once. A launch that
  /// ended with notes is one strike, however many messages were noted in it.
  List<MessageRef> recover() {
    final notes = store.map(_notes);
    if (notes.isEmpty) return const [];
    final now = MsgClock.wallMs();
    final blocked = store.map(_blocked)..removeWhere((_, until) => until is! int || until <= now);
    final suspects = <MessageRef>[];
    notes.forEach((key, version) {
      final cut = key.lastIndexOf(':');
      if (cut > 0 && version is int) suspects.add(MessageRef(key.substring(0, cut), version));
      blocked[key] = now + blockForMs;
    });
    final last = store.number(_strike);
    if (last > 0 && now - last < safeModeMs && now >= last) store.put(safeUntilKey, now + safeModeMs);
    store.put(_strike, now);
    store.put(_blocked, blocked);
    store.put(_notes, null);
    return suspects;
  }

  /// The moment safe mode ends (by the phone's date); zero or past when it isn't on.
  int get safeUntil => store.number(safeUntilKey);

  bool get safeMode {
    final until = safeUntil;
    final now = MsgClock.wallMs();
    // A date far ahead is a phone whose date was set back, not a day of safe mode
    return until > now && until - now <= safeModeMs;
  }

  /// True while [ref] is kept off this phone because an earlier launch ended while it was drawn.
  bool isBlocked(MessageRef ref) {
    final until = store.map(_blocked)[ref.key];
    final now = MsgClock.wallMs();
    return until is int && until > now && until - now <= liveBlockMs;
  }

  /// The showings being drawn in this launch, each with its message. What is stored is the messages among them.
  final Map<Object, MessageRef> _drawn = {};

  /// Notes one showing of [ref] as being drawn. Each [showing] has a note of its own: a story's next part, or a
  /// message drawn again, is noted while the one before it is still up, and the end of that one leaves the
  /// newer note standing. The note is on the disk when this completes; false when it couldn't be written (the
  /// message is then not drawn, and nothing of the note is kept, in memory either).
  Future<bool> arm(MessageRef ref, [Object? showing]) async {
    final key = showing ?? ref.key;
    _drawn[key] = ref;
    if (await _write()) return true;
    _drawn.remove(key);
    await _write();
    return false;
  }

  /// One showing of [ref] has been on screen for a moment, has left, or is set aside with nothing of it drawn.
  void disarm(MessageRef ref, [Object? showing]) {
    if (_drawn.remove(showing ?? ref.key) != null) _write();
  }

  /// The app left the front: nothing is being drawn any more, so no note stays behind for a launch the system
  /// ends later for reasons of its own.
  void disarmAll() {
    _drawn.clear();
    if (store.map(_notes).isNotEmpty) store.put(_notes, null);
  }

  Future<bool> _write() {
    final notes = {for (final ref in _drawn.values) ref.key: ref.version};
    return store.put(_notes, notes.isEmpty ? null : notes);
  }

  /// "Clear cache": nothing is held against any message or this phone any more.
  void forgive() {
    store.put(_blocked, null);
    store.put(_strike, null);
    store.put(safeUntilKey, null);
  }
}
