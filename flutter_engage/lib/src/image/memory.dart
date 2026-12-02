import '../safety/clock.dart';
import '../safety/guard.dart';

class _Held {
  _Held(this.picture, this.bytes, this.drop);

  final Object picture;
  final int bytes;
  final void Function() drop;
  int uses = 1;
}

/// The memory the add-on's decoded pictures may use, and who uses what.
///
/// - A limit for all messages together ([totalLimit]) and a limit for one message ([messageLimit]), both lower
///   on a phone with little memory. A picture that doesn't fit is decoded smaller, and if that isn't enough the
///   message isn't shown: it never takes memory the app needs.
/// - One decoded copy for each (image, size): the same picture in two slides or two places is held once and
///   counted once here, with a count of its users. When the last user lets go, the copy is given back.
/// - When the phone says memory is short, everything is given back at once ([pressure]) and for a minute new
///   pictures are decoded at half their size.
class ImageMemory {
  /// [lowMemory]: a phone with little memory (the system says which).
  ImageMemory({this.lowMemory = false}) {
    Safety.onMemoryPressure = pressure;
  }

  final bool lowMemory;

  static const int _mb = 1024 * 1024;
  static const int _tightMicros = 60 * 1000 * 1000;

  final Map<String, _Held> _held = {};
  int _used = 0;

  /// The memory a decode under way takes beyond the picture it makes (some kinds of file are decoded whole
  /// before they are made smaller): counted while it runs, so nothing else is decoded into that room.
  int _working = 0;
  int _tightUntil = 0;

  int get totalLimit => (lowMemory ? 12 : 32) * _mb;
  int get messageLimit => (lowMemory ? 8 : 16) * _mb;

  /// The bytes of decoded pictures held now, and how many pictures.
  int get used => _used;
  int get count => _held.length;

  /// True for a minute after the phone said memory is short.
  bool get tight => MsgClock.micros() < _tightUntil;

  /// The memory a decode under way takes beyond the picture it makes.
  int get working => _working;

  /// True when [bytes] more would still fit under the limit for all messages, beside a decode under way.
  bool fits(int bytes) => _used + _working + bytes <= totalLimit;

  /// A decode that needs [bytes] more than the picture it makes starts; [done] when it has ended.
  void startWork(int bytes) => _working += bytes;
  void doneWork(int bytes) => _working = _working > bytes ? _working - bytes : 0;

  /// The memory the copy held under [key] takes; 0 when there is none.
  int bytesOf(String key) => _held[key]?.bytes ?? 0;

  /// The decoded copy held under [key], with one more user; null when there is none.
  Object? acquire(String key) {
    final held = _held[key];
    if (held == null) return null;
    held.uses++;
    return held.picture;
  }

  /// Takes [picture] ([bytes] of memory) in under [key] with one user; [drop] gives it back when the last user
  /// has let go. False when another copy is already held under [key] or it doesn't fit: the caller keeps it.
  bool put(String key, Object picture, int bytes, void Function() drop) {
    if (_held.containsKey(key) || !fits(bytes)) return false;
    _held[key] = _Held(picture, bytes, drop);
    _used += bytes;
    return true;
  }

  /// One user of [key] is done. The last one gives the copy back.
  void release(String key) {
    final held = _held[key];
    if (held == null || --held.uses > 0) return;
    _held.remove(key);
    _used -= held.bytes;
    held.drop();
  }

  /// The phone says memory is short: every copy is given back now (the messages that showed them have been
  /// taken down first), and new ones are decoded smaller for a while.
  void pressure() {
    final all = _held.values.toList();
    _held.clear();
    _used = 0;
    _tightUntil = MsgClock.micros() + _tightMicros;
    for (final held in all) {
      held.drop();
    }
  }
}
