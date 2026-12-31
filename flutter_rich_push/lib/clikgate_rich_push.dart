/// Clikgate rich push for Flutter: rich push designs a business's marketing team creates in Clikgate
/// (countdowns, carousels, progress bars, big images with buttons), drawn on the phone by the native rich push
/// add-ons for Android and iOS. An optional add-on to `clikgate_flutter`, which it needs.
///
/// This package draws nothing itself: it brings the native add-ons into the app and passes them what the app's
/// messaging library receives.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// A tap on a rich push, a slide or a button whose signed action opens a Clikgate in-app message or story, one of
/// the app's own actions, or (on iOS) a page of the app: what [ClikgateRichPush.onAction] is given. On Android a page
/// of the app opens through `Clikgate.onDeepLink`; a web page opens in the browser on both, without this.
@immutable
class ClikgateRichPushAction {
  const ClikgateRichPushAction({required this.type, required this.target, this.values = const {}});

  /// `message` (an in-app message or story: [target] is its ID), `custom` (your action: [target] is its key) or, on
  /// iOS, `deep_link` (a page of your app: [target] is its path, as `Clikgate.onDeepLink` would give it; for a push
  /// that was shown plain, the link it came with, which may be a full address of your app).
  final String type;
  final String target;

  /// The action's values, as signed in the design.
  final Map<String, String> values;
}

/// Rich push designs, drawn by the native add-ons.
abstract final class ClikgateRichPush {
  /// The version of this package (pubspec.yaml).
  static const String version = '1.0.0';

  static const MethodChannel _channel = MethodChannel('com.clikgate/rich_push');

  static bool _installed = false;

  /// Makes the app able to draw Clikgate rich push designs. Call it once after `Clikgate.configure`, with your
  /// organisation's public signing keys (`cgpk_…`, the same you give Clikgate Engage): a design is drawn only when
  /// one of them verifies its signature. [appGroup] is the App Group your app shares with its notification
  /// extensions on iOS (null: the `ClikgateAppGroup` entry of your Info.plist). More calls change nothing.
  ///
  /// Returns true when the native add-ons are installed. Returns false, never throws, and changes nothing when they
  /// aren't in this build (an app not rebuilt since the package was added, or a platform without them): phones then
  /// get the plain version of each push.
  static Future<bool> install({required List<String> signingKeys, String? appGroup}) async {
    if (!_installed) {
      _installed = await _call('install', {'signingKeys': signingKeys, 'appGroup': appGroup}) == true;
    }
    return _installed;
  }

  /// Hands a push your messaging library received to the native add-on: call it from your data message handlers,
  /// in the foreground and in the background (with `firebase_messaging`, `onMessage` and the
  /// `onBackgroundMessage` handler, passing `message.data`). It needs no [install] first.
  ///
  /// Returns true when the push is a Clikgate rich push, which the add-on then draws (or its plain version, when the
  /// design can't be drawn); false when it isn't one, so your app handles it as before. Never throws.
  static Future<bool> handleMessage(Map<String, dynamic>? data) async =>
      data != null && data.isNotEmpty && await _call('handle', {'data': data}) == true;

  /// Called on the app's main isolate with each tap on an in-app message, a custom action or, on iOS, a page of the
  /// app (see [ClikgateRichPushAction]), once the app is open. A tap that started the app arrives once you set the
  /// handler (within a minute). Without a handler such a tap just opens the app. Null stops.
  static Future<void> onAction(void Function(ClikgateRichPushAction action)? handler) async {
    _onAction = handler;
    _channel.setMethodCallHandler(handler == null ? null : _received);
    await _call('listen', {'on': handler != null});
  }

  static void Function(ClikgateRichPushAction action)? _onAction;

  static Future<Object?> _received(MethodCall call) async {
    final arguments = call.arguments;
    final handler = _onAction;
    if (call.method != 'action' || handler == null || arguments is! Map) return null;
    final type = arguments['type'], target = arguments['target'], values = arguments['values'];
    if (type is! String || target is! String) return null;
    try {
      handler(ClikgateRichPushAction(
        type: type,
        target: target,
        values: {
          if (values is Map)
            for (final MapEntry(:key, :value) in values.entries)
              if (key is String && value is String) key: value,
        },
      ));
    } catch (_) {
      // An error in the app's handler stays there
    }
    return null;
  }

  /// Forgets an earlier [install], for tests.
  @visibleForTesting
  static void resetForTesting() {
    _installed = false;
    _onAction = null;
    _channel.setMethodCallHandler(null);
  }

  static Future<Object?> _call(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } catch (_) {
      // Not in this build, or the native side failed: the app runs as before
      return null;
    }
  }
}
