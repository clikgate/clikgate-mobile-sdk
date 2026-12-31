# Changelog

## 2.4.0

- **Versions.** Setup writes the Swift package from 2.4.0 (iOS) and, for in-app messages, `clikgate_engage` ^3.2.0
  (Flutter), `@clikgate/react-native-engage` ^3.2.0 (React Native, Expo), `com.clikgate:clikgate-engage:1.3.0`
  (Android) and the `ClikgateEngage` Swift package product from 1.3.0; `doctor` uses the same versions as minimums.
  Unchanged: `clikgate_flutter` ^2.3.0, `@clikgate/react-native` ^2.3.0, `com.clikgate:clikgate-android:2.3.0` and
  the `Clikgate` pod 2.1.7.

## 2.3.0

- **Versions.** Setup writes the Clikgate SDKs 2.3.0 (`clikgate_flutter` ^2.3.0, `@clikgate/react-native` ^2.3.0, `com.clikgate:clikgate-android:2.3.0`, the Swift package from 2.3.0; the `Clikgate` pod stays 2.1.7) and, for in-app messages, `clikgate_engage` ^3.1.0, `@clikgate/react-native-engage` ^3.1.0 and `com.clikgate:clikgate-engage:1.2.0`. `doctor` uses the same versions as minimums.
- **Nothing unexpected is written into your project.** The values setup takes from Clikgate's answers and writes into project files (the test SDK key, link hosts and subdomains, the URI scheme) are checked for their shape first. With an answer that doesn't fit, the command stops with "Clikgate's answer held … that isn't valid, so nothing was written" and changes nothing.
- **`--api-url` must be https.** Plain `http` is accepted only for `localhost`, `127.0.0.1` and `[::1]`, so the sign-in and its token never travel in clear text; any other address is a usage error.
- **Sign-in page.** The browser is opened by itself only for an https page of the Clikgate dashboard or a page on this computer; any other address is printed for you to open. On Windows the address is handed to the system as one argument, without a command interpreter.

## 2.2.0

- **The Clikgate pod is 2.1.7.** CocoaPods' public pod repository takes no new versions, so in iOS apps with a Podfile setup writes `pod 'Clikgate', '2.1.7'`, the last one there. Later versions and in-app messages come with Swift Package Manager. An app that has the Clikgate Swift package gets no pod, also with a Podfile, and setup says to remove a Clikgate pod that is still there. `doctor` compares a pod with 2.1.7 and no longer asks for a pod version that doesn't exist. The Swift package step names the `ClikgatePush` product for apps Clikgate sends flow pushes for, and an app that calls `handlePushOpened` or `setPushOptOut` without it is told to add it.
- **Go server projects.** In a folder with a `go.mod` and no app project, setup and `doctor` now say they found a Go server project and print the Clikgate Go SDK's install (`go get github.com/clikgate/clikgate-go`, Go 1.22 or later), a three-line quick start and the docs link, instead of "No app project found". They change nothing in a Go project. `doctor --json` reports it with `project.platform: null`, one passing `project.go_server` check and the install and quick start as `next_steps`. In a monorepo with an app and a Go server, the app is set up as before, with a one-line note about the Go SDK. `website` recognises a Go server (`go.mod`, `--website-server go`): it prints the `go get` line, the keep handler to mount at `/cg/keep` and the script tag, and changes no files.
- **In-app messages with Clikgate Engage.** Setup asks "Do you want in-app messages?" and, only on yes, adds the Clikgate Engage package next to the Clikgate SDK: `clikgate_engage` ^3.0.1 (Flutter), `@clikgate/react-native-engage` ^3.0.0 (React Native, Expo), `com.clikgate:clikgate-engage:1.1.0` (Android), or the step to add the `ClikgateEngage` Swift package product (iOS). In an iOS app with a Podfile the step also moves the Clikgate SDK from the pod to the Swift package, which the add-on needs. It then shows how to build your signing keys into the app (`import ClikgateMessages` + `ClikgateMessages.configure(signingKeys:)` on iOS, `ClikgateMessages.setSigningKeys(listOf(…))` on Android). `--in-app-messages` and `--no-in-app-messages` answer without asking.
- **Message signing keys.** New `signing` commands, built on the open-source signing core (`@clikgate/signing`, bundled):
  - `signing init --vault gcp|aws|azure` creates a main, a backup and a test key in your own key vault with your own cloud login (through `gcloud`, `aws` or `az`, after checking each is installed and signed in): never exportable, with deletion protection, the backup in another project, account or vault where you give one. Only your signing servers' identity may sign with the main and test keys. It reads the public keys back, writes `clikgate-signing.yaml` with key references and public keys only, prints the public keys and the app line, and sends nothing to Clikgate.
  - `signing revoke --key live` signs a revocation notice with your backup key and sends it with your live server API key, after you type the key ID (`--print-only` to only make it).
  - `signing dev` runs a test signer on your own computer with a test server API key and your test key only; `signing check` loads keys and rules as your server SDK would.
  - No command creates secret keys: `signing keygen` and the like point to Settings › In-app messages › Signing › Create signing keys.
