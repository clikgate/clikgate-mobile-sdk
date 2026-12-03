import 'package:clikgate_flutter/clikgate_flutter.dart';

import 'core.dart';

/// [CoreAccess] over the Clikgate SDK's own public calls.
class RealCore implements CoreAccess {
  const RealCore();

  /// The feature switch in the SDK's configuration. Missing (an older server) counts as off.
  static const String feature = 'inapp_messages';

  @override
  String get sdkVersion => Clikgate.pluginVersion;

  @override
  Future<bool> featureOn() async {
    try {
      return await Clikgate.isFeatureEnabled(feature);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<CoreContext?> context() async {
    try {
      final ctx = await Clikgate.getRequestContext();
      if (ctx.sdkKey.isEmpty || ctx.installationId.isEmpty) return null;
      return CoreContext(
        apiBaseUrl: ctx.apiBaseUrl,
        sdkKey: ctx.sdkKey,
        sdkVersion: ctx.sdkVersion,
        nativeSdkVersion: ctx.nativeSdkVersion,
        installationId: ctx.installationId,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  void reportOff() {
    Clikgate.reportServerError('feature_disabled', feature: feature).catchError((Object _) {});
  }

  @override
  Future<Map<String, String>> attribution() async {
    try {
      return await Clikgate.attributionMetadata();
    } catch (_) {
      return const {};
    }
  }

}
