/// Clikgate Engage (this add-on) and the Clikgate SDK are two packages with their own versions. Each Engage
/// release works with a range of Clikgate SDK versions: from the one it was built and tested against ([sdkMin])
/// up to, and not including, [sdkBelow]. pub keeps an app inside that range. Where it couldn't (the app overrides
/// the version), Engage doesn't start: one line in the log says which versions it needs, and nothing else
/// happens. The app is never broken by it.
abstract final class Compatibility {
  /// This add-on's version (the one in pubspec.yaml).
  static const String engage = '3.0.0';

  /// The oldest Clikgate SDK (`clikgate_flutter`) this release works with, and the first one it doesn't.
  static const String sdkMin = '2.1.8';
  static const String sdkBelow = '3.0.0';

  /// Null when this add-on works with the Clikgate SDK [version]; else the one line for the log.
  static String? problem(String version) {
    if (before(version, sdkMin)) {
      return 'Clikgate Engage $engage needs Clikgate SDK $sdkMin or later; this app has $version. In-app messages are off.';
    }
    if (!before(version, sdkBelow)) {
      return 'Clikgate Engage $engage works with Clikgate SDK versions before $sdkBelow; this app has $version. '
          'Update Clikgate Engage. In-app messages are off.';
    }
    return null;
  }

  /// True when the Clikgate SDK [version] is older than this add-on needs.
  static bool tooOld(String version) => before(version, sdkMin);

  /// True when version [a] comes before version [b], number by number. A version that can't be read comes
  /// before none, and none comes before it: with such a version the add-on doesn't start.
  static bool before(String a, String b) {
    final x = _numbers(a);
    final y = _numbers(b);
    if (x == null || y == null) return false;
    for (var i = 0; i < 4; i++) {
      if (x[i] != y[i]) return x[i] < y[i];
    }
    return false;
  }

  /// The numbers of a version: up to four, separated by dots, before any `-` or `+` (`3.2.0-beta.1` reads as
  /// 3.2.0, and 3.2 as 3.2.0). Null for anything else.
  static List<int>? _numbers(String version) {
    final match = RegExp(r'^(\d{1,6})(?:\.(\d{1,6}))?(?:\.(\d{1,6}))?(?:\.(\d{1,6}))?(?:[-+].*)?$').firstMatch(version);
    if (match == null) return null;
    return [for (var i = 1; i <= 4; i++) int.parse(match.group(i) ?? '0')];
  }
}
