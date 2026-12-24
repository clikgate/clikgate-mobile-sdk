## 2.3.0: https only, state out of backups, where a link open came from

- **`apiBaseUrl` must be https.** In a release build the Engage helpers throw `invalid_argument` for any other
  address (plain `http` only to this device itself: `localhost`, `127.0.0.1`, `[::1]`), and the native SDKs use the
  default address instead. Debug and profile builds may still use plain `http`, for a local backend.
- **Android: where a link open came from.** With a link that opens the app, the native SDK tells Clikgate what the
  intent says about the open (the package name of the app that sent the link or the host of the web page, which is
  a claim by the sending app; whether a browser may send such an intent; on Android 15 and later the app that
  started the activity, when Android names it), so that a link another app fires at yours can be told from one a
  person tapped. Nothing to call, nothing changes in what your app receives, nothing is sent while tracking is off
  or without consent. It needs Clikgate API 1.10.0 or later. If your privacy notice or Play's Data safety form
  lists what your app shares, add it (see `docs/PRIVACY.md`).
- **Android: state is kept out of backups.** The native SDK's state and event database move to the app's no-backup
  folder on the first launch after the update; nothing to do.
- **iOS: no redirect is followed** by the SDK's calls, and the privacy manifest the plugin carries now lists
  advertising data (the AdServices attribution token and ad click IDs sent once with the install). **If your app's
  App Store privacy label doesn't list advertising data yet, add it.**
- However long an answer asks the SDK to wait, it waits a quarter of an hour at most.
- `dart run clikgate_flutter:setup` runs setup command 2.3.0. Native SDKs 2.3.0 (the iOS SDK inside the plugin's
  pod, `com.clikgate:clikgate-android:2.3.0` on Android). Nothing removed or renamed.

## 2.2.0: Pushes Clikgate sends for your flows

