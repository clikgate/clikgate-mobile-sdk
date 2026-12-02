/// What a call to Clikgate's SDK API is made with. Exactly these, taken one by one from the Clikgate SDK: the
/// customer's identity token and customer ID, which the SDK also holds, are never read here, so no in-app call
/// can carry them.
class CoreContext {
  const CoreContext({
    required this.apiBaseUrl,
    required this.sdkKey,
    required this.sdkVersion,
    required this.installationId,
    this.nativeSdkVersion,
  });

  final String apiBaseUrl;
  final String sdkKey;

  /// `flutter/2.1.8`, as the SDK's own calls say it; and the native SDK's beneath it.
  final String sdkVersion;
  final String? nativeSdkVersion;
  final String installationId;

  /// `live` or `test`: the mode of the app's SDK key. Live and Test never mix.
  String get mode => sdkKey.startsWith('cg_sdk_test_') ? 'test' : 'live';
}

/// Everything the add-on asks of the Clikgate SDK. The SDK is used only through what it already offers, so it is
/// the same package with or without this add-on. Replaced in tests.
abstract class CoreAccess {
  /// The Clikgate SDK's own version as it is in this app.
  String get sdkVersion;

  /// The SDK's cached configuration says in-app messages are on for this app's SDK key: the organisation has
  /// published a message in the key's mode and nothing has switched messages off. A read of what the SDK
  /// already holds: no network call. False when it can't be asked.
  Future<bool> featureOn();

  /// What an in-app call needs; null when the SDK says no call may be made (not set up, opted out, consent not
  /// given, the SDK key refused).
  Future<CoreContext?> context();

  /// The server said messages are off: the SDK treats the feature as off until its next configuration.
  void reportOff();

  /// What the SDK remembers of the Clikgate link that brought the person to the app last (`cg_click_id`,
  /// `cg_link_id`): a read of what it already holds, no network call. Empty when no link did, or it can't be
  /// asked.
  Future<Map<String, String>> attribution();
}
