/// One step of "Check my setup" and whether it passed on this phone.
///
/// The steps, in the order they come: `sdk_version` (the Clikgate SDK is a version this add-on works with),
/// `theme` (the app gave its colours), `overlay_host` (`ClikgateMessagesHost` is in the app),
/// `navigator_observer` (`ClikgateMessages.observer` is given to the app's navigator), `places` (a
/// `ClikgatePlace` has been on screen), `screens` (a screen has been named), `paths` (a path handler is set, and
/// every button on this phone that opens a page of the app can open it), `custom_actions` (every custom action
/// those buttons run is registered), `signing_keys` (a signing key for this build's mode is built in),
/// `languages` (the app gave its languages), `language_switch` (messages are in the language the app is in
/// now) and, only when a message on this phone has a referral invite button, `referral_invite` (the app gave
/// the way to the share sheet with `ClikgateMessages.onReferralInvite`). Before the organisation has published a message the add-on is still asleep, and the steps are
/// `sdk_version`, `activated` (false), `overlay_host` and `navigator_observer`.
class ClikgateSetupStep {
  const ClikgateSetupStep(this.name, this.passed);

  final String name;
  final bool passed;

  @override
  String toString() => '$name: ${passed ? 'passed' : 'failed'}';
}