- **SDK keys in config files.** When the start-up code reads the key from elsewhere, `doctor` now reads the config files that hold it (`--dart-define-from-file` JSON, `.env` files, xcconfig and properties files) and tells which build each one feeds: from the file name (`prod`, `release`, `live` against `dev`, `debug`, `staging`, ...), or from how the Makefile, package.json, VS Code launch configurations or CI files use it. A release config with the test key is "Release builds use the test SDK key" with the file named; a debug config with the live key is "Debug builds use the live SDK key". Keys stay masked.
- **doctor in CI.** A secret API key in `CLIKGATE_API_KEY` (or `--api-key`) replaces the browser sign-in, also with `--json`, so `--require` can gate a CI job. It needs the read-only `apps:read` scope (Developers › API keys & clients › Create API key › View apps), which can't change anything; `--fix` with a key needs `apps:manage` (Manage apps and SDK keys). The key is never printed; a refused key or a missing scope is a failing check with the steps. With a key outside a terminal, `--fix` updates Clikgate only (project files need `--yes`).
- Every message that points to the Play app signing key now uses the same path, with the older menu name and a search hint: Play Console › your app › App integrity › App signing (in older menus: Setup › App signing) › App signing key certificate › SHA-256, or search Play Console for 'App signing'.
- **Readiness certificate.** `doctor` ends with a table and one verdict on whether Clikgate and deep links are good to go for live and test links, in release and debug builds ("Certified: ready for live links in release builds and test links in debug builds."). Cells are Ready, Ready with warnings, Not ready (with the failing checks), Not checked (it never certifies without Clikgate's side) or Not used (debug builds open test links; release builds open live links). `--json` adds `readiness` and, per check, `platform`, `cells`, `blocking`, `optional`, `fixable`, `fix_command` and `steps` (schema_version stays 1). New `--require <cells>` (and `--strict`) for CI and release checklists.
- New checks: Google's Digital Asset Links verdict for each Android host (live keys on live hosts, test keys on the test host); Apple's CDN copy of apple-app-site-association, which App Store and TestFlight installs read; the Play app signing key (the local release key compared with the live keys: only the upload key registered warns); the SDK key per build type (the test key in release builds, or the live key in debug builds, warns); `?mode=developer` left in a release configuration fails; release and debug hosts checked per build type against your app's hosts in Clikgate, naming filters without `autoVerify`. Network errors are "not checked", never failures.
- **Fixes and steps.** `doctor --fix`, or "Fix these problems now?" in a terminal, fixes what it safely can: App Links and Associated Domains per build type and backup rules in your project files (it shows the diffs and asks before removing a test host or `?mode=developer` from release entitlements), and in Clikgate your debug key, debug app IDs, release key and Team ID. It asks for the Play app signing key (or takes `--play-signing-sha256`). It then checks again. Everything else gets numbered steps with the dashboard, Play Console and Apple paths, and how to confirm it worked; the output ends with "What's left", grouped by the readiness cell each item unblocks.
- **Testing with your team.** Your debug signing key (read with `keytool`, or pasted) now goes to the app's test keys, which Clikgate lists only on your test host (`yourapp.dev.ciz.to`), never on live domains. Release keys (Play App Signing) stay in the live list. A new Android app can be created with the debug key alone.
- Setup finds a debug build with its own app ID (Android `applicationIdSuffix` or `applicationId` in the `debug` build type; iOS a Debug bundle ID that differs from Release) and adds it to the app's test build IDs, so test links open that build.
- New `--test-build-url <https link>` (or `android=<link>,ios=<link>`): where teammates get your test build (TestFlight public link, Firebase App Distribution, Play internal app sharing). Test links opened without the app go there instead of the store. In a terminal, setup asks for it once when the app has none.
- `doctor` (signed in) checks team testing against this computer's build: your debug key is in the test keys (it warns when the key is published on your live domains), a debug app ID is in the test build IDs, and a test build link is set. Fixes point to **Connect › Apps › your app › Test builds**. Fixes for the test host's `missing_fingerprints` and `wrong_fingerprint` now name the test keys. An app with test keys but no release key gets a warning instead of a failure.
- New `doctor --fix`: adds this computer's debug key to the test keys and its debug app ID to the test build IDs, and prints what it changed. It asks before removing anything (see "Fixes and steps"). Not with `--json`.
- Installs the 2.2.0 SDKs (`clikgate-android` 2.2.0, the Clikgate Swift package from 2.2.0, `clikgate_flutter` ^2.2.0, `@clikgate/react-native` ^2.2.0): they report opened Clikgate flow pushes and take the app's push opt-out, and on iOS the Flutter and React Native packages bring the native SDK themselves. Since 2.1.6, `createLink` works without a programme ID (the default referral programme), referrals report `already_referred` when someone else invited the person first, `myStats` answers without waiting for the install, and the new `myLink` returns the user's code and share links from the device.

## 2.1.6

- Installs the 2.1.6 SDKs (`clikgate-android` 2.1.6, `Clikgate` 2.1.6, `clikgate_flutter` ^2.1.6, `@clikgate/react-native` ^2.1.6): they add the installation header for your own server, and on iOS each app has its own installation ID.
- The sign-in snippet setup prints passes `response.clikgateIdentityToken` to `identifyUser`, the field name the identity guide uses.
- Messages name the dashboard pages where they are now: apps, link subdomains and store links under Connect › Apps, branded domains under Connect › Branded domains, SDK keys under Developers › SDKs, and web keys under Developers › SDKs › Website.
- Includes the 2.1.5 changes below (your app's download link, and your website for computer visitors). 2.1.5 wasn't published on its own.

## 2.1.5

- **Your app's download link.** After the files are written, setup has Clikgate make one link to share anywhere, `https://<your link subdomain>/download`: phones open the app, or the App Store / Google Play when it isn't installed; computers go to your website, or to a page with your store buttons. Setup prints it at the end. It's an ordinary link you can edit in the dashboard (Links), and running setup again never undoes your edits.
- **Your website, for computer visitors.** Setup asks for the company website once (`acme.com` is enough; Enter skips) and saves it on the apps. Not asked with `--yes`, or when Clikgate already has one.
- Installs `clikgate_flutter` ^2.1.5 (the other SDKs stay 2.1.3).

## 2.1.4

- **URI scheme, set up for you.** Setup finds the app's scheme (in Clikgate or the project) or suggests one from the link subdomain, adds it to Info.plist and AndroidManifest.xml (Expo: `scheme` in app.json), and saves it on the Clikgate apps after the files are written. The link page can then offer "Open in app".
- **App Store ID, filled in for you.** For an iOS app on the App Store, setup finds it by bundle ID and saves the App Store link, so visitors without the app go to the App Store. Not published yet: a manual step says what to do later.
- **Dropped connections are retried.** Requests to Clikgate are retried twice (after 1 and 3 seconds) when the connection drops or Cloudflare reports the origin unreachable, with one `Idempotency-Key` per request so a retry is never applied twice.
- Installs `clikgate_flutter` ^2.1.4 (the other SDKs stay 2.1.3).

## 2.1.3

- Installs the 2.1.3 SDKs (constraints `^2.1.3` / `~> 2.1`).
- The Play App Signing fingerprint is now found under Play Console › Protected with Play › Play Store protection ›
  Manage Play app signing (Google renamed the page). The setup prompt and `doctor`'s `wrong_fingerprint` fix say so.

## 2.1.2

- Installs the 2.1.2 SDKs. Free plan apps get `yourapp.ciz.ng` (was `yourapp.clk.ng`) as their link domain, and
  `ciz.ng` is treated as a shared domain. Constraints `^2.1.2` / `~> 2.1`.

## 2.1.1

- Installs the 2.1.1 SDKs (existing users: the first launch says how and when the app arrived on the phone, so people
  who had the app before Clikgate aren't counted as new installs). Constraints `^2.1.1` / `~> 2.1`.

## 2.1.0

- **Also runs as `dart run clikgate_flutter`** (Flutter projects, no Node.js): the same code compiled with Bun into
  self-contained binaries (`scripts/build_setup_binaries.sh`), downloaded and verified by `clikgate_flutter`. When
  `CLIKGATE_SETUP_COMMAND` is set (the Flutter runner sets `dart run clikgate_flutter`), `--help`, the "Run `…`"
  hints and doctor's fixes (also in `--json`) name that command, and `…:doctor` for doctor. Default unchanged:
  `npx @clikgate/setup`.
- Installs the 2.1.0 SDKs, which contain the Engage features (no separate Engage package exists any more; the command
  never installed one). Constraints `^2.1.0` / `~> 2.1`; doctor's minimum is 2.1.0.
- **Uninstall tracking without notification permission (iOS).** The 2.1.0 SDKs get a push token by themselves
  (`automaticPushToken`). Setup now adds `aps-environment` (Push Notifications capability) to the entitlements it
  edits, always (`development` in Debug, `production` in Release; an existing value is kept), and the one line that
  passes the APNs token to Clikgate to a UIKit AppDelegate (Swift or Objective-C) when missing:
  `Clikgate.shared.setPushToken(deviceToken:)` for iOS apps, `ClikgateRN.setPushToken(deviceToken:)` for React Native
  and Expo with `ios/` (Expo's `ExpoAppDelegate` gets a `public override` that calls `super`). Flutter needs no line
  (the plugin forwards the token). SwiftUI apps without an AppDelegate get a manual step. Running setup again changes
  nothing. New doctor warnings `ios.push.aps_environment` and `ios.push.token_forward` (the latter not for Flutter).

## 2.0.0 (unreleased)

- **Breaking: installs the 2.0.0 SDKs, where `track()` was removed in favour of `goal()`.** Android, iOS, Flutter and React Native 2.0.0 (`~> 2.0` for the pod); doctor's minimum versions follow, so projects on 1.x get a warning to upgrade. The setup command never wrote `track()` calls, so no generated code changes. This is the first public release.
- **Android backup rules are merged.** An app that declares its own `android:fullBackupContent` / `android:dataExtractionRules` (every Android Studio template) no longer fails the manifest merge after setup: Clikgate's excludes go into the app's backup rules files (a missing file or `<cloud-backup>` / `<device-transfer>` section is created) and the attributes are listed in `tools:replace`. Running setup again changes nothing. New doctor check `android.backup_rules`.
- Next steps add "Identify signed-in users": Path A by default (a token from the server's `createIdentityToken`, then `identifyUser`), Path B mentioned (`getInstallationId()` sent to the business's server), with the guide link https://clikgate.com/docs/identify-users. The generated code never had `track()`; tests now assert it stays out.

## 1.1.1 (unreleased)

- Installs the SDK patch releases: Android, iOS and Flutter 1.5.1, React Native 1.6.1 (one tap is one
  click, X `twclid`). Doctor's minimum versions follow. Nothing else changes.

## Unreleased

- **Websites: `npx @clikgate/setup website`.** Detects Next.js, Express, Laravel, Django,
  Spring Boot, ASP.NET Core, WordPress and Shopify themes by their package files (also a few folders down in a
  monorepo); when nothing is recognised it asks "Does your website have its own server?". With a server it adds the
  `/cg/keep` route with the framework's Clikgate server SDK and `data-server-endpoint="/cg/keep"` on the web script
  tag (found in the project, or added before `</head>` in the layout). WordPress and Shopify get no edits: the
  plugin and the app keep the click ID themselves. New flags: `--website-server <framework|none>`, `--web-key
  <cgw_test_…>`. The server SDK is never added as a dependency; the install command is printed. Anything the
  command can't place safely is a manual step with the exact code. `data-days` is never written (the web script's
  default is now 30 days).
- The summary's next steps show how to send goals: one `goal()` call per SDK with the `Provider` enum
  (`Clikgate.goal("purchase", reference = "T123456", provider = Provider.PAYSTACK)` on Android). The SDKs'
  `payment()` method is gone; a Payment goal is reported with `goal()`.

## 1.1.0 (unreleased): app link subdomains

- **Free plan app subdomains (folded into this unreleased version).** On the Free plan the app's live
  hostname is `yourapp.ciz.ng`: release builds get it from `app_link_domains.release`, debug builds still get
  `yourapp.dev.ciz.to` from `app_link_domains.debug`. `yourapp.ciz.ng` is an app subdomain, not a shared domain
  (the shared-domain check stays an exact match on `ciz.to`, `ciz.ng`, `dev.ciz.to`), so setup writes it
  and doctor passes it. Offline mode accepts `--domain yourapp.ciz.ng` and derives `yourapp.dev.ciz.to` for debug
  builds. Prompts and messages name the plan's parent (`ciz.to` or `ciz.ng`) from the server's `link_hostnames`.

- **App links on the app's own subdomain.** Release builds get the hosts in the app's
  `app_link_domains.release` (`yourapp.ciz.to` plus the organisation's active custom domains), debug builds
  also `app_link_domains.debug` (`yourapp.dev.ciz.to`). Never a shared domain (`ciz.to`, `ciz.ng`,
  `dev.ciz.to`), on iOS entitlements and Android intent filters alike. Each platform's files get only its own
  app's hosts.
- An unconfirmed link subdomain (apps from before 1.1.0) is confirmed after asking, with
  `PATCH /v1/apps/{id} {"link_subdomain"}`; another name is checked with `GET /v1/link-subdomains/availability`.
  `--yes` confirms the suggestion.
- The shared-domain opt-in (`sdk-settings`) is gone.
- Offline mode: `--domain yourapp.ciz.to,go.acme.com`; the debug host is derived (`yourapp.dev.ciz.to`). A
  shared domain in `--domain` is refused.
- Existing shared-domain entries are reported as manual steps, never removed.
- **doctor:** `android.shared_domains`, `ios.shared_domains` and `expo.shared_domains` warn "remove this: shared
  domains can't open your app". Test-domain checks accept any `*.dev.ciz.to`. Signed in, the setup check's
  `domains[]` holds the app's subdomains (their AASA / assetlinks must contain the app), and
  `clikgate.<platform>.link_subdomain` fails while the subdomain is unconfirmed (`link_subdomain_not_confirmed`).
  The `not_listed_on_shared_domain` and `shared_domain_file_full` fixes are removed.
- **Device sign-in:** prints that the approval page asks for the authenticator code when the account uses
  two-factor; after a minute of waiting, reminds the person to approve in the browser. Polling is unchanged.
- Writes the 1.5.0 SDKs: `clikgate_flutter ^1.5.0`, `@clikgate/react-native ^1.6.0`,
  `com.clikgate:clikgate-android:1.5.0`, `pod 'Clikgate', '~> 1.5'`.

## 1.0.0 (unreleased)

First release of `npx @clikgate/setup`.

- Sets up Flutter, React Native, Expo, native Android and native iOS projects:
  - browser sign-in (RFC 8628 device flow; the token is kept in memory only);
  - app matching or creation, and signing details;
  - link domains, with the shared-domain opt-in;
  - plan, diff and confirm, then apply and install;
  - doctor, and a summary that ends "Clikgate sees every click. Setup complete."
- Writes the current mobile SDKs, which include the shared-domain browser fallback:
  - `clikgate_flutter ^1.4.0`;
  - `@clikgate/react-native ^1.5.0` (Expo plugin with `testLinkDomain`);
  - `com.clikgate:clikgate-android:1.4.0` (plain or version-catalog `clikgate = "1.4.0"`);
  - `pod 'Clikgate', '~> 1.4'`.
- `dev.ciz.to` goes only into debug manifests and Debug entitlements.
- The SDKs' `platformDomainBrowserFallback` option is never written, so it keeps its default (on).
- An existing older SDK constraint is never rewritten. Setup reports it as a manual step, and doctor warns (`sdk.version`).
- `doctor --json`: schema `schema/doctor-report.schema.json`, `schema_version` 1.
- Offline mode (`--sdk-key cg_sdk_test_… --domain …`) refuses live keys. Extra flags: `--no-install`, `--no-wait`.
- Doctor's fix for a missing iOS dependency without a Podfile points to Xcode's "Add Package Dependencies" (the Swift package can't be added by the command).
