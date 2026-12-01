import 'package:flutter/widgets.dart';

import '../safety/clock.dart';
import '../safety/guard.dart';

/// Follows the app's navigator: which page is on top. A pop-up message is not a page of the app's (it is never
/// pushed onto the app's navigator), so to hear the phone's Back it asks the page on top not to leave while the
/// pop-up is up, the way a `PopScope` on that page would: Back, also the predictive back gesture, then closes
/// the pop-up and the page stays.
class RouteWatch extends NavigatorObserver {
  Route<dynamic>? _top;

  /// Told when another page is on top.
  void Function()? onChanged;

  /// Told the page on top, for whoever names screens.
  void Function(Route<dynamic>? top)? onTop;

  Route<dynamic>? get top => _top;

  void _set(Route<dynamic>? route) {
    if (identical(route, _top)) return;
    _top = route;
    Guard.call(GuardSite.callback, null, () {
      onChanged?.call();
      onTop?.call(route);
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(route);

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _set(previousRoute);

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (identical(route, _top)) _set(previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (identical(oldRoute, _top)) _set(newRoute);
  }
}

/// What a page is given while a pop-up is up over it: it may not leave, and Back is the pop-up's.
class BackEntry extends PopEntry<Object?> {
  BackEntry(this._onBack);

  void Function()? _onBack;

  @override
  final ValueNotifier<bool> canPopNotifier = ValueNotifier<bool>(false);

  /// The pop-up is gone: the page may leave again, and Back is the app's.
  void done() {
    _onBack = null;
    canPopNotifier.value = true;
  }

  @override
  void onPopInvokedWithResult(bool didPop, Object? result) {
    final back = _onBack;
    if (!didPop && back != null) Guard.call(GuardSite.callback, null, back);
  }
}
