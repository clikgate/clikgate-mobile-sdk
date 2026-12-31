# Clikgate mobile SDKs and setup command

This repository holds the **mobile SDKs + setup command**: the Android, iOS, Flutter and React Native
SDKs (Apache 2.0), and `npx @clikgate/setup` in [`cli/`](cli) (MIT), which installs and configures them
in an app project. The server SDKs and AI guides are in
[clikgate/clikgate-sdks](https://github.com/clikgate/clikgate-sdks).

Deep linking, deferred deep linking, install attribution, referrals and uninstall tracking for
apps that use [Clikgate](https://clikgate.com) links. The SDKs talk to the
Clikgate SDK API (`/v1/sdk/*` on `sdk.clikgate.com`).

| Package | Path | Distribution | Current version | Guide |
|---|---|---|---|---|
| Android SDK (Kotlin, minSdk 21) | [`android/`](android) | Maven Central `com.clikgate:clikgate-android` | 2.3.0 | [docs/android.md](docs/android.md) |
| Clikgate Engage for Android: in-app messages, an add-on to the Android SDK | [`android/clikgate-messages`](android/clikgate-messages) | Maven Central `com.clikgate:clikgate-engage` | 1.2.0 | [docs/android.md](docs/android.md) (section 6e) |
| Clikgate Engage blocks for Android: the Question and Reveal blocks, an optional add-on to Clikgate Engage | [`android/clikgate-engage-blocks`](android/clikgate-engage-blocks) | Maven Central `com.clikgate:clikgate-engage-blocks` | 1.2.0 (not released yet) | [docs/android.md](docs/android.md) (section 6e) |
| Clikgate Engage rich push for Android: rich push designs (big image, countdown, progress, carousel, buttons), an optional add-on to Clikgate Engage | [`android/clikgate-rich-push`](android/clikgate-rich-push) | Maven Central `com.clikgate:clikgate-engage-rich-push` | not released yet | [docs/android.md](docs/android.md) (section 7) |
| Clikgate Engage guidance for Android: tooltips, spotlights and coach marks, an optional add-on to Clikgate Engage | [`android/clikgate-guidance`](android/clikgate-guidance) | Maven Central `com.clikgate:clikgate-engage-guidance` | not released yet | [docs/android.md](docs/android.md) (section 6e) |
| iOS SDK (Swift, iOS 13+) | [`ios/`](ios) | Swift Package Manager, XCFrameworks (CocoaPods `Clikgate` up to 2.1.7) | 2.4.0 | [docs/ios.md](docs/ios.md) |
| Clikgate Engage blocks for iOS: the Question and Reveal blocks, an optional add-on to Clikgate Engage | [`ios/Sources/ClikgateEngageBlocks`](ios/Sources/ClikgateEngageBlocks) | Swift Package Manager `ClikgateEngageBlocks`, XCFramework | 1.3.0 (not released yet) | [docs/ios.md](docs/ios.md) (section 7c) |
| Flutter plugin | [`flutter/`](flutter) | pub.dev `clikgate_flutter` (its pod carries the iOS SDK) | 2.3.0 | [docs/flutter.md](docs/flutter.md), [iOS setup](docs/flutter_ios_setup.md) |
| React Native | [`react-native/`](react-native) | npm `@clikgate/react-native` (+ Expo config plugin; its pod carries the iOS SDK) | 2.3.0 | [docs/react-native.md](docs/react-native.md) |
| Clikgate Engage blocks for React Native: the Question and Reveal blocks, an optional add-on to `@clikgate/react-native-engage` (a bridge over the native blocks add-ons) | [`react-native-engage-blocks/`](react-native-engage-blocks) | npm `@clikgate/react-native-engage-blocks` | 3.1.0 (not released yet) | [docs/react-native-engage.md](docs/react-native-engage.md) (section 4) |
| Setup command (TypeScript, Node 18+, **MIT**) | [`cli/`](cli) | npm `@clikgate/setup` (`npx @clikgate/setup`, bin `clikgate-setup`) | 2.3.0 | [docs/SETUP_COMMAND.md](docs/SETUP_COMMAND.md) |

These are the **core SDKs**: only what must happen on the device (deep links, attribution,
goals, identifyUser and the installation ID, apply code / referred-by, push token / uninstall checks, feature switches). The
Flutter and React Native packages are thin bridges over the native SDKs: all attribution,
queueing and referral logic is in the native code.

### In-app messages: Clikgate Engage, a separate package

Messages a business's marketing team creates in Clikgate and its app draws with its own views, fonts and colours, in
named places inside its screens and over them. They are **not** in the Clikgate SDK: an app that wants them adds a
second package, **Clikgate Engage**, next to it (on Android `com.clikgate:clikgate-engage`, code in
[`android/clikgate-messages`](android/clikgate-messages)). Clikgate Engage needs the Clikgate SDK and never changes
it; it has its own version and says which Clikgate SDK versions it works with. With another Clikgate SDK in the app
it doesn't start, and says so in one line of the log. Until the organisation publishes its first message it makes one small
check per app launch and nothing else (no downloads, nothing drawn). An app shows only messages signed with its organisation's own
keys: on Android it gives their public keys with
`ClikgateMessages.setSigningKeys(listOf("cgpk_live_…", "cgpk_backup_…", "cgpk_test_…"))`. While the app is open
it picks up new messages, edits and pauses without a restart: it asks Clikgate whether anything changed every 180
seconds while in front (`ClikgateMessages.checkInterval`, from 60 to 900 seconds; every 10 minutes in Data Saver or
on 2G, never in the background, at most 60 times an hour) and fetches the messages only when something did. Setup:
[docs/android.md](docs/android.md) (section 6e).

Clikgate Engage (the package for in-app messages) is not the same thing as the Engage features below, which are part
of the Clikgate SDK itself.

### Engage features (in every SDK, for apps without a backend)

Referral links and stats, leaderboards, promo codes and share helpers ship in the same package as
the core SDK (there is no separate Engage package). Apps with a backend should call
the Clikgate control-plane API from their server instead: see [docs/engage.md](docs/engage.md).
The Engage code stays in its own module or folder, the core code never uses it, and apps that don't
call Engage don't ship it (R8, the linker and Dart tree-shaking drop it).

| SDK | Engage code | How apps use it |
|---|---|---|
| Android | [`android/clikgate/src/main/java/com/clikgate/engage`](android/clikgate/src/main/java/com/clikgate/engage) | `com.clikgate:clikgate-android`, `import com.clikgate.engage.ClikgateEngage` |
| iOS | [`ios/Sources/ClikgateEngage`](ios/Sources/ClikgateEngage) | SPM product or pod `Clikgate`: `import Clikgate`, plus `import ClikgateEngage` with SPM ([one import for both](ios/README.md#engage-imports-spm-and-cocoapods)) |
| Flutter (pure Dart) | [`flutter/lib/src/engage`](flutter/lib/src/engage) | `clikgate_flutter`, `import 'package:clikgate_flutter/engage.dart'` |
| React Native (pure TypeScript) | [`react-native/src/engage`](react-native/src/engage) | `@clikgate/react-native`, `import { ClikgateEngage } from '@clikgate/react-native'` |

## Setup command (`cli/`)

`npx @clikgate/setup` sets up Clikgate in a Flutter, React Native, Expo, Android or iOS app project
(the SDK dependency, start-up code, app links on the app's link subdomain and custom domains, with the test subdomain in debug builds only), and
`npx @clikgate/setup doctor` checks and certifies one (and fixes what it safely can with `--fix`). It lives in this repository because it
writes these SDKs' versions and configure snippets, so an SDK change and the matching command change
land in one PR. `scripts/check_cli_sdk_versions.mjs` fails when the versions in
`cli/src/constants.ts` drift from `android/gradle.properties`, `ios/Clikgate.podspec`,
`flutter/pubspec.yaml` or `react-native/package.json`. Flags, edits, doctor, fixtures and publishing:
[docs/SETUP_COMMAND.md](docs/SETUP_COMMAND.md).

## Samples

Each sample demonstrates direct and deferred deep links, apply code / referred-by and push-token
registration:

| Sample | Path | Notes |
|---|---|---|
| Flutter (primary demo) | [`flutter/example`](flutter/example) | Two variants, `--dart-define=CLIKGATE_VARIANT=backend\|engage`: with the sample backend (recommended path), or the Engage features without a backend. Invite, stats, weekly leaderboard with live ranks and "my rank" in both; promo codes in the Engage variant. [docs/flutter.md §9](docs/flutter.md#9-example-app-two-variants) |
| Sample backend | [`samples/backend`](samples/backend) | FastAPI (Python 3.12): demo login with identity tokens, referral link / stats, leaderboards and purchase goals sent from the server through the Clikgate control-plane API. The API key and identity secret stay on the server |
| Android | [`android/sample`](android/sample) | Kotlin, core SDK + Engage invite/stats; optional FCM via `-Pclikgate.firebase*` |
| iOS | [`ios/Sample`](ios/Sample) | Swift (xcodegen), core SDK + Engage invite/stats, APNs token |
| React Native | [`react-native/example`](react-native/example) | Bare RN, core + Engage screens |

How to run each one and what to test on devices: [docs/TESTING_DEEP_LINKS.md](docs/TESTING_DEEP_LINKS.md) §7.

## Link domains

Pass your app's **link subdomain** (`yourapp.ciz.to`, or `yourapp.ciz.ng` on the Free plan; debug builds also `yourapp.dev.ciz.to`) and **every**
custom link domain of your domain group as `linkDomains` (aliases such as `ybr.ng` and `go.yourbrand.com` serve
the same links) and declare each one in the app: iOS Associated Domains
`applinks:<domain>`, and an Android `autoVerify` intent filter host. The OS opens the app only for
declared domains. The SDKs also add the domains the server returns in `/v1/sdk/config`
(`link_domains`) and log a warning for each one missing from `linkDomains`. Never declare a shared domain
(`ciz.to`, `ciz.ng`, `dev.ciz.to`): their app-links files list no customer app, so
they can't open yours. Platform details are in each guide.

## Consent, privacy and growth features

Every SDK has a consent API (`setConsent`, `getConsent`, `setConsentRegion`; buffering in consent
regions), Google click ids (`gclid` / `gbraid` / `wbraid`), the minimum-SDK-version policy, Firebase
forwarding (`enableFirebaseForwarding`, Firebase detected at runtime), `attributionMetadata()` for
sales matching, and on iOS DeviceCheck / App Attest identity checks, the opt-in clipboard deferred
link and Google on-device measurement (`enableGoogleOnDeviceMeasurement`). The iOS SDK no longer
collects any probabilistic-matching or fingerprinting signal (see `ios/CHANGELOG.md` "Privacy").

## Send goals: one `goal()` method (Payment goals, enums)

Every SDK has one `goal()` method for the outcomes the business chose (`account_opened`, `loan_disbursed`,
`purchase`), with an optional value in normal units, currency, reference and payment `provider`:

| Platform | Example |
|---|---|
| Android | `Clikgate.goal("purchase", reference = "T123456", provider = Provider.PAYSTACK) { r -> }` |
| iOS | `Clikgate.shared.goal("purchase", reference: "T123456", provider: .paystack) { r in }` |
| Flutter | `final r = await Clikgate.goal('purchase', reference: 'T123456', provider: ClikgateProvider.paystack);` |
| React Native | `const r = await Clikgate.goal('purchase', { reference: 'T123456', provider: ClikgateProvider.Paystack });` |

- `goal()` is the only method for what happens in the app. Every
  name sent with `goal()` appears in the dashboard's "Seen from your app and website" and counts once the business
  ticks "Count this as a goal". Goals work on every plan, up to the plan's allowance.
- The result has `status` (`GoalStatus`: counted, waiting, received or refused), `reason`, `goalKind` (`GoalKind`:
  standard or payment, when Clikgate said) and `valueIgnored`. `received` means stored, not counted (the name isn't
  ticked yet: `not_counted_yet`; or the goal is archived: `goal_archived`); it is a success and isn't retried.
- If the business has switched off "Allow unknown goal names", a name that isn't set up as a goal is refused with `unknown_goal` (an archived goal with `goal_archived`). That refusal is final: it isn't retried or queued again, and debug builds log "Goal `{name}` isn't set up in Clikgate". The SDK never checks names itself: Clikgate decides.
- A goal's kind is set in the dashboard, never in the call. On a **Payment goal** the app only reports the
  payment: send the gateway's `provider` and its payment `reference`. It is `waiting` until the payment provider
  or the business's server confirms it, with the real amount; a value the app sends is ignored.
- The `Provider` type is generated from Clikgate's provider list (`shared/providers.json`, from the backend's
  OpenAPI `Provider` enum) by `scripts/generate_providers.py`; CI runs it with `--check`. `fromString(...)` takes a
  provider added after the SDK release (the server checks it).
- With a test SDK key (`cg_sdk_test_…`) the SDKs log one line when a Payment goal is waiting and when a value was
  ignored.
- Goals use the offline queue, consent buffering and retries, and are idempotent by key and reference. **Never put
  customer data in goal calls; use the business's reference only.** In an organisation's **private mode** the SDKs
  stop sending the customer ID of `identifyUser()`; goals still work.
- `payment()` is removed on every platform.

## Identify your users: `identifyUser()` and the installation ID

Optional: for labels and the person timeline, referrals and leaderboards that need a verified user, and "existing
customer" checks. The customer ID is your own internal user ID (never an email, phone, BVN or NIN). Guide:
https://clikgate.com/docs/identify-users

- **Path A, identity token (the default):** the business's server makes the token with the server SDK
  (`createIdentityToken` in Node, `create_identity_token` in Python, `\Clikgate\IdentityToken::create` in PHP,
  `IdentityTokens.create` / `Create` in Java / .NET, `CreateIdentityToken` in Go; secret `CLIKGATE_IDENTITY_SECRET`, or `CLIKGATE_IDENTITY_SECRETS`
  for several apps, server only) and returns it in the sign-in and "current user" responses; the app calls
  `identifyUser(customerId, identityToken)` after sign-in and at app open, and clears it on sign-out
  (`customerId = null`). Tokens are never made in the app.
- **Path B, installation ID (no secret, no token):** the app sends its installation ID with the sign-in request (and
  at every signed-in app open); the server calls `identifyUser({appId, installationId, customerId, label?})`.

| Platform | Installation ID |
|---|---|
| Android | `Clikgate.getInstallationId()` (suspend) or `Clikgate.getInstallationId { id -> }` |
| iOS | `try await Clikgate.shared.installationId()` (or the completion form) |
| Flutter | `await Clikgate.getInstallationId()` |
| React Native | `await Clikgate.getInstallationId()` |

The value is the random UUID the SDK created at first launch and sends with every call (not personal data; allowed
in private mode). Right after `configure` it waits for the first launch's config answer (seconds at most; offline it
answers at once); a reinstall gets a new ID. It is `null` when tracking is off (opt-out, consent denied or not given
yet where it's required, deep-link-only mode), so the server skips `identifyUser`.

**Installation header (2.1.6).** Send the `Clikgate-Installation` header with the sign-in request and with signed-in
requests to your own server. Its value is `<app ID>:<installation ID>`, so the server knows which Clikgate app is
calling without mapping platforms to app IDs; the server SDK reads it. Send it only to your own backend, over HTTPS,
never to third parties. It is `null` in the same cases as the installation ID, and while the app ID isn't known yet
(an offline first launch). It never throws and never blocks the main thread.

| Platform | Installation header (name + value) |
|---|---|
| Android | `Clikgate.getInstallationHeader()` (suspend) or `Clikgate.getInstallationHeader { header -> }` |
| iOS | `await Clikgate.shared.installationHeader()` |
| Flutter | `await Clikgate.getInstallationHeader()` |
| React Native | `await Clikgate.getInstallationHeader()` |

Each app of an organisation has its own installation ID: on iOS the Keychain items are named after the bundle
identifier, so apps of one team that share a Keychain access group never share an ID; on Android the ID lives in the
app's private storage and is left out of backups and device transfers.

## Password and country-restricted links on app opens

App Links and Universal Links open the app without Clikgate's redirect, so `/v1/sdk/resolve` runs the link's gates.
A password link opens its password page in the system browser (nothing is delivered); a link blocked for the
visitor's country (or by a block rule) arrives on the deep-link callback with `blockMessage` set and no path, click
or link. A/B tests: the server picks the version and its path arrives as usual.

## Shared-domain links of other organisations

`ciz.to`, `ciz.ng` and `dev.ciz.to` are Clikgate's shared platform domains, so the OS can
open an app for another organisation's link on them. When `/resolve` answers `matched: false` for
such a link, the SDKs open it in an in-app browser (Android Custom Tabs in an explicit browser
package, iOS `SFSafariViewController`; never an implicit intent or `UIApplication.open`, which could
loop back into the app), deliver no deep link, and report a browser handoff (`onBrowserHandoff` on Android, Flutter and React
Native; the `Clikgate.browserHandoffNotification` notification on iOS). Option `platformDomainBrowserFallback` (default on) turns it off.

## Link domains, consent and goal retries

- `/install` sends the four-purpose consent object only; an opted-out first install sends every purpose
  `denied` (no more `tracking_allowed`).
- Goals keep one random `Idempotency-Key` per request, reused by its retries.
- Apps open links from their own **app link subdomain** (`yourapp.ciz.to`, debug builds `yourapp.dev.ciz.to`)
  and the organisation's custom domains, never from the shared domains `ciz.to`, `ciz.ng` or
  `dev.ciz.to`. The setup command writes that, and `doctor` flags shared domains left in a project.
- Leaderboard trophies, challenges and progress are server API and webhooks only: no SDK has them.

## Deep links on every plan

- Deep links into your app work on every plan, Free included: direct links without a limit, deferred deep
  links 1,000 a month on Free and 10,000 on Starter (no monthly cap on Growth and up).
- On Free the app's link subdomain is `yourapp.ciz.ng` in release builds (`yourapp.ciz.to` on Starter and up);
  debug builds use `yourapp.dev.ciz.to` on every plan. The setup command and `doctor` handle both. An app
  subdomain under `ciz.ng` is not a shared domain.
- Basic install attribution and goals work on every plan, up to the plan's allowance. Only when
  attribution is switched off for the app (deep-link-only mode) does `goal()` log one warning and send nothing
  (no exception; the result is `refused` with reason `feature_disabled`); attribution reads `organic`.
- At the monthly deferred deep link allowance the SDK gets the normal "no deferred link" result (the app opens
  its home screen), never an error.

## Replacing Firebase Dynamic Links

Firebase Dynamic Links has shut down. Each guide shows the Firebase calls and the Clikgate calls side by side:
[Android](docs/android.md#4a-replacing-firebase-dynamic-links), [iOS](docs/ios.md#3a-replacing-firebase-dynamic-links),
[Flutter](docs/flutter.md#3a-replacing-firebase-dynamic-links),
[React Native](docs/react-native.md#3a-replacing-firebase-dynamic-links).

## Removing the SDK

Each guide has a "Removing the SDK" section: [Android](docs/android.md#12-removing-the-sdk),
[iOS](docs/ios.md#11-removing-the-sdk), [Flutter](flutter/README.md#removing-the-sdk),
[React Native](react-native/README.md#removing-the-sdk). In short: remove the dependency, `configure` and
every call, the Associated Domains / intent filters / URL schemes, and push-token forwarding (uninstall
tracking), then switch off **SDK enabled** under Connect › Apps › your app in the Clikgate dashboard (and remove
its push credentials).

## Shared contract

[`shared/`](shared) is the single source of truth every SDK and the backend implement:

- `schemas/` (JSON Schema) and `fixtures/` (example payloads), generated by
  `python3 shared/generate.py`. SDK unit tests decode the fixtures; the backend tests validate
  its responses against the schemas.

Change a field in the contract, the schemas, the backend and every SDK together.

## Docs

- [engage.md](docs/engage.md): the core SDK, its Engage features, and the recommended backend path.
- [PRIVACY.md](docs/PRIVACY.md): what is collected, why, retention, probabilistic matching policy.
- [TESTING_DEEP_LINKS.md](docs/TESTING_DEEP_LINKS.md): the device test matrix, step by step.
- [SETUP_COMMAND.md](docs/SETUP_COMMAND.md): `npx @clikgate/setup` and `doctor`.

## Building

| | Command |
|---|---|
| Android | `cd android && ./gradlew :clikgate:testDebugUnitTest apiCheck :clikgate:checkNoEngageDependency :clikgate:assembleRelease :sample:assembleDebug` |
| iOS | `cd ios && xcodebuild test -scheme Clikgate-Package -destination 'platform=macOS,variant=Mac Catalyst'` (core + Engage tests, no simulator) |
| Flutter | `cd flutter && flutter pub get && flutter analyze && flutter test`, same in `flutter/example/` (Flutter 3.35) |
| Sample backend | `cd samples/backend && python3.12 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt && .venv/bin/python -m pytest` |
| React Native | `cd react-native && npm ci && npm test` (core and Engage) |
| Core / Engage boundaries | `scripts/check_sdk_boundaries.sh` (API snapshots, "no Engage API in core", "core code never uses Engage", size budgets for core and Engage; for Clikgate Engage on Android, the add-on for in-app messages, at most 360 KB in a native app (355.5 KB); the figures with its Compose layer in use, 361.6 KB, and for an app made with React Native or Flutter, 361.3 KB, are printed and have no limit) |
| Setup command | `cd cli && npm ci && npm run typecheck && npm test && npm run build` (output `cli/dist/cli.cjs`); `node scripts/check_cli_sdk_versions.mjs` (versions it writes = the SDKs here) |

CI workflows are in `.github/workflows/` (one per SDK, each with a release job on its own tag
prefix: `android-v*`, `ios-v*`, `flutter-v*`, `react-native-v*`, and for the Engage add-ons
`flutter-engage-v*` (`flutter-engage.yml`) and `react-native-engage-v*` (`react-native-engage.yml`); plus `sdk-boundaries.yml` running `scripts/check_sdk_boundaries.sh`, and `cli.yml` /
`cli-release.yml` for the setup command on `cli-v*`, npm trusted publishing). Every package is
published from these jobs: the current versions are in the table at the top, and each package's
`CHANGELOG.md` has the history.

### Publishing the Engage add-ons

A tag runs the package's checks (tests, release scan, size limits) and then its release job, which publishes with
no stored token. The tag must equal the package's version. Release the Clikgate SDK and native Engage versions the
package needs first, and run `node scripts/check_cli_sdk_versions.mjs` (the release job runs it too).

- `clikgate_engage` (`flutter_engage/`): tag `flutter-engage-v<version>`; pub.dev automated publishing (GitHub OIDC),
  GitHub environment `pub-dev`.
- `@clikgate/react-native-engage` (`react-native-engage/`): tag `react-native-engage-v<version>`; npm trusted
  publishing with provenance, GitHub environment `npm`. With `RELEASE_WITHOUT_MACOS=true` the iOS size is measured on
  a Mac before tagging ([React Native Engage, Development](docs/react-native-engage.md)).

One-time owner setup:

- pub.dev › clikgate_engage › Admin › Automated publishing › Enable publishing from GitHub Actions:
  repository: `clikgate/clikgate-mobile-sdk` · tag pattern: `flutter-engage-v{{version}}` · if "Require GitHub
  Actions environment" is ticked (as for clikgate_flutter, if it is there), environment: `pub-dev`.
- npmjs.com › @clikgate/react-native-engage › Settings › Trusted publisher › GitHub Actions must name exactly:
  organisation/user: `clikgate` · repository: `clikgate-mobile-sdk` · workflow: `react-native-engage.yml` ·
  environment: `npm`.

Both jobs run only while the repository variable `PUBLIC_SDK_RELEASES_ENABLED` is `true`.

## Licence

This repository has mixed licences:

- **Apache License 2.0** for every mobile SDK (Android, iOS, Flutter and React Native, including
  their Engage features): [LICENSE](LICENSE), with the same text in `ios/`,
  `flutter/` and `react-native/` for their packages. The Android POM,
  the podspecs and the SDK `package.json` files declare `Apache-2.0`.
- **MIT** for the setup command in `cli/`: [cli/LICENSE](cli/LICENSE), and `"license": "MIT"` in
  `cli/package.json`.

The server SDKs and AI guides in [clikgate/clikgate-sdks](https://github.com/clikgate/clikgate-sdks) are MIT.
