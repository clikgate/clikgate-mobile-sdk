import 'dart:developer' as developer;

/// The package's only way to write to the log. Lines carry internal ids, steps and reason codes: never message
/// text, values, language codes, addresses, keys or anything about a person.
abstract final class MsgLog {
  static const bool _release = bool.fromEnvironment('dart.vm.product');

  /// False in a release build. A debug line is written as `if (MsgLog.on) MsgLog.d(...)`, so that in a release
  /// build neither the call nor the words of the line are in the app at all.
  static const bool on = !_release;

  /// Tests read what was logged here; null otherwise.
  static void Function(String line)? sink;

  /// The debug log: on in debug builds once the app asks for it, never in release builds (the whole call is
  /// compiled out there).
  static bool debugOn = false;

  /// Why a message did or didn't show, for a developer. Debug builds only.
  static void d(String line) {
    if (_release) return;
    final s = sink;
    if (s != null) {
      s(line);
    } else if (debugOn) {
      developer.log(line, name: 'ClikgateEngage');
    }
  }

  /// Writes a line to the phone's own log in every kind of build (the add-on's native side does it); set when
  /// the add-on starts.
  static void Function(String line)? out;

  /// One fixed line in every kind of build: the add-on didn't start, or paused itself.
  static void w(String line) {
    final s = sink;
    if (s != null) return s(line);
    developer.log(line, name: 'ClikgateEngage', level: 900);
    try {
      out?.call(line);
    } catch (_) {
      // A line that couldn't be written is not worth more
    }
  }

  /// A guarded step failed: the step, the reason code and the kind of error (its class, never its text).
  static void failure(String site, String code, Object error) {
    if (_release) return;
    d('$site failed ($code): ${error.runtimeType}');
  }
}
