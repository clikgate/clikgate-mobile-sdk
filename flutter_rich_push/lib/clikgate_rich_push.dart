/// Clikgate rich push for Flutter: rich push designs a business's marketing team creates in Clikgate
/// (countdowns, carousels, progress bars, big images with buttons), drawn on the phone by the native rich push
/// add-ons for Android and iOS. An optional add-on to `clikgate_flutter`, which it needs.
///
/// This package draws nothing itself: it brings the native add-ons into the app and passes them what the app's
/// messaging library receives.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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

  /// Forgets an earlier [install], for tests.
  @visibleForTesting
  static void resetForTesting() => _installed = false;

  static Future<Object?> _call(String method, [Map<String, Object?>? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } catch (_) {
      // Not in this build, or the native side failed: the app runs as before
      return null;
    }
  }
}