- iOS with CocoaPods: the plugin's pod now carries the native Clikgate iOS SDK, at the version the plugin is released
  with, instead of depending on the `Clikgate` pod (CocoaPods' public pod repository no longer takes new versions).
  Nothing to do for most apps; remove a `pod 'Clikgate'` line from the Podfile if you added one. Native code in
  Runner that calls the SDK imports `clikgate_flutter` with CocoaPods (`Clikgate` with Swift Package Manager; see
  the iOS setup guide for one import that builds with both).
- New `Clikgate.setPushOptOut(bool)` and `Clikgate.handlePushOpened(data)` (pass `RemoteMessage.data` of an opened
  push; true for a Clikgate flow push). The native SDKs send the push token only while the app uses device tokens,
  with the notification permission and the opt-out, and report opens. On Android, taps on pushes the system showed
  are reported without a call, and each push is reported once even when it is also passed to `handlePushOpened`.
  `ClikgateFake` records both (`pushOptOut`, `openedPushes`). Nothing to add to the app on iOS, with CocoaPods or
  Swift Package Manager: the plugin brings the native SDK's push module.
- `handlePushOpened` and `setPushOptOut` never throw (false for an open that can't be passed on), so a bare
  `onMessageOpenedApp.listen` leaves no unhandled error. An open passed before `configure` (on iOS the plugin can't
  take it yet) is kept, the latest one, and reported right after `configure`.
- `dart run clikgate_flutter:setup` runs setup command 2.2.0. Native SDKs 2.2.0. Nothing removed or renamed.

## 2.1.8: Default referral programme, "already referred"

- iOS with CocoaPods uses the Clikgate pod 2.1.7: CocoaPods takes no new versions since 2 December 2026, so the iOS SDK 2.1.8 is published only through Swift Package Manager. On iOS the referral links saved from `identifyUser`, `createLink()` without a programme ID and `winningReferralId` need the iOS SDK 2.1.8, which a later version of this package brings without CocoaPods; everything else in this release works on both.
- `engage.referrals.myLink` never makes the app wait, even the first time: `Clikgate.identifyUser` now brings the signed-in customer's referral links with its answer (servers that send them) and the native SDK saves them on the phone, under each programme ID and, for the default programme, under the key `createLink()` without a programme ID uses. A `myLink` call made while that identify is on its way waits for it instead of sending a request of its own. A link that still isn't saved, and the background refresh (at most once a minute), use the lighter link read without counts. With a verified identity, the identify answer replaces the saved links, so links removed on the server go away; an answer for an unverified identity only adds links. `createLink` with a saved link answers at once and refreshes it the same way (a read, at most once a minute). `myStats` is unchanged. `ClikgateFake` answers the link read too.
- `engage.referrals.createLink()` takes an optional `programId`. Without it, the link is for the app's default referral programme, or the organisation's default when the app has none of its own, so an app can share referral links with no programme ID in its code. That link is saved on the phone under its own key and never mixed with the link of a programme named by ID. `myStats` and `myLink` still need a `programId`: the stats read names one programme.
- New error codes `ClikgateEngageErrors.noDestination` (409: the organisation has no website or app yet, so a link has nowhere to send people) and `ClikgateEngageErrors.planFeatureUnavailable` (403: the organisation's plan doesn't include referrals; `feature` is `referrals`). `program_not_found` when there is no default programme.
- `Referral` has `winningReferralId`, `isAlreadyReferred` and `Referral.statusAlreadyReferred`. A new user is credited in one programme only: a later link or code from another programme is recorded as `already_referred` (final, never qualifies). `Clikgate.referrals.applyCode` returns it as a `Referral` with that status (not an exception), and `referredBy`, deep links and Engage `codes.redeem` carry it too, so the app can say "You were already invited by someone else". Typing a code twice in the same programme still throws `already_referred`. Native SDKs 2.1.8. Nothing removed or renamed.

## 2.1.7: myStats without waiting, new myLink

- `engage.referrals.myStats` no longer waits for the first install or a pending `identifyUser`: when a customer ID and identity token are stored it is sent at once with the `Clikgate-Customer-User-Id` header (percent-encoded UTF-8) and the server answers from the token. Without a token it waits as before. If the server answers `installation_unknown` or `not_identified` (an older server, or the install still on its way) it is retried once the old way. Other Engage calls are unchanged.
- New `engage.referrals.myLink(programId: ...)`: the user's code and share links (`ReferralLink`), returned at once from the phone after the first time, with no network and no waiting, then refreshed in the background at most once a minute. Use it for share buttons; `myStats` has the live counts. The first time it reads the stats once and saves the link; `myStats` saves it too. Links are kept per signed-in customer. `not_identified` before `identifyUser`, at once.
- The `getRequestContext` platform call takes an optional `wait: false` (internal; `Clikgate.getRequestContext()` is unchanged). Native SDKs 2.1.7. Nothing removed or renamed.

## 2.1.6: Installation header

- New `Clikgate.getInstallationHeader()` (never throws): the `Clikgate-Installation` header for your own server, value `<app ID>:<installation ID>`, as a `ClikgateInstallationHeader` (`name`, `value`), or `null` in the same cases as `getInstallationId()` and while the app ID isn't known yet. Send it with the sign-in request and signed-in requests to your own server only, over HTTPS. Native SDKs 2.1.6, where on iOS each app now has its own Keychain item, so two apps of one team never share an installation ID.
- New test fake, `package:clikgate_flutter/testing.dart`: `ClikgateFake.install()` in a widget test answers the core plugin and the Engage features (their HTTP calls too), records every call (`goals`, `identifyCalls`, `appliedCodes`, `shares`, `engageRequests`) and pushes deep links with `pushDeepLink`. Tests only; your app's code never imports it. The plugin now lists `flutter_test` (an SDK package your app already has for its tests) as a dependency for this library.
- Docs: the Engage features call the Clikgate API from Dart (only the core runs natively), and `identifyUser` returns nothing about the result on any platform (debug builds log why a token didn't verify).
- Cancelling a `Clikgate.onDeepLink` or `onBrowserHandoff` subscription and awaiting it inside a `testWidgets` body no longer hangs the test.
- `dart run clikgate_flutter:setup` runs setup command 2.1.6, which also has the 2.1.5 changes below (2.1.5 wasn't published on its own). Nothing removed or renamed.

## 2.1.5: Setup command 2.1.5

- `dart run clikgate_flutter:setup` runs setup command 2.1.5: it asks for your website and prints your app's download link (`https://<your link subdomain>/download`). The plugin itself is unchanged (native SDKs 2.1.3).

## 2.1.4: Setup command 2.1.4

- `dart run clikgate_flutter:setup` runs setup command 2.1.4: it sets up the URI scheme and the App Store ID for you, and retries dropped connections to Clikgate. The plugin itself is unchanged (native SDKs 2.1.3).

## 2.1.3: Package contact

- The package contact is now dev@clikgate.com. Code comments tidied. No behaviour change (native SDKs 2.1.3).

## 2.1.2: Free plan link domain is ciz.ng

- The Free plan's shared link domain is now `ciz.ng` (it was `clk.ng`, which Clikgate never put live). Links on
  `ciz.ng` that aren't this app's open in the browser, the same as `ciz.to` and `dev.ciz.to`.
  Nothing else changes (native SDKs 2.1.2).

## 2.1.0 (unreleased): Engage is part of the plugin

- **The `clikgate_engage` package is merged into `clikgate_flutter`.** Import the Engage features with
  `import 'package:clikgate_flutter/engage.dart';` (same API: `ClikgateEngage`, `ShareApp`, models). The share menu
  channel is registered by this plugin. New dependencies: `http`, `meta`. `share.system` and `share.whatsApp` use the
  plugin's own native side (Android `ACTION_SEND` chooser / `ACTION_VIEW`, iOS `UIActivityViewController` /
  `UIApplication.open`), so the plugin does **not** depend on `share_plus` or `url_launcher` and apps keep any version
  of them (same results and errors as before: `share_unavailable`, `whatsApp` → share sheet returning `false`).
- Requires the native SDKs 2.1.0 (which contain the native Engage features).
- **Automatic push token for uninstall tracking.** `Clikgate.configure(automaticPushToken: true)` (default) is
  passed to both native SDKs: when uninstall tracking is on in the dashboard (and tracking and consent allow it)
  they get a push token without asking for notification permission (iOS registers for remote notifications;
  Android fetches the FCM token when Firebase Messaging is in the app). On iOS the plugin, already an application
  delegate, now forwards `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` to the native SDK, so
  apps need no AppDelegate code (no swizzling; `firebase_messaging` gets the same callback and keeps working). Once
  Dart passes its own token with `setPushToken`, that one wins and the plugin stops forwarding the APNs token.
  Info.plist `ClikgateForwardAPNsToken` is no longer needed (still honoured). iOS needs the Push Notifications
  capability (`npx @clikgate/setup` adds it). `automaticPushToken: false` leaves push registration to the app.
- **Setup command without Node.js.** After `flutter pub add clikgate_flutter`, run `dart run clikgate_flutter`
  (also `dart run clikgate_flutter:setup`) to set Clikgate up, and `dart run clikgate_flutter:doctor` to check it.
  It runs the same program as `npx @clikgate/setup` (2.1.0): the first run downloads the build for your computer
  once from the `setup-v2.1.0` GitHub release (macOS, Linux and Windows; about 41 MB, up to 55 MB on Linux and
  Windows), checks the SHA-256 of the download and of the unpacked program against the checksums in this package,
  and caches it in `~/.clikgate/setup/` (Windows `%LOCALAPPDATA%\clikgate\setup\`). Nothing runs if a checksum
  doesn't match. Its messages and `--help` name `dart run clikgate_flutter` (and `dart run clikgate_flutter:doctor`)
  instead of npx. New dependency: `crypto`. No change to the plugin's API.


## 2.1.1 (unreleased): Existing users

- **Existing users.** The first `/install` now says how and when the app arrived on the phone, so
  Clikgate can tell people who had the app before your first release with Clikgate ("existing users, now tracked")
  from new installs. Existing users are never attributed and don't count as installs; their goals, uninstalls,
  identify, referrals as referrers and deep links work as before. (native SDKs 2.1.1).
- **Added:** `Clikgate.configure(existingUser:, debugPlatformInstalledAt:)`, `ClikgateAttribution.isExistingUser`, and
  `ExistingUserException` (a `ClikgateException` with code `existing_user`) from `referrals.applyCode`.
- **Added (Engage):** `referrals.createLink` answers with the link the native SDK saved for the signed-in customer
  (offline too) and refreshes it in the background; links are prepared after `identifyUser()` once Engage is used.

## 2.0.0 (unreleased): one method, `goal()`; installation ID

**Breaking: `track()` was removed in favour of `goal()`.** `goal()` is now the only method for anything that happens in the app; names arrive in the dashboard's "Seen from your app and website" and count once they are ticked. This is the first public release: nothing was published before, so no public version ever had `track()`. It also carries every unreleased section below.

- Requires the native SDKs 2.0.0 (Android default dependency and the iOS pod / Swift package constraint).
- **Requires Xcode 26 or newer to build** (App Store submissions need the iOS 26 SDK). Devices from iOS 13 are still supported.

- **Removed:** `Clikgate.track(...)`, `ClikgateMoney` and the `track` channel method. `goal()` is the only method; names count once they are ticked in the dashboard.
- **Removed:** `enableFirebaseForwarding(mirrorEvents:, eventNameMap:)`.
- **Added:** `GoalStatus.received` (`not_counted_yet`, `goal_archived`): stored, not counted; a success.
- **Added (docs):** `GoalStatus.refused` with reason `unknown_goal` (a name that isn't set up while the organisation accepts only set-up goals) or `goal_archived`: final, never retried. The native SDKs decide and log; the plugin passes the result through.
- **Added:** `await Clikgate.getInstallationId()` (channel method `getInstallationId`), from the native SDKs; null when tracking is off. Guide: https://clikgate.com/docs/identify-users

## 1.5.1 (unreleased): one tap is one click, X click ids

Nothing has been published yet: this patch also carries everything under "Unreleased" below.

- Requires the native SDKs 1.5.1 (Android default dependency and the iOS pod / Swift package constraint).
- From the native SDKs: a first-launch link that already matched on `/install` is no longer resolved a second time
  (one tap is one click); opens send the URL and the redirect's `cg_click_id` unchanged with the installation ID;
  X `twclid` reaches Clikgate unchanged, like `li_fat_id`. Dart tests added. No Dart API change.

## Unreleased: one `goal()` method, Payment goals and enums

- **Deep link check for "See it live" (test mode and the debug view).** From the native SDKs: when a Clikgate
  deep link is handed to the app, the path it handled is reported (`deeplink_handled`), only with a test SDK key or
  while the dashboard's debug view is open; the query is removed and ID, email and phone segments become `:id` on
  the device. Never an app event, never counted. Your `onDeepLink` result is unchanged. No Dart API change.

- **Apple Ads token and LinkedIn / Snap click ids.** From the native SDKs: on iOS the Apple Ads
  (AdServices) token is requested when the install is sent (after consent when it is required) and never kept on
  the device; LinkedIn `li_fat_id` and Snap `ScCid` in Clikgate links reach Clikgate unchanged. No Dart API change.

- **Password and country-restricted links on app opens.** The native SDKs open a password link's page
  in the system browser (nothing reaches `onDeepLink`) and deliver a link blocked for the visitor's country with
  the new `ClikgateDeepLink.blockMessage` (no path, click or link; show the text, don't route). Channel deep-link
  map key `blockMessage`.

- **identifyUser() replaces identify(); goals take a label.**
- **Breaking:** `identify()` is removed. `Clikgate.identifyUser(label:, customerId:, identityToken:)` takes an optional `label` (what your team sees instead of the click ID; 1-80 characters, `""` clears it; Growth and up), `customerId` (leave it out to keep the stored one; null clears it) and `identityToken`. With nothing to send it does nothing.
- `goal()` takes `label` too. `isFirst` is unchanged.
- Private mode: the customer ID and token are dropped on the device as before; labels are sent only when the organisation allows labels in private mode (config `allow_labels`), else dropped with one debug warning. A `label_ignored: "plan"` answer logs one debug warning. Channel method `identify` is now `identifyUser`.

- **Breaking: `Clikgate.payment()` is removed** (and the `payment` channel method). Report a payment with
  `goal()` on a Payment goal instead: `Clikgate.goal('purchase', reference: 'T123456', provider:
  ClikgateProvider.paystack)`. Nothing that used `payment()` was released.
- **Breaking: `Clikgate.goal()` returns `Future<GoalResult>`** (was `Future<void>`) and never throws:
  `status` is `GoalStatus.counted`, `waiting` (a Payment goal waiting for its confirmation from your payment
  provider or server) or `refused`, with a `reason` code; also `goalKind` (`GoalKind.standard` /
  `GoalKind.payment`) and `valueIgnored`. An invalid key, value, currency or reference completes as `refused`
  with reason `invalid_argument` instead of throwing. The future completes once Clikgate has answered (offline,
  the goal stays queued until it is sent).
- New `provider` parameter and `ClikgateProvider` (the payment providers Clikgate knows, plus
  `ClikgateProvider.fromString('…')` for providers added later; the server checks them). The goal's kind
  is never sent: it lives in the goal's settings.
- Test mode (a `cg_sdk_test_` key): the native SDKs log one line when a goal is waiting for its payment
  confirmation and when a value was ignored.
- Queueing and retries are unchanged.

## 1.5.0 (unreleased): consistency fixes

- **Deep links on every plan**, from the native SDKs: in
  deep-link-only mode (attribution switched off) `goal` and `track` log one warning
  and do nothing; they complete without an error. A `feature_disabled` answer on `/events` or `/goals` is
  dropped and never retried. The "no deferred link" install result at the monthly cap is the normal empty result.
  `isFeatureEnabled('deep_linking')` is on by default.

- Requires the native SDKs 1.5.0 (`com.clikgate:clikgate-android:1.5.0`, `Clikgate ~> 1.5.0`).
- New: `const ClikgateMoney.ofMinor(amountMinor, currency)`, the money helper name used on every platform
. The unnamed `ClikgateMoney(amountMinor, currency)` constructor stays as a deprecated alias.
- From the native SDKs: `/install` no longer sends `tracking_allowed`; an opted-out first install sends every
  consent purpose `denied`.
- Checked: `pasteboardMode` defaults to `off`; no trophy, challenge or progress API.

## 1.4.0 (unreleased): shared-domain browser fallback

- Requires the native SDKs 1.4.0 (`com.clikgate:clikgate-android:1.4.0`, `Clikgate ~> 1.4.0`).
- New: `Clikgate.onBrowserHandoff` (`Stream<ClikgateBrowserHandoff>`, `url` + `host`): another
  organisation's link on a shared domain (`ciz.to`, `ciz.ng`, `dev.ciz.to`) that the native SDK
  opened in an in-app browser (Custom Tabs / SFSafariViewController) instead of the app. `onDeepLink`
  doesn't fire for it. Buffered and replayed like deep links.
- New `configure(platformDomainBrowserFallback: true)` option (false = old behaviour).
- Bridge: the handoff travels on the `com.clikgate/deep_links` event channel as
  `{event: "browserHandoff", url, host}`; `configure` sends
  `platformDomainBrowserFallback`.

## 1.3.0 (unreleased): goals and private mode

- Requires the native SDKs 1.3.0 (`com.clikgate:clikgate-android:1.3.0`, `Clikgate ~> 1.3.0`).
- New: `Clikgate.goal(key, {value, currency, reference, isFirst})`. `value` is an `int`, `double`, `BigInt`
  or numeric `String`, sent over the channel as a decimal string (never a double); NaN, infinity, doubles Dart
  prints with an exponent and other types throw `invalid_argument` (`param: value`) without a channel call.
  The native SDKs validate the rest and queue, retry and consent-buffer goals like events. Channel method
  `goal`.
- Private mode (`private_mode` in `/config`) is handled by the native SDKs: `identify` and event properties /
  revenue are not sent, goals still are.
- Example app: a "Goal: account opened" button.

## 1.2.0 (unreleased): consent, Google click ids, Firebase forwarding

- Requires the native SDKs 1.2.0 (`com.clikgate:clikgate-android:1.2.0`, `Clikgate ~> 1.2.0`).
- New: `Clikgate.setConsent({analytics, attribution, adUserData, adPersonalization})`,
  `getConsent()` (`ClikgateConsent`, `ConsentState`), `setConsentRegion(region)` (invalid values
  throw `invalid_argument`), `enableFirebaseForwarding({logAttributionEvent, setUserProperties,
  mirrorEvents, eventNameMap})`, `attributionMetadata()`, `enableGoogleOnDeviceMeasurement()` (iOS;
  no-op on Android).
- **Changed default:** `configure(pasteboardMode:)` is `off` (was `automatic`): the iOS clipboard
  deferred deep link is opt-in.
- Native behaviour (no Dart change needed): consent buffering in consent regions, `gclid` /
  `gbraid` / `wbraid` from links and the install referrer, minimum-SDK-version policy, Play Integrity
  standard requests, DeviceCheck on iOS.
- **Privacy (iOS SDK 1.2.0):** the iOS SDK no longer collects the screen size or the jailbreak
  heuristics (`is_rooted`); see `ios/CHANGELOG.md` "Privacy" for the exact list.
- Example: "Privacy & sales" screen (accept all / necessary only / EEA hint, attribution metadata);
  Firebase forwarding enabled at start-up. README: "Removing the SDK".

## 1.1.0 (unreleased): fraud signals

- Requires the native SDKs 1.1.0 (`com.clikgate:clikgate-android:1.1.0`, `Clikgate ~> 1.1.0`), which send
  the `/install` fraud signals `is_emulator` / `is_rooted` (hints, not proof; no new permissions). No Dart
  API change: the signals are collected natively.

## Unreleased

### Connected domains
- Docs: `linkDomains` should list every domain of the Clikgate domain group; the native SDKs add
  the server's `link_domains` and warn about domains missing from `linkDomains`.

### Engage split — breaking

* The core plugin keeps only device responsibilities: `configure`, `onDeepLink`,
  `getAttribution`, `track`, `identify`, `setTrackingEnabled`, `setPushToken`,
  `isClikgateMessage`, `handleUrl`, `nativeSdkVersion`, `isFeatureEnabled`,
  `referrals.applyCode` and `referrals.referredBy`.
* Removed from the core (moved to the new pure-Dart package `clikgate_engage`):
  `referrals.createLink`, `referrals.myStats`, `referrals.shareToWhatsApp`,
  `Clikgate.leaderboards.*`, `Clikgate.codes.redeem` and the models `ReferralLink`,
  `ReferralStats`, `LeaderboardPeriod`, `LeaderboardPeriodInfo`, `LeaderboardEntry`,
  `LeaderboardPage`, `MyRank`, `RedeemedCode`, `Redemption`; `ClikgateException.shareUnavailable`.
* New internal API for `clikgate_engage`: `Clikgate.getRequestContext()` →
  `ClikgateRequestContext` and `Clikgate.reportServerError(code, feature:)` (channel methods
  `getRequestContext`, `reportServerError`); the removed channel methods are gone from the
  Android and iOS plugin code.
* Public-API snapshot test (`test/api_snapshot.txt`) with a check that the core has no Engage
  API and never depends on `clikgate_engage`.
* Example: two variants (`--dart-define=CLIKGATE_VARIANT=backend|engage`). `backend`
  (default) gets sign-in with an identity token, invite link, stats, weekly leaderboard / "my
  rank" and server-side purchases from `samples/backend`; `engage` uses `clikgate_engage` for the
  same screens plus promo codes. Widget tests for both.

### v3 (before the split)


* `Clikgate.isFeatureEnabled(key)` and `ClikgateFeatures` (feature switches). Calls of a
  switched-off feature throw `ClikgateException(feature_disabled)` with `feature` set, without a
  network call.
* `Clikgate.referrals.shareToWhatsApp` (WhatsApp, then WhatsApp Business, then the share sheet).
* Leaderboards: `Clikgate.leaderboards.top`, `me`, `aroundMe`, `setOptOut`; models
  `LeaderboardPage`, `LeaderboardEntry`, `LeaderboardPeriodInfo`, `MyRank` and the
  `LeaderboardPeriod` selector (`current`, `previous`, `LeaderboardPeriod.key(...)`).
* Offline / promo codes: `Clikgate.codes.redeem` returning `Redemption` / `RedeemedCode`.
* `ClikgateException.feature` and `ClikgateException.offlineTouchId`.
* Implemented on both platforms: Android over the Android SDK, iOS over the iOS SDK's new
  v3 API (`Clikgate.shared.leaderboards`, `.codes`, `.referrals.shareToWhatsApp`,
  `isFeatureEnabled`). On iOS, `shareToWhatsApp` opens `whatsapp://send` when the app lists
  `whatsapp` in `LSApplicationQueriesSchemes`, else the share sheet.
* Example: weekly leaderboard screen (live refresh, "my rank", around me, opt-out switch),
  promo-code screen, "Share on WhatsApp".

## 1.0.0

* Initial release over the Clikgate Android SDK 1.0.0 and iOS SDK 1.0.0.
* `Clikgate.configure`, `onDeepLink` (buffered, replayed to the first subscriber),
  `getAttribution`, `track`, `identify`, `setTrackingEnabled`, `setPushToken`,
  `isClikgateMessage` (pure Dart), `handleUrl`.
* Referrals: `createLink`, `applyCode`, `myStats`, `referredBy`.
* Typed models and `ClikgateException`.
