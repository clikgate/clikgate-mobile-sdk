import 'package:flutter/widgets.dart';

import '../host/back.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import 'contracts.dart';

/// Which of the app's screens is in front, as the app named it.
///
/// A name comes from the page on top of the app's navigator (its route's name) or from `setScreen`, whichever
/// is newer. A name given by `setScreen` belongs to the page that was on top when it was given, so coming back
/// to that page brings its name back without another call. A name is the app's own word for a screen, at most
/// 100 characters; what follows a `?` or `#` in a route's name is a value, never part of a name, and is left
/// out. The name `/` (the first page of most apps) doesn't count as the app naming its pages.
class ScreensFeature implements ScreensPart {
  static const int maxSeen = 500;
  static const int maxPlaces = 200;

  final Expando<String> _given = Expando();
  final Set<String> _seen = {};
  final Map<String, String> _places = {};
  RouteWatch? _routes;
  Route<dynamic>? _top;
  String? _screen;
  String? _told;

  /// A name given before any page was known: it goes to the page on top once one is.
  String? _loose;
  bool _named = false;
  void Function(String name)? _onScreen;

  /// Told when a screen is seen for the first time or a place for the first time: what the app reports about
  /// itself has changed.
  void Function()? onNew;

  /// Told each time another page is on top, after [screen] and [frontUnnamed] follow it: a pop-up waiting for a
  /// page without a name to leave may come now, also when the screen it reveals is the one told last.
  void Function()? onFront;

  @override
  String? get screen => _screen;

  @override
  bool get frontUnnamed => _screen == null && _named && _top != null;

  @override
  set onScreen(void Function(String name)? listener) => _onScreen = listener;

  @override
  List<String> get seen => List.unmodifiable(_seen);

  @override
  Map<String, String> get places => Map.unmodifiable(_places);

  @override
  void setScreen(String? name) => Guard.call(GuardSite.callback, null, () {
        final clean = _clean(name);
        // A name that isn't one is left out; null takes the app's word back
        if (name != null && clean == null) return;
        final top = _top;
        if (top == null) {
          _loose = clean;
        } else {
          _given[top] = clean;
        }
        _show(clean ?? (top == null ? null : _clean(top.settings.name, true)));
      });

  @override
  void attach(RouteWatch routes) => Guard.call(GuardSite.callback, null, () {
        _routes?.onTop = null;
        _routes = routes;
        routes.onTop = _onTop;
        final top = routes.top;
        if (top == null) return;
        final loose = _loose;
        if (loose != null) _given[top] = loose;
        _loose = null;
        _onTop(top);
      });

  void _onTop(Route<dynamic>? route) => Guard.call(GuardSite.callback, null, () {
        _top = route;
        _show(route == null ? _loose : (_given[route] ?? _clean(route.settings.name, true)));
        final listener = onFront;
        if (listener != null) Guard.call(GuardSite.callback, null, listener);
      });

  void _show(String? name) {
    _screen = name;
    if (name == null) return;
    if (name != '/') _named = true;
    if (_seen.length < maxSeen && _seen.add(name)) _changed();
    if (name == _told) return;
    _told = name;
    final listener = _onScreen;
    if (listener != null) Guard.call(GuardSite.callback, null, () => listener(name));
  }

  @override
  void placeSeen(String placeKey) => Guard.call(GuardSite.callback, null, () {
        if (_places.length >= maxPlaces || _places.containsKey(placeKey)) return;
        _places[placeKey] = _screen ?? '';
        _changed();
      });

  void _changed() {
    final listener = onNew;
    if (listener != null) Guard.call(GuardSite.callback, null, listener);
  }

  /// [name] trimmed, when it is one: 1 to 100 characters. For a route's name ([route]) without what follows a
  /// `?` or `#`.
  static String? _clean(String? name, [bool route = false]) {
    if (name == null) return null;
    var text = name;
    if (route) {
      final cut = text.indexOf(RegExp('[?#]'));
      if (cut >= 0) text = text.substring(0, cut);
    }
    text = text.trim();
    return text.isEmpty || text.length > 100 ? null : text;
  }
}
