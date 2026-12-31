// ignore_for_file: implementation_imports
import 'package:clikgate_engage/src/runtime/runtime.dart' show MessagesRuntime;

import 'guidance_runtime.dart';

/// Guidance for Clikgate Engage: tooltips, spotlights and coach marks beside the widgets marked with
/// `ClikgateAnchor`.
abstract final class ClikgateGuidance {
  /// The version of this package (pubspec.yaml): always the version of `clikgate_engage` it needs.
  static const String version = '3.2.0';

  /// Turns guidance on. Call it once, after `ClikgateMessages.configure`, for example in `main()`. It shows
  /// guidance only while Clikgate Engage shows in-app messages, with the same signing keys, limits and events.
  /// Calling it again does nothing.
  static void install() {
    final runtime = GuidanceRuntime.current ??= GuidanceRuntime(MessagesRuntime.instance);
    runtime
      ..version = version
      ..start();
  }
}
