import 'package:flutter/widgets.dart';

import '../safety/clock.dart';
import '../safety/guard.dart';

/// What the phone and the app are doing around the messages: whether the app is in front, memory warnings, and
/// the settings for motion and screen readers. One observer for the whole add-on; whoever depends on any of it
/// listens here and looks again when told. Nothing here keeps a widget alive.
class Ambient with WidgetsBindingObserver {
  /// The app is in front (not in the background, not behind the system's own screens).
  bool inFront = true;

  final List<void Function()> _listeners = [];
  void Function()? _onFront;

  /// Told each time the app leaves the front.
  void Function()? onAway;

  /// Told when the phone's own languages change.
  void Function()? onLocales;
  bool _started = false;

  /// Starts observing. [onFront] is called each time the app comes back to the front.
  void start(void Function() onFront) {
    if (_started) return;
    _started = true;
    _onFront = onFront;
    final binding = WidgetsFlutterBinding.ensureInitialized();
    binding.addObserver(this);
    final state = binding.lifecycleState;
    // No state reported yet: in front only with a screen to draw on (an engine started headless, or warmed up with
    // no screen, is away until its first resumed)
    final view = binding.platformDispatcher.implicitView;
    inFront = state == null ? view != null && !view.physicalSize.isEmpty : state == AppLifecycleState.resumed;
    if (!inFront) MsgClock.freeze();
  }

  void stop() {
    if (!_started) return;
    _started = false;
    WidgetsBinding.instance.removeObserver(this);
    _listeners.clear();
  }

  /// How many are listening (the leak checks in the tests read this).
  int get listening => _listeners.length;

  void listen(void Function() listener) => _listeners.add(listener);
  void unlisten(void Function() listener) => _listeners.remove(listener);

  /// Tells everyone to look again.
  void changed() {
    for (final listener in List.of(_listeners)) {
      Guard.call(GuardSite.lifecycle, null, listener);
    }
  }

  /// Animations are switched off on this phone: nothing of a message moves by itself.
  static bool get stillness => WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;

  /// A screen reader (or switch access) is on: a carousel never moves by itself.
  static bool get screenReader => WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.accessibleNavigation;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    Guard.call(GuardSite.lifecycle, null, () {
      final front = state == AppLifecycleState.resumed;
      if (front == inFront) return;
      inFront = front;
      // The add-on's clock stands still while the app is away: that time is never held against a message
      if (front) {
        MsgClock.thaw();
        _onFront?.call();
      } else {
        MsgClock.freeze();
        onAway?.call();
      }
      changed();
    });
  }

  @override
  void didHaveMemoryPressure() {
    // In front the person loses a message, and it is said; in the background nothing was on show
    Guard.call(GuardSite.lifecycle, null, () => Safety.lowMemory(report: inFront));
  }

  @override
  void didChangeAccessibilityFeatures() => changed();

  @override
  void didChangeLocales(List<Locale>? locales) {
    final listener = onLocales;
    if (listener != null) Guard.call(GuardSite.lifecycle, null, listener);
  }
}
