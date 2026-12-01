import 'dart:async';

import '../gate/host.dart';
import '../trust/actions.dart';
import '../trust/addresses.dart';

/// Opens what a checked action names: a page of the app, a link on the app's own scheme, a web page. This is
/// the only way an address ever leaves the add-on, and it only takes a [SafeAction]: the placeholders are
/// filled through [SafeAction.resolved], which checks the filled address again, and nothing else is opened.
///
/// - **A page of the app, by its path:** handed to the handler the app gave the add-on ([onPath]). When the app
///   registered its paths ([paths]) and this one matches none of them, this app version doesn't know the page:
///   the button's fallback opens instead. With no paths registered, every path goes to the handler. With no
///   handler, the fallback opens.
/// - **A link on the app's own scheme:** opened inside this app and nowhere else: it is read as the page it
///   names and handed to the same handler. It never goes through the system, where another app that claims
///   the same scheme could take it.
/// - **A web page:** `https` only, in the in-app browser or the phone's browser.
///
/// Whatever doesn't open leaves its place to the fallback the message signed with it.
class Opener {
  Opener(this.host);

  final HostPlatform host;

  /// The app's own handler for a page named by its path, with what a Clikgate link hands the app besides it.
  /// Null: the app gave none. False from it means the app didn't take the path.
  FutureOr<bool> Function(String path, Map<String, String> data)? onPath;

  /// The paths the app registered, as patterns (`/product/:id`, `/offers/*`). Empty: it registered none.
  List<String> paths = const [];

  /// Opens what [action] names, or what stands behind it. True when something took it; false also for an
  /// action that opens no address (another message, a custom action, close), which is its caller's to do.
  ///
  /// When the app's own handler throws, the page counts as not opened and the fallback is tried; the error is
  /// then thrown on to the caller, because it is the app's and the app must hear of it.
  Future<bool> open(SafeAction action, Map<String, String> values) async {
    final address = action.resolved(values);
    var opened = false;
    Object? error;
    StackTrace? stack;
    if (address != null) {
      switch (action.kind) {
        case ActionKind.appPath:
        case ActionKind.appLink:
          final handler = onPath;
          final path = action.kind == ActionKind.appPath ? address : _page(address);
          if (path != null && handler != null && (paths.isEmpty || AppPaths.known(path, paths))) {
            try {
              opened = await handler(path, action.filled(values));
            } catch (thrown, trace) {
              error = thrown;
              stack = trace;
            }
          }
        case ActionKind.web:
          opened = await host.open(action.inApp ? OpenHow.inApp : OpenHow.browser, address);
        default:
          return false;
      }
    }
    final fallback = action.fallback;
    if (!opened && fallback != null) opened = await open(fallback, values);
    if (error != null) Error.throwWithStackTrace(error, stack ?? StackTrace.current);
    return opened;
  }

  /// The page a link on the app's own scheme names: `myapp://offers/summer?c=1` is `/offers/summer?c=1`.
  static String? _page(String link) {
    final read = Address.appLink(link);
    if (read == null) return null;
    final query = read.query;
    return query == null ? read.path : '${read.path}?$query';
  }
}
