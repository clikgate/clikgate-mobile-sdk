import 'anchors.dart';

/// What Test mode tells Clikgate about the anchors on each screen, so the dashboard can list them for marketers
/// (`POST /v1/sdk/guidance/anchors`). Names only: no text, no positions, nothing about the person.
///
/// A screen is sent when its set of anchors changed since it was last sent, at most once a minute; a call holds
/// at most [maxScreens] screens and [maxAnchors] anchors a screen. Only with a test SDK key: the caller asks
/// [take] only in Test mode.
class AnchorReport {
  AnchorReport({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const int maxScreens = 50;
  static const int maxAnchors = 100;
  static const Duration minGap = Duration(minutes: 1);

  final DateTime Function() _now;
  final Map<String, Set<String>> _seen = {};
  final Map<String, Set<String>> _sent = {};
  final Map<String, DateTime> _sentAt = {};
  int _fails = 0;
  DateTime? _waitUntil;

  /// The longest wait after failed calls: a minute, doubling after each one, to an hour.
  static const Duration maxWait = Duration(hours: 1);

  /// The anchors laid out on [screen] now. Names of the wrong shape are left out.
  void observe(String screen, Set<String> names) {
    if (screen.isEmpty) return;
    _seen[screen] = {
      for (final name in names)
        if (anchorNamePattern.hasMatch(name)) name,
    };
  }

  /// The body of the next call, or null when no screen is due. The screens in it count as sent: when the call
  /// fails, [failed] puts them back.
  Map<String, Object?>? take({String? appVersion}) {
    final now = _now();
    final wait = _waitUntil;
    if (wait != null && now.isBefore(wait)) return null;
    final due = <Map<String, Object?>>[];
    for (final MapEntry(key: screen, value: names) in _seen.entries) {
      if (due.length == maxScreens) break;
      final sent = _sent[screen];
      if (sent != null && sent.length == names.length && sent.containsAll(names)) continue;
      final at = _sentAt[screen];
      if (at != null && now.difference(at) < minGap) continue;
      final list = (names.toList()..sort()).take(maxAnchors).toList();
      due.add({'screen': screen, 'anchors': list});
      _sent[screen] = names.toSet();
      _sentAt[screen] = now;
    }
    if (due.isEmpty) return null;
    return {
      if (appVersion != null && appVersion.isNotEmpty) 'app_version': appVersion,
      'screens': due,
    };
  }

  /// The call went through: the next one waits only for its screens' minute.
  void succeeded() {
    _fails = 0;
    _waitUntil = null;
  }

  /// The call with [body] didn't go through: its screens are sent again once the wait is over (a minute after the
  /// first failure in a row, doubling after each one, to an hour).
  void failed(Map<String, Object?> body) {
    _fails++;
    final minutes = 1 << (_fails - 1).clamp(0, 6);
    final wait = Duration(minutes: minutes);
    _waitUntil = _now().add(wait > maxWait ? maxWait : wait);
    for (final item in (body['screens'] as List<Object?>? ?? const [])) {
      if (item is Map<String, Object?>) _sent.remove(item['screen']);
    }
  }
}
