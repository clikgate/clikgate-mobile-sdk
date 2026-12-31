# Clikgate iOS SDK — integration guide

Deep links (Universal Links and custom schemes), deferred deep links, install attribution, goals,
identifyUser, referee-side referral calls and push-token registration for uninstall tracking — the things that
must happen on the device. In-app messages are a separate add-on, **Clikgate Engage**, installed on top of the SDK
(section 7c). Referrer-side features (the user's invite link and stats,
leaderboards, promo codes, share helpers) are **not** in the core SDK: the recommended path is your
backend calling the Clikgate control-plane API; apps without a backend can use the **Engage
features** (`ClikgateEngage`, section 7b), which ship in the same package. See [engage.md](engage.md). (The Engage
helpers are part of the Clikgate SDK itself; the in-app messages add-on is installed separately.)

- iOS 13+ devices. Build with **Xcode 26 or newer** (Swift 6.2; clean under strict concurrency): App Store
  submissions need the iOS 26 SDK, and CI builds and tests only with Xcode 26.
- No third-party dependencies. Size budgets (arm64, `-Osize`, every public API in use): core
  < 410 KB (measured 385.4 KB in 2.1.0), Engage features < 95 KB (measured 92.4 KB), each measured on its own module.
- It never shows the ATT prompt or the notification-permission prompt.

## 1. Install

**Swift Package Manager**: add `https://github.com/clikgate/clikgate-ios-sdk` (the SPM mirror: `Package.swift`,
`Sources`, `LICENSE` and `ios/README.md` from this repository) from version `2.3.0`, and link the `Clikgate` product. It contains two modules: `Clikgate` (core) and
`ClikgateEngage` (the Engage features, section 7b; `import ClikgateEngage` only if you use them).

**CocoaPods** (version 2.1.7 and earlier only)

```ruby
platform :ios, '13.0'
pod 'Clikgate', '2.1.7'   # core and the Engage features
```

CocoaPods' central repository is read-only and takes no new versions, so 2.1.7 is the last one there. Later versions, the
in-app messages (section 7c) and the flow push features (section 8) come with Swift Package Manager or as XCFrameworks.
An app that uses CocoaPods for its other dependencies can still take Clikgate with Swift Package Manager: Xcode
resolves both in the same project. To move:

1. Remove `pod 'Clikgate'` (and `pod 'ClikgateNotificationService'`, if you have it) from the Podfile and run
   `pod install`.
2. In Xcode, add the package above and link the `Clikgate` product to the app target.
3. Code that uses the Engage features now also needs `import ClikgateEngage`.

With CocoaPods the core and the Engage sources are compiled into the one `Clikgate` module, so Engage
code uses `import Clikgate`; with SPM it is `import ClikgateEngage`. For code that builds with both, use the
import in section 7b. Flutter and React Native apps have nothing to do: the Flutter plugin and the React Native
packages carry the native SDK themselves.

**XCFramework**: download `Clikgate-<version>.xcframework.zip` from the GitHub release (or build it with
`ios/scripts/build_xcframework.sh`) and embed it. It's a static framework that includes `PrivacyInfo.xcprivacy`.
Every other module is a static framework of its own, built from the same package; add the ones you use:

| XCFramework | For | Needs next to it | GitHub release |
|---|---|---|---|
| `Clikgate` | the SDK | nothing | `ios-v<version>` |
| `ClikgateEngage` | the Engage features (section 7b) | `Clikgate` | `ios-v<version>` |
| `ClikgatePush` | opened flow pushes and the push opt-out (section 8) | `Clikgate` | `ios-v<version>` |
| `ClikgateNotificationService` | images in flow pushes, in the Notification Service Extension only (section 8) | nothing | `ios-v<version>` |
| `ClikgateMessages` | in-app messages (section 7c) | `Clikgate`, `ClikgateEngage` | `ios-engage-v<version>` |
| `ClikgateEngageBlocks` | the Question and Reveal blocks (section 7c) | `ClikgateMessages` of the same version | `ios-engage-v<version>` |

Each file is named `<XCFramework>-<version>.xcframework.zip`.

## 2. Configure

```swift
import Clikgate

func application(_ application: UIApplication,
                 didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    Clikgate.configure(sdkKey: "cg_sdk_...", options: ClikgateOptions(
        linkDomains: ["inv.myapp.com"],      // every link domain of your group (+ the server's link_domains)
        logLevel: .warning,
        environment: .production,
        pasteboardMode: .off,                // default; .automatic | .pasteControlOnly opt in (§5)
        waitForATT: false,
        attestation: .appAttestIfAvailable,  // or .off (default)
        deferredDeepLinkTimeout: 5))

    Clikgate.shared.onDeepLink { result in  // main thread; deferred and direct links
        if let referral = result.referral { showWelcome(invitedBy: referral.referrerDisplayName) }
        router.open(path: result.path ?? "/", data: result.data)
    }
    return true   // the SDK registers for remote notifications itself (automaticPushToken, §8)
}
```

`configure` returns immediately. Links that arrive before you register `onDeepLink` (the latest 10)
are delivered when you register it. Links that arrive before `configure` are handled right after it.

| Option | Default | Meaning |
|---|---|---|
| `apiBaseUrl` | `https://sdk.clikgate.com` | Override only for a local backend. Must be `https`: any other address is used only in a development build (a simulator, or a build signed for development or testing); App Store and TestFlight builds use the default instead. |
| `linkDomains` | `[]` | Universal Link hosts: **every** link domain of your Clikgate domain group, each also in Associated Domains (§3). The server's `link_domains` are added to these. |
| `logLevel` | `.warning` | `.verbose` `.debug` `.info` `.warning` `.error` `.none`. Keys, tokens and pasteboard contents are never logged. |
| `environment` | `.production` | Logs a warning if it doesn't match the SDK key's app. |
| `pasteboardMode` | `.off` | Clipboard deferred deep link, opt-in since 1.2.0. See §5. |
| `waitForATT` | `false` | Waits up to 30 s for *your* ATT prompt before the first `/install`. |
| `attestation` | `.off` | App Attest, when the device supports it and your app's settings enable it. |
| `deferredDeepLinkTimeout` | `5` s | How long `attribution()` waits on the first launch. |
| `automaticPushToken` | `true` | While uninstall tracking is on, calls `registerForRemoteNotifications()` on each launch (no prompt). See §8. |

## 3. Universal Links and URL schemes

1. In Xcode, under **Signing & Capabilities → Associated Domains**, add `applinks:inv.myapp.com` for each
   Clikgate link domain. Clikgate serves the `apple-app-site-association` file once your app's Team ID and
   bundle id are set in the dashboard. **Several link domains**: when your domain group has aliases (e.g.
   `ybr.ng` and `go.yourbrand.com`, where `ybr.ng/a8K2` and `go.yourbrand.com/a8K2` are the same link), add
   `applinks:ybr.ng` *and* `applinks:go.yourbrand.com`, and list both in `linkDomains`. Clikgate serves `apple-app-site-association` and `assetlinks.json` on every active domain of the group, but the OS opens your app only for the domains the app itself declares. The SDK also adds the domains the server lists in `/v1/sdk/config` (`link_domains`, cached with the config, compared case-insensitively) and logs a warning naming each server domain missing from `linkDomains`: add it to `linkDomains` and to Associated Domains.
2. Add a URL scheme (**Info → URL Types**, e.g. `myapp`). The interstitial's "Open in app" button opens
   `myapp://<path>?cg_click_id=…`.
3. Forward both to the SDK. `handle(url:)` and `continue(userActivity:)` return `true` for Clikgate links;
   the result arrives on `onDeepLink`.

```swift
// AppDelegate (no scenes)
func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
    Clikgate.shared.handle(url: url)
}
func application(_ application: UIApplication, continue userActivity: NSUserActivity,
                 restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
    Clikgate.shared.continue(userActivity: userActivity)
}

// SceneDelegate
func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    options.userActivities.forEach { Clikgate.shared.continue(userActivity: $0) }
    options.urlContexts.forEach { Clikgate.shared.handle(url: $0.url) }
}
func scene(_ scene: UIScene, continue userActivity: NSUserActivity) { Clikgate.shared.continue(userActivity: userActivity) }
func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    URLContexts.forEach { Clikgate.shared.handle(url: $0.url) }
}

// SwiftUI
.onOpenURL { Clikgate.shared.handle(url: $0) }
.onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { Clikgate.shared.continue(userActivity: $0) }
```

A URL counts as a Clikgate link when its host is in the link domains, or when it uses one of your app's
schemes and carries `cg_click_id`. Other URLs return `false` without a network call.

**App link subdomain.** Your app opens links from its own link subdomain (`yourapp.ciz.to`,
shown in the dashboard under Connect › Apps › your app › Link subdomain), its test subdomain `yourapp.dev.ciz.to` (debug
builds only) and your verified custom domains. Declare those, and never a shared domain (`ciz.to`, `ciz.ng`,
`dev.ciz.to`): their app-links files list no customer app, so they can't open yours, and
`npx @clikgate/setup doctor` warns "remove this: shared domains can't open your app". Links on shared domains
still work through the browser, the store and deferred deep links.

**Deep links and basic attribution on every plan.** Deep links into your app are included on
every plan: direct links (App Links / Universal Links / your URI scheme) without a limit, and deferred deep links up to
your plan's monthly allowance (Pricing; no monthly cap on Growth and up). On Free your app's link subdomain is
`yourapp.ciz.ng` (release builds); debug builds use `yourapp.dev.ciz.to` on every plan. `yourapp.ciz.ng` is your
app's own subdomain, not the shared domain `ciz.ng`, so declare it like `yourapp.ciz.to`; the setup command does.
Basic install attribution (which link, campaign or creator brought each install) and goals work on every plan, up to
the plan's allowance; re-engagement and the advanced app reports need Growth. Only when attribution is
switched off for the app does the SDK run in deep-link-only mode: `Clikgate.shared.goal(...)` then logs one warning and does
nothing (no error, nothing is sent), and attribution reads `organic`. `Clikgate.shared.isFeatureEnabled(ClikgateFeatures.appAttribution)` tells you which mode the app is in.
Once the monthly deferred deep link allowance is used, new installs open your home screen: the SDK gets its normal
"no deferred link" result, never an error. Links that open your app for people who already have it are sent with
the click they came from, so one tap is one click.

**Password and country-restricted links.** A Universal Link opens your app without Clikgate's
redirect, so the SDK asks the server first. A **password link** opens in Safari (the password page; your app gets
nothing). A link **blocked for the visitor's country** (or by a block rule) arrives on `onDeepLink` with
`result.blockMessage` set and no `path`, `clickId` or `link`: show the text and don't route.

```swift
Clikgate.shared.onDeepLink { result in
    if let message = result.blockMessage { showNotice(message); return }
    router.open(result.path, result.data)
}
```

**Shared-domain links of other organisations (1.4.0).** `ciz.to`, `ciz.ng` and `dev.ciz.to`
are shared by many Clikgate customers, so iOS can open your app for another organisation's link. When
the server says the link isn't yours (`matched: false`), the SDK shows it in an in-app
`SFSafariViewController` over your top view controller (never `UIApplication.open`, which would hand
the Universal Link straight back to your app). `onDeepLink` isn't called; instead the SDK posts
`Clikgate.browserHandoffNotification` on the main thread with the link's `URL` as `object` (observe it
early; it isn't buffered):

```swift
NotificationCenter.default.addObserver(forName: Clikgate.browserHandoffNotification, object: nil, queue: .main) { n in
    if let url = n.object as? URL { Analytics.log("clikgate_handoff", url.host ?? "") }
}
```

Turn it off with `ClikgateOptions(platformDomainBrowserFallback: false)` (the link is dropped, as
before). Custom domains and matched links are unaffected. The SDK links `SafariServices` (a system
framework).

## 3a. Replacing Firebase Dynamic Links

Firebase Dynamic Links shut down on August 25, 2025: `page.link` links now answer 404 and the Dynamic Links
APIs no longer work (Firebase's FAQ, https://firebase.google.com/support/dynamic-links-faq, checked 2026-11-05).
Old `page.link` addresses can't be moved; Google owned them. Links on a custom domain you own can be served by
Clikgate with the same paths: the link import's Firebase Dynamic Links preset adds your links and reports each old and new address. The
app side is a small swap:

| Firebase Dynamic Links | Clikgate |
|---|---|
| `page.link` or your domain in the app's associated domains | your app's link subdomain (and verified custom domains) in the app's associated domains |
| create links with `buildShortDynamicLink` or the REST API | create links in the dashboard, with the Clikgate API (`POST /v1/links`, server SDKs `links.create`) or, without a backend, the Engage features' referral links |
| read `link` from the received dynamic link | read `path` and `data` from the Clikgate deep link (`url` is the link that opened the app) |
| deferred link on first launch through the same callback | the same: the deferred link arrives on `onDeepLink` with `isDeferred` set |
| `utm_*` and `st` / `sd` / `si` link parameters | the link's tags and preview, set when the link is created (the import maps them) |

```swift
// Before: Firebase Dynamic Links
func application(_ application: UIApplication, continue userActivity: NSUserActivity,
                 restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
    guard let url = userActivity.webpageURL else { return false }
    return DynamicLinks.dynamicLinks().handleUniversalLink(url) { dynamicLink, _ in
        if let link = dynamicLink?.url { self.route(link) }
    }
}
func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
    if let link = DynamicLinks.dynamicLinks().dynamicLink(fromCustomSchemeURL: url)?.url { route(link); return true }
    return false
}

// After: Clikgate (configure once at launch, section 2)
Clikgate.shared.onDeepLink { result in
    if let message = result.blockMessage { showNotice(message); return }
    router.open(result.path, result.data)    // result.isDeferred is true for the first launch after install
}
func application(_ application: UIApplication, continue userActivity: NSUserActivity,
                 restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
    Clikgate.shared.continue(userActivity: userActivity)
}
func application(_ app: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
    Clikgate.shared.handle(url: url)
}
```

Scene and SwiftUI apps forward the same two calls (section 3). Then remove the `FirebaseDynamicLinks` package or
pod, the `applinks:….page.link` Associated Domains entry and `FirebaseDynamicLinksCustomDomains` from Info.plist,
and add `applinks:` entries for your Clikgate link domains. Firebase Analytics, Crashlytics and Messaging are
unaffected. Test with "See it live" in the dashboard (Developers › SDKs › Test your app) and a `cg_sdk_test_…` key.

## 4. Attribution

```swift
let attribution = try await Clikgate.shared.attribution()   // .attributed / .organic / .pending
Clikgate.shared.attribution { result in ... }               // completion-handler variant
```

On the first launch this waits up to `deferredDeepLinkTimeout` for the server. If the server doesn't
answer in time it returns `.pending`; the deferred deep link still arrives on `onDeepLink` later.

## 5. Deferred deep links on iOS: clipboard (opt-in)

Off by default since 1.2.0: the SDK touches the pasteboard only when you set `pasteboardMode` to
`.automatic` or `.pasteControlOnly` **and** clipboard deferred linking is switched on for the app in the
dashboard (Connect › Deep linking › Link behaviour › "iOS interstitial: pasteboard matching"; `pasteboard_matching`,
per app, off by default). Probabilistic matching never runs on iOS, so
without it a deferred deep link needs a Universal Link, Apple Ads or a code.

The landing page copies `https://<link domain>/_cg/p/cgdl_…` only after the user taps **Open in app**.
On the first launch only:

- `.automatic`: the SDK checks `UIPasteboard.detectPatterns` (no prompt) and reads the pasteboard only if a
  web URL is likely. **On iOS 16+ the user sees the system prompt** "“<Your app>” would like to paste from
  “Safari”" with **Allow Paste** / **Don't Allow** (wording varies by iOS version and language; users can
  change it under Settings › <Your app> › Paste from Other Apps). Explain this on your onboarding screen if
  you use it. While consent is still unknown in a consent region the token stays on the device and is sent
  only after `attribution` is granted (dropped on deny).
- `.pasteControlOnly`: the SDK never reads automatically. Show the system Paste button instead (no prompt);
  a match delivers the deferred link on `onDeepLink`:

```swift
let paste = ClikgatePasteControl(showsLabel: true)        // UIPasteControl on iOS 16+
paste.onPaste = { found in if !found { showNoInviteFound() } }
view.addSubview(paste)
```
- `.off`: the SDK never touches the pasteboard.

**What the dashboard measures.** When the paste flow runs, the first `/install` also says what the paste
step saw (`pasteboard_outcome`; never the pasteboard contents), so the dashboard can show the app's iPhone
match rate:

- **Matched from the clipboard** (`token_found`): the link the landing page copied was on the pasteboard.
- **Didn't tap Open in app** (`no_link`; or copied something else first): no link was on the pasteboard, so nothing was read.
- **Something else was on the clipboard** (`no_token`): the pasteboard held something, but not a Clikgate link.
- **Declined the paste prompt** (`denied`): the user tapped **Don't Allow** on the paste prompt.
- **Waiting for the Paste button** (`paste_control`): `.pasteControlOnly`, no automatic read; a tap on the Paste button can
  still match later.
- **Link token expired or already used** (worked out by the server): a token was sent but had expired or was already used.

Nothing is sent with `.off`, when the dashboard setting is off, or when the user opted out or denied
consent. How it works end to end: https://clikgate.com/docs/deferred-deep-links-iphone

## 5a. Consent (1.2.0)

```swift
Clikgate.shared.setConsentRegion("DE")              // optional hint: EEA, UK or a country code
Clikgate.shared.setConsent(analytics: .granted, attribution: .granted,
                           adUserData: .denied, adPersonalization: .denied)   // nil = unchanged
let consent = Clikgate.shared.getConsent()            // + region, isRequired (nil while unknown)
```

- Purposes: `analytics`, `attribution`, `adUserData`, `adPersonalization`; each `.granted`, `.denied` or
  `.unknown` (default). Stored on the device and sent with every request.
- Whether consent is **required** comes from the app's consent mode in Clikgate (EEA, UK and Switzerland
  by default) for the device's region (your hint, else the IP country). Before the first config, only a
  hint in those regions counts.
- Required and `attribution` **unknown**: the SDK buffers on the device (up to 7 days or 1,000 goals) and
  sends nothing identifying (no install, open, goals; `/config` without the installation id). Clikgate
  links still open the right screen (delivered locally with their query parameters). **Granted** flushes
  the buffer; **denied** drops it (one anonymous install count if the organisation enabled it).
- `setTrackingEnabled(false)` still wins over consent.
- Calls refused because of consent fail with `ClikgateError.consentRequired` (`consent_required`).
- All consent calls work before `configure`.

## 5b. Google click ids, version policy, identity checks

- `gclid` / `gbraid` / `wbraid` in a Clikgate link that opens the app are sent with the install, the
  `/resolve` call and the next app open (Google Ads conversion uploads).
- LinkedIn `li_fat_id`, Snap `ScCid` and X `twclid` arrive in the same Clikgate links when your app passes ad click IDs
  (dashboard, per network); they reach Clikgate inside the launch / resolved URL, unchanged.
- Clikgate tells old SDK versions to update: a deprecated version logs a warning once per launch; a blocked
  version logs an error and only makes basic calls (links then open locally; goals only if Clikgate allows them). Calls a blocked version may
  not make fail with `ClikgateError.sdkVersionBlocked`.
- Identity checks use App Attest (`attestation: .appAttestIfAvailable`), Apple DeviceCheck tokens and the
  IDFV only, when `analytics` consent allows (or the organisation's basis is fraud prevention) and identity
  checks or App Attest are enabled. No hardware or OS fingerprint signals.

## 5c. Firebase forwarding, sales metadata, Google on-device measurement

```swift
// Before or after configure, on every launch:
Clikgate.shared.enableFirebaseForwarding(ClikgateFirebaseForwardingOptions())
```

- Needs Firebase Analytics in your app (looked up at runtime, no dependency), GA4 forwarding switched on in
  Clikgate, and `analytics` consent. Logs `clikgate_attribution` once per install (`cg_source`,
  `cg_medium`, `cg_campaign`, `cg_channel`, `cg_link_id`, `cg_match_type`), sets `cg_first_source` /
  `cg_first_campaign`, and reports Firebase's app instance id to Clikgate for server-side GA4.
- Sales tracking (Paystack, Flutterwave): add `Clikgate.shared.attributionMetadata()`
  (`["cg_click_id": …, "cg_link_id": …]`) to the transaction's `metadata` / `meta`. Empty when nothing is
  attributed or consent doesn't allow attribution.
- Google on-device conversion measurement: link Google's `GoogleAdsOnDeviceConversion` SDK yourself, then
  call `Clikgate.shared.enableGoogleOnDeviceMeasurement()` **before** `configure` on the first launch. The SDK
  asks it for the installation's aggregate conversion info and passes it to Clikgate with the install (not
  when `adUserData` is denied). You give first-party data to Google's SDK yourself; Clikgate never sends raw
  email or phone numbers.

## 6. Identify your users, opt-out

Optional: you need it for labels and the person timeline, referrals and leaderboards that need a verified user, and
"existing customer" checks. Anonymous users are tracked by click or installation without it. The customer ID is your
own internal user ID (never an email, phone, BVN or NIN), the same on app, website and server. Full guide:
https://clikgate.com/docs/identify-users

**Path A: identity token (the default).** Your server makes the token in one line with the server SDK (Node
`createIdentityToken`, Python `create_identity_token`, PHP `\Clikgate\IdentityToken::create`, Java / .NET
`IdentityTokens.create` / `Create`, Go `CreateIdentityToken`; the secret is `CLIKGATE_IDENTITY_SECRET`, or `CLIKGATE_IDENTITY_SECRETS` for
several apps, on the server only) and returns it in the sign-in response and the "current user" response the app
already calls at open. The app passes the newest token:

```swift
Clikgate.shared.identifyUser(customerId: user.id, identityToken: me.clikgateIdentityToken)  // after sign-in, and at app open
Clikgate.shared.identifyUser(label: "Ada (VIP)")      // just the label (the customer ID is kept; Growth and up)
Clikgate.shared.identifyUser(customerId: nil)         // sign-out
Clikgate.shared.setTrackingEnabled(false)             // stops everything; tells Clikgate to erase device data
```

The token is `base64url_nopad(HMAC_SHA256(identity_secret, "<customer_user_id>.<issued_at>")) + "." + issued_at`,
always made on your server, never in the app. It lasts 30 days by default; no forced refresh.

**Path B: installation ID (no secret, no token).** The app sends this installation's ID with the sign-in request
(and at every signed-in app open); your server calls the server SDK's
`identifyUser({appId, installationId, customerId, label?})`:

```swift
let installationId: String? = try await Clikgate.shared.installationId()
// or: Clikgate.shared.installationId { result in … }   (Result<String?, ClikgateError>, main queue)
```

`installationId()` returns the random UUID the SDK created at first launch (kept in the Keychain) and sends with every
call (not personal data; allowed in private mode). Right after `configure` it waits for the first launch's config
answer (a few seconds at most; offline it answers at once) and never blocks the main thread. A reinstall gets a new ID
(the previous one goes to Clikgate as `keychain_previous_installation_id`). It returns `nil` when tracking is off
(`setTrackingEnabled(false)`, consent denied or not given yet where it's required, or deep-link-only mode): your
server then skips `identifyUser`. It throws `not_configured` before `configure`.

**Installation header (2.1.6).** Instead of sending the installation ID in your own field, send the
`Clikgate-Installation` header with the sign-in request and with signed-in requests to your own server. Its value is
`<app ID>:<installation ID>`: the Clikgate app ID from the SDK's config and the installation ID above, so your server
knows which app (and platform) is calling without mapping platforms to Clikgate app IDs; the server SDK reads it.
Send it only to your own backend, over HTTPS, never to third parties (analytics, ad or other SDK endpoints).

```swift
// URLSession: add the header to requests to your own API only
var request = URLRequest(url: URL(string: "https://api.example.com/sign-in")!)
if let h = await Clikgate.shared.installationHeader() {
    request.setValue(h.value, forHTTPHeaderField: h.name)
}
```

`installationHeader()` is `nil` in exactly the cases where `installationId()` is (tracking off, consent denied or not given yet where it's
required, deep-link-only mode), and also when the app ID isn't known yet (an offline first launch before any config
was received). Right after `configure` it waits a few seconds at most for the first config, never on the main
thread; offline it uses the config cached by an earlier launch. It never throws: `nil` before `configure`. Leave the header out when it's
`nil`.

**One installation ID per app.** The Keychain items are named after the bundle identifier
(`com.clikgate.installation-id.<bundle ID>`), so two apps of the same team never share an installation ID, even when
they share a Keychain access group (an item saved without an access group goes to the app's first Keychain access
group, and a search without one looks in all of them). The item without a bundle identifier written by SDKs before
2.1.6 is ignored and left in place.

**No SKAdNetwork / AdAttributionKit updates from goals.** The SDK doesn't set postback conversion values. To get
postback copies, add to `Info.plist`:
- AdAttributionKit: the `AdAttributionKit` dictionary with `AttributionCopyEndpoint` = `https://<your Clikgate domain>`.
- SKAdNetwork: `NSAdvertisingAttributionReportEndpoint` = `https://<your Clikgate domain>`.

**Apple Ads.** Turn it on in the dashboard (Settings › Features for the organisation, then **Apple Ads attribution** under Connect › Apps › your app; the setting is still called `apple_search_ads` in the API); there is no SDK switch. The SDK requests the AdServices token (iOS 14.3+) when it sends the install, so after the consent grant when consent is required, requests a new one if 24 hours passed since it was fetched, and keeps nothing on the device after sending. It isn't requested when attribution consent is denied. With identity-check consent the install also carries the IDFV, so Clikgate can link an Apple Ads redownload to the earlier install. No ATT prompt is involved.

## 6a. Send goals: one `goal()` method

`goal()` is the one method for every goal, Standard or Payment. Each goal's **kind** is set in the dashboard
(Grow › Goals), never in the call:

- **Standard** goals (sign-ups, bookings, leads, accounts opened) count when they're sent.
- **Payment** goals (anything involving money) count only when your payment provider or your server confirms
  them, with the confirmed amount. From the app, pass the payment `reference` your checkout returned and the
  `provider`; any `value` is ignored.

```swift
Clikgate.shared.goal("account_opened", value: 2_000_000, currency: "NGN", reference: "APP-55231", isFirst: true)

// A Payment goal, from your checkout's success callback:
Clikgate.shared.goal("purchase", reference: transaction.reference, provider: .paystack) { result in
    switch result.status {
    case .counted: break                      // counted
    case .waiting: break                      // a Payment goal waiting for its confirmation
    case .received: break                     // stored, not counted: the name isn't ticked in the dashboard yet
    case .refused: print(result.reason ?? "") // e.g. invalid_argument, payment_goal_needs_confirmation
    }
}
```

The completion gets a `ClikgateGoalResult` on the main queue once Clikgate answers: `status`
(`ClikgateGoalStatus`: `.counted`, `.waiting`, `.received` or `.refused`), `reason` (nil when counted), `goalKind`
(`ClikgateGoalKind`: `.standard` or `.payment`) and `valueIgnored`. Invalid input is refused at once
(`invalid_argument`). If the business has switched off "Allow unknown goal names", a name that isn't set up as a goal is refused with `unknown_goal` (an archived goal with `goal_archived`). That refusal is final: it isn't retried or queued again, and debug builds log "Goal `{name}` isn't set up in Clikgate". The SDK never checks names itself: Clikgate decides. Calling again with the same key and reference while the first call is still queued
completes at once with `.waiting` and reason `already_queued`. Offline, the goal stays queued and the completion waits; if the app quits first the
completion isn't called, but the goal is still sent on the next launch. `.received` (reason `not_counted_yet`, or
`goal_archived`) is a success: the name is stored and counts once you tick "Count this as a goal" in "Seen from your
app and website"; it isn't retried.

**Providers.** `ClikgateProvider` lists the payment providers Clikgate knew when this SDK was released
(`.paystack`, `.flutterwave`, `.monnify`, `.mtnMomo`, `.stripe`, …). For a
provider added later, use `ClikgateProvider.fromString("newpay")` (nil for a malformed key); the server checks
it (`unknown_provider`).

**Payment goals from the app.** A Payment goal sent without `provider` or `reference` is refused
(`payment_goal_needs_confirmation`). Otherwise it waits (`reason: "waiting_for_confirmation"`) until a trusted
source confirms it: your server (`POST /v1/goals/events` or a server SDK payment helper such as
`payments.fromPaystack(...)`), the gateway's webhook, or the WordPress plugin or Shopify app. Clikgate then counts
it with the confirmed amount and currency. With a test SDK key (`cg_sdk_test_…`) the SDK logs one line when a
Payment goal is waiting ("purchase is a Payment goal: waiting for confirmation"), ending "; its value was
ignored" when you sent a value.

**Never put customer data in goal calls; use the business's reference only.** No names, emails,
phone numbers, account numbers or user ids in the key or the reference: `reference` is your own id
for the event (application number, order id, transaction reference).

- **Key:** snake_case, 2–40 characters (`^[a-z][a-z0-9_]*$`), one of the goals defined in the
  Clikgate dashboard (Grow › Goals). An unknown or archived goal is refused by the server (and dropped)
  only when "Allow unknown goal names" is off; otherwise it comes back `.received` (see above).
- **Value** (optional, Standard goals): normal units, never kobo or cents (₦2,000,000 is `2000000`), ≥ 0, at most
  15 significant digits; a `Decimal` (never a `Double`: build it from a string or an integer literal), sent as a decimal string. Whether a value is allowed or required, and how many decimal
  places the currency allows, is checked by the server (rejected goals are dropped and logged).
- **Currency** (optional): ISO 4217; omitted = the goal's default currency.
- **Reference:** 1–128 characters. Omit it and the SDK generates a UUID, which only protects
  against double sends from the app: your backend can't refer to it later (reversals, refunds), so
  pass your own when you have one. A second goal with the same key and reference is ignored.
- **isFirst** (optional): your statement that this is the customer's first such event (for
  "click to first purchase"). Clikgate never checks it against an identity.
- Delivery: queued on disk (up to 1,000 / 1 MB), sent in batches (at 20, every 15 s in the foreground, on
  background and on launch) and retried, attributed to the latest Clikgate link that opened the app, else the
  install. Goals sent before the first install completes wait in the queue. Consent: while
  consent is required and `attribution` is unknown, goals wait on the device (up to 7 days); on deny
  they're dropped.
- **Private mode** (an organisation setting for banks, insurers, lenders and health): `goal()`
  works as usual, while the customer ID of `identifyUser()` is not sent (labels only when your organisation allows labels in private mode) (one warning
  in debug builds). Send outcomes and values through `goal()`.
- Goals completed on your server (a loan disbursed days later) should be sent by your backend
  (`POST /v1/goals/events`) with the click id from `attributionMetadata()`, saved with your own
  application when the user starts it.

## 7. Referrals (referee side)

```swift
let referral = try await Clikgate.shared.referrals.applyCode(programId: "rpg_...", code: "ADA42")
let referredBy = try await Clikgate.shared.referrals.referredBy()
```

Both are tied to this installation and need the first install to have completed. Each has a
completion-handler variant.

**Already invited by someone else.** A new user is credited in one referral programme only: the first
whose link or code they used. A later link or code from another programme is recorded with status
`already_referred` (final: it never qualifies), and `applyCode` returns that referral as a success, not an error.
`referredBy()`, the deferred deep link and the attribution carry it too, with `winningReferralId` (the referral that
got the credit) when the server names it. Check `isAlreadyReferred` and show "You were already invited by someone
else" instead of a thank-you. The `already_referred` *error* is different: a code typed twice in the same programme.

```swift
if referral.isAlreadyReferred { showMessage("You were already invited by someone else") }
```

Errors are `ClikgateError` with `code`, `message`, `status` and `param`:
- Backend codes (`code_not_found`, `already_referred`, `window_expired`, `self_referral`,
  `program_paused`, `manual_entry_disabled`, `referrer_blocked`, …).
- SDK codes:
  - `feature_disabled`: the feature is switched off for the app (`error.feature` names it)
  - `not_configured`
  - `install_pending`: the first install hasn't completed yet
  - `opted_out`
  - `network_error`
  - `timeout`
  - `invalid_argument`

Creating the user's own invite link, "my referral stats", leaderboards and promo codes are referrer-side
features. Do them from your backend with the control-plane API (recommended), or with the Engage features
(section 7b) if the app has no backend. Identity-check signals are server-to-server only: there is no SDK
API for them (the hashing pepper must never ship in an app).

## 7a. Feature switches

Your organisation can switch features off per app. The SDK keeps the switches from `/v1/sdk/config`
(cached; refreshed on launch, at most hourly):

```swift
if Clikgate.shared.isFeatureEnabled(ClikgateFeatures.referrals) { showEnterCodeField() }
```

- Before the first config fetch, and for keys an older server doesn't send, `referrals`,
  `leaderboards`, `offline_codes`, `app_attribution` and `deep_linking` count as on; everything else is off.
  Unknown keys are off.
- A call to a switched-off feature throws `ClikgateError` `feature_disabled` (with `feature` set)
  **without a network call**. You only need `isFeatureEnabled` to hide UI.
- If the cached config is out of date, the server answers `feature_disabled` and the SDK reports the same
  error, treats the feature as off and refreshes the config in the background.

## 7b. Engage features (apps without a backend)

Nothing extra to install: the Engage features are in the `Clikgate` package (there is no
separate Engage product or subspec).

```swift
import Clikgate
#if canImport(ClikgateEngage)
import ClikgateEngage   // SPM and the XCFramework; with CocoaPods, Engage is part of the Clikgate module
#endif

let link = try await ClikgateEngage.referrals.createLink(programId: "rpg_...", displayName: "Ada")  // code, url, shortUrl
let byDefault = try await ClikgateEngage.referrals.createLink()                  // the default referral programme, no ID needed
let stats = try await ClikgateEngage.referrals.myStats(programId: "rpg_...")     // clicks, installs, qualified, …
let mine = try await ClikgateEngage.referrals.myLink(programId: "rpg_...")       // code, url, shortUrl from the device
try await ClikgateEngage.share.referralLink(link, message: "Join me on MyApp:")  // share sheet; each app gets its own version
let opened = try await ClikgateEngage.share.link("https://inv.myapp.com/summer", app: .whatsapp)  // false = share sheet used
try ClikgateEngage.share.system(text: "Join me on MyApp: \(link.url)")            // plain text, nothing recorded

let lb = ClikgateEngage.leaderboards
let page = try await lb.top(id: "lb_...", period: .current, limit: 50)   // name, metric, period, entries
let me = try await lb.me(id: "lb_...")                   // rank (nil if unranked), score, pending, gapToNext, periodEndsAt
let around = try await lb.aroundMe(id: "lb_...", radius: 5)
try await lb.setOptOut(programId: "rpg_...", optOut: true)
let embed = try await lb.hostedPageUrl(id: "lb_...")     // signed URL of the hosted leaderboard page, for a WKWebView

let redemption = try await ClikgateEngage.codes.redeem("LAGOS50")   // offlineTouchId, code.kind, referral
```

`createLink()` without a `programId` uses the app's default referral programme (the organisation's when the app
has none of its own), so you can ship invites with no programme ID in the app. Its link is saved on the phone apart
from links of programmes named by ID. `myStats` and `myLink` still take a `programId` (the stats read names one
programme). Link errors to handle: `ClikgateError.noDestination` (the organisation has no website or app yet, so
the link has nowhere to send people), `ClikgateError.planFeatureUnavailable` (the plan doesn't include referrals;
`error.feature` is `referrals`) and `program_not_found` (no default programme).

Engage has no state of its own: it calls the same `/v1/sdk/*` endpoints with the core SDK's context
(installation id, SDK key, identity token), so `Clikgate.configure` must have run and the first install
must have completed (`install_pending` otherwise). Every call has a completion-handler variant (main thread).

Rules:
- A switched-off feature (`referrals`, `leaderboards`, `offline_codes`) fails with `feature_disabled`
  **without a network call**.
- Calls on behalf of the user (`createLink`, `myStats`, `me`, `aroundMe`, `setOptOut`, `hostedPageUrl`)
  fail with `not_identified` until `Clikgate.shared.identifyUser(customerId:identityToken:)` was called.
  If the program requires a verified identity token, the server answers `identity_required` /
  `identity_invalid`.
- `myLink`: the code and share links, returned instantly from the device (no network, no waiting); use it
  for share buttons. `identifyUser` brings the signed-in customer's referral links with its answer and they
  are saved on the device, so even the first `myLink` usually answers at once; if that identify is still on
  its way, `myLink` waits for it rather than sending a request of its own. Only a link that still isn't on the
  device is read from the server (the link alone, without counts). Saved links are refreshed in the
  background at most once a minute, and belong to the signed-in customer (cleared on sign-out or when
  another customer signs in). `myStats`: live counts. With an identity token stored, `myStats` (and a `myLink`
  read) is sent at once, without waiting for the first install or identify.
- Reads (`myStats`, `top`, `me`, `aroundMe`) are cached in memory for 60 s (never on disk);
  `ClikgateEngage.clearCache()` drops them, and every write clears them.
- A network error is retried once; nothing else is retried (a long `Retry-After` comes back as `rate_limited`).
- No UI components: render your own screens.

Details:
- `period` is `.current` (default), `.previous` or a period key (`.key("2026-W43")` or `"2026-W43"`).
  `limit` is clamped to 1…100 and `radius` to 1…25. `me` and `aroundMe` also take `period` and `segment`.
- Leaderboard errors: `leaderboard_not_found`, `referrer_not_found` (the user never had a referral link
  in the program), `period_not_found`, `invalid_segment`, `hosted_page_unavailable` (older server without
  `embed_url`). Link errors: `client_link_creation_disabled`, `referral_link_limit`.
- `codes.redeem` trims the code (3–30 characters; the server ignores case, spaces and dashes). Errors:
  `code_not_found`, `code_expired`, `code_disabled`, `redemption_limit_reached`, `rate_limited`
  (5/hour), or a referral error (`already_referred`, `self_referral`, …) with `error.offlineTouchId` set,
  because the touch was still recorded.
- `share.link(_:message:app:shareUrls:from:)` and `share.referralLink(_:message:app:from:)`
  (`async`): each app Clikgate knows gets its own version of the link (a short ending so Clikgate knows where you shared it), other apps get the plain link, and the share is recorded as a share count (the app and the link; no personal data, never a click). The share sheet asks for the item per app (`UIActivityItemSource`), and its
  completion handler reports the app; Messages and Mail are named by iOS, other apps by their share
  extension. iOS reports "completed" for some apps even after a cancel inside them, so a recorded share
  means "share started". With `app`, WhatsApp (needs `whatsapp` in `LSApplicationQueriesSchemes`),
  Telegram, X and Mail open directly; other apps use the sheet. `shareUrls` takes the link's `share_urls`
  object from your backend (keyed by app, e.g. `"whatsapp"`).
- `share.whatsApp` opens `whatsapp://send?text=…`, else presents the share sheet from the top view
  controller (or `from:`). `share_unavailable` when there is nothing to present from. To open WhatsApp
  directly, list the scheme in `Info.plist` — `canOpenURL` answers `false` for unlisted schemes and Engage
  then always uses the share sheet (which offers WhatsApp too):

```xml
<key>LSApplicationQueriesSchemes</key>
<array>
    <string>whatsapp</string>
</array>
```

## 7c. In-app messages

Messages your marketing team creates in Clikgate and your app draws itself, in your app's own font, colours and
light or dark mode: inline banners, cards and carousels in named places inside your screens, and bottom sheets,
dialogs and full-screen messages over them. They are native views (no web views, no downloaded code). A message
only appears when it carries your organisation's own signature, and once its layout and every image are stored on
the phone and checked.

**Install the add-on.** In-app messages come in a separate add-on, Clikgate Engage, on top of the Clikgate SDK
(which stays exactly as it is, Engage helpers of section 7b included):

- **Swift Package Manager:** from the same package, also link the **`ClikgateEngage`** product.
- **XCFramework:** add `ClikgateMessages-<version>.xcframework.zip` from the add-on's GitHub release
  (`ios-engage-v<version>`) next to `Clikgate.xcframework` and `ClikgateEngage.xcframework`. It is named after its
  module, because `ClikgateEngage.xcframework` is already the SDK's own Engage helpers.

Either way the message API is in the `ClikgateMessages` module:

```swift
import Clikgate
import ClikgateMessages
```

Clikgate Engage 1.2 works with Clikgate SDK 2.1.8 or later (before 3.0). Swift Package Manager holds your app to
that, because the add-on and the SDK come from the same package version. The add-on doesn't check the version again when the app starts, so don't put an Engage build
next to a Clikgate SDK outside that range by other means (a copied framework, for example). The dashboard shows which
apps have the add-on, with which SDK.

**Questions and rewards (optional).** Two blocks come in an add-on of their own, so apps that don't use them don't
carry them: the **Question** block (up to three questions, one at a time: one choice, several choices, a rating of
stars or faces, or a short answer) and the **Reveal** block (a reward under a cover that opens with a tap, with a
code that is copied with a tap). Add it next to Clikgate Engage, always in the same version: with Swift Package
Manager also link the **`ClikgateEngageBlocks`** product; as a binary, add `ClikgateEngageBlocks.xcframework` from the
same GitHub release as `ClikgateMessages.xcframework`.
Install it once when the app starts:

```swift
import ClikgateEngageBlocks

ClikgateEngageBlocks.install()   // any thread, before or after Clikgate starts
```

From then on the app tells Clikgate it can draw the two blocks each time it asks for its messages, and only then is
it sent messages that hold one. An app that never calls `install()` is never sent one, and nothing else about its
messages changes; if a message with a block reaches it all the same, nothing of that message is shown and Clikgate
is told why (`block_not_drawn`). `install()` returns `false`, and changes nothing, when the add-on and Clikgate Engage
aren't the same version. What the blocks report: `inapp_question_answered` (one event a question, sent only when the
person taps the final Submit; a message closed before that sends nothing and asks again next time), `inapp_reveal`
(once per person and message; a message revealed before opens revealed) and `inapp_code_copied`. Answers are your
customers' own words: the SDK never logs them and keeps them only until they are sent. Both blocks work with
VoiceOver (a rating is one adjustable control), and with Reduce Motion on a Reveal opens with one short fade.

**Nothing happens until you publish.** Until your organisation publishes its first message (separately for Test and
Live keys), the message code downloads nothing and draws nothing. Its only network call is one small check per app
launch (in the foreground, with a signing key for the key mode), so an organisation's first message shows at the
next launch rather than when the Clikgate SDK next refreshes its settings. The same holds for an app
that wasn't given your organisation's signing keys (step 1). You can also switch it off yourself: `ClikgateMessages.setEnabled(false)` (any time), or `ClikgateInAppMessagesEnabled` = `NO` in
Info.plist. Deep links, attribution, goals and referrals are never affected.

### One-time setup

1. **Signing keys** (once at start). Every message is signed on your organisation's own servers, with your
   organisation's own keys. The app carries the public halves, and shows a message only when its signature checks
   out against one of them. So nobody else, Clikgate included, can put a message into your app or change one.
   Copy the public keys from Settings › In-app messages › Signing:

   ```swift
   ClikgateMessages.configure(signingKeys: [
       "cgpk_live_…",     // signs Live messages
       "cgpk_backup_…",   // signs Live messages too, and is the only key that can revoke the live key
       "cgpk_test_…",     // signs Test messages, previews and "Show now"
   ])
   ```

   Public keys aren't secret; they belong in your source code. An app takes up to eight (Ed25519 or ECDSA P-256), so
   a new key can ship in an app version before the old one is retired. A text that isn't a public key is left out,
   and without any key no message is asked for or shown. An app built with a live SDK key never accepts a
   message signed with a test key, and the other way round.

2. **Theme** (once at start, after `Clikgate.configure`). "Match my app" messages take every colour and size from
   it, and every message uses your font. Dynamic colours (asset catalogue colours) give both light and dark:

   ```swift
   ClikgateMessages.setTheme(ClikgateMessageTheme(
       fontFamily: "Inter",                     // nil: the phone's system font
       primary: UIColor(named: "Brand"), secondary: .systemTeal, surface: .systemBackground, text: .label,
       accent: .systemOrange, cornerRadius: 12, appearance: .system))
   ```

   The SDK finds the weights of your font among the fonts your app registers and reports them, so the editor only
   offers weights your app has; pass `fontWeights: [400, 600, 700]` to confirm or correct the list. Every weight is
   drawn with your font's own file of that weight (a variable font is set to it), never with a thickened regular;
   a weight your font doesn't have is drawn with the nearest one it has, the same one the previews show. If the
   font isn't a Google font, upload its file once in In-app messages › Theme so previews use it (it is never sent
   to phones).

3. **Pop-up messages.** SwiftUI: put `.clikgateMessages()` on your root view. UIKit: call
   `ClikgateMessages.attach()` once at start. Bottom sheets, dialogs and full-screen messages then show in a window
   of their own above your app's, in the scene in front; your view controllers, keyboard and first responder are
   left alone.

4. **Places.** Add a named place wherever an inline message may appear. An empty place takes no space at all:

   ```swift
   // SwiftUI (iOS 14+)
   VStack(spacing: 12) {
       Header()
       ClikgatePlace("home_top")
       Balance()
   }

   // UIKit: in a stack view, a cell or anywhere with Auto Layout
   let place = ClikgatePlaceView(key: "wallet_card", screen: "wallet")
   stackView.addArrangedSubview(place)
   ```

   Places are listed in the dashboard the first time the app reports them. Keys are lowercase letters, digits and
   `_`, starting with a letter. On iOS 13 with SwiftUI, wrap `ClikgatePlaceView` in a `UIViewRepresentable`.

5. **Screens.** Report each screen by name, so pop-up messages can show "on screen X" or after some seconds on it,
   and never on quiet screens (login, PIN, OTP, password, payment and any screen your organisation lists):

   ```swift
   SomeView().clikgateScreen("wallet")              // SwiftUI
   ClikgateMessages.setScreen("wallet")             // UIKit, in viewDidAppear
   ```

6. **Buttons that open a page in your app.** A button can name a path such as `/wallet/fund?amount=5000`. Give the
   SDK your router in one line; return `false` for a path your app doesn't know, and the button's fallback opens
   instead:

   ```swift
   ClikgateMessages.onOpenPath { path, data in router.open(path, data) }
   ```

   The handler is how a page opens: the SDK hands it the path inside your app, and never asks the system to open a
   link on your app's scheme, because another app on the phone may have registered the same scheme. Without a
   handler, a button that names a page opens its fallback.
   Optionally list the paths your app opens: `ClikgateMessages.registerPaths(["/wallet/fund", "/product/:id",
   "/help/*"])`. A listed path may be a pattern: `:id` or `{id}` stands for any one segment in that place, and a
   last `*` for whatever follows the segments before it (`/help/*` is `/help`, `/help/a` and `/help/a/b`). The
   editor's path picker suggests them, and from then on a button whose path matches nothing in the list (compared
   segment by segment, without its `?name=value` parameters and a last slash) opens its fallback, without your
   handler being asked. With no list, every path goes to your handler.

   A page can be written in three ways, and your app is handed the same thing each time: a path
   (`/wallet/fund?amount=5000`); the page's `https` address (`https://app.example.com/wallet/fund?amount=5000`), which
   is opened as the path and parameters after its host, here `/wallet/fund?amount=5000`; or a link on your app's own
   URL scheme (`yourapp://wallet/fund`), which reaches your handler as the path it names, `/wallet/fund`. The SDK opens the page itself: it keeps
   no list of hosts for this, compares the host of an `https` address with nothing, resolves no link, opens no
   browser and asks nobody where an address leads. Your organisation's signing service decided which addresses it
   signs. A path is segments of letters, digits and `. _ ~ -` with `/` between them, then optional
   `?name=value&…` parameters; a value from a placeholder only ever fills a parameter.

   A button that opens a web page (`https` only) shows it in the system's in-app browser over your app, or in the
   phone's browser when the message says so. Nothing to set up. The address is read as it is signed, in one narrow
   written form: `https://`, a host in small letters (no port, no user name, no IP address, no dot after it), a
   path, `?name=value&…` parameters with each name once, and a fragment, all in printable ASCII; a value from a
   placeholder only ever fills a parameter's value.

7. **Custom actions** (optional): `ClikgateMessages.registerAction("open_kyc") { values in showKYC(values) }`. The keys
   you register are listed in the editor.

8. **Check my setup.** In a debug build with your test SDK key, run it once and see the result in the dashboard:

   ```swift
   ClikgateMessages.checkSetup { steps in steps.forEach { print($0.name, $0.passed) } }
   ```

   It checks the SDK version, the theme, the pop-up host, places, screens, button paths, custom actions, languages,
   a language switch (redrawn within a second) and whether your font has every character of each language. The
   report also names the signing keys the app carries (their ids, which aren't secret), so the dashboard can tell
   you when an app version is missing a key.

### Languages

The SDK follows your app's language, not the phone's. It reads your app's localizations
(`Bundle.main.localizations`) and the language in use (`Bundle.main.preferredLocalizations`) automatically. If your
app switches language itself, tell the SDK; messages on screen are redrawn in the new language at once (or close
when they have no version in it and no fallback):

```swift
ClikgateMessages.configure(languages: ["en-NG", "pcm", "yo", "ha", "ig"], language: "yo")   // optional override
ClikgateMessages.setLanguage("ha")
```

The version shown is the first that exists of: the exact code (`en-NG`), the base language (`en`), the message's
own fallback, your organisation's default. Nigerian Pidgin (`pcm`) never falls back to English unless the message
says so. A text can use one of your app's own translation keys; it's resolved from your app's string files, and the
typed text is used when the key isn't there. Right-to-left languages mirror the message.

### When messages show

Inline messages show whenever their place is on screen and a message is eligible (one per place; higher priority
first, then the one shown least). Pop-up messages show on app open, on a screen, after some seconds on a screen,
after a goal is reached, or after the app is opened from a Clikgate link (also on the first open after install,
once the deferred link is matched), at most one per session by default. Your organisation sets the limits (by
default one message a day and three a week per person) and quiet screens in Settings › In-app messages. A pop-up
message is never shown on a quiet screen, also when the person moved to one in the moment the message took to get
ready.

### Your app's own variables

Names are shared with Clikgate; values stay on this device and are never sent to Clikgate. A message can greet a
person by name or show a balance your app knows, written `{{first_name}}` or, with a fallback for that one use,
`{{first_name|there}}`. Tell the add-on which names your app can fill and what each one means (the dashboard lists
them for the editor), then give the values when a message asks:

```swift
ClikgateMessages.setLocalVariables([
    ClikgateLocalVariable("first_name", description: "The person's first name"),
    ClikgateLocalVariable("balance", description: "Wallet balance, formatted"),
])
ClikgateMessages.onMessageValues { needed in
    ["first_name": session.user?.firstName, "balance": await wallet.formattedBalance()]
}
// or, without async: ClikgateMessages.onMessageValues { needed, reply in reply(["first_name": name]) }
```

- **Only names and descriptions are sent** (`POST /v1/sdk/inapp/variables` and the setup report), with your app
  version, and again only when they change. The debug log says `Local variables: names reported, values never
  sent`, and for each message drawn which names were asked and how many were given, never a value.
- **Values are asked for just before a message is drawn**, off the main thread, only for the names that message
  uses and that you listed, matched by name. An answer that takes longer than 300 ms, or a value that isn't text,
  leaves the fallbacks. Values are plain text, at most 60 characters (fewer when your Clikgate settings say so),
  go into words only (never into a link or an action), and are never stored, logged or sent. A name without a
  value takes that use's fallback, then the one the message gives for the name.
- **Clikgate's own values** (`{{campaign_name}}`, `{{reward_amount}}` and the others) are written the same way and
  filled by Clikgate. A message with one of them missing and no fallback is not shown.
- **Preview on my phone** always covers these values in its pictures, in texts and in button labels alike. They
  never leave the phone.

### Stories

A story is a short run of full-screen parts (up to 10) that people tap through. In a place, the stories for it show
as a row of up to 8 circles with their labels, sliding sideways when they don't all fit: a ring in your theme's
primary colour for a story not seen yet, a grey one once it was opened. Unseen stories come first, then by
priority. VoiceOver calls each one "Story: Offers, not seen" (or "seen"). A place shows its circles only once every
picture of the story is on the phone and checked; a place with no story to show takes no space. A story with a
trigger opens over the screen by itself instead, and follows the same limits and quiet screens as other pop-ups.

Each part shows for its own time (3 to 15 seconds) with a bar per part at the top, your app's name, the story's label
and a close button. Tap the right side for the next part, the left side for the one before, hold to pause, pull down
to close, swipe sideways for the next or previous story. With Reduce Motion or VoiceOver on, parts wait to be moved
on and next and back buttons show. When the host allows no pop-ups (`setPopUpsAllowed(false)`, for wrappers), a story
that is up closes. The dashboard sees one `inapp_view` per story opened, `inapp_story_part_view` and `inapp_tap`
with the part's ID, `inapp_story_close` with the part it was closed on, and `inapp_story_complete` when the last part
ran to its end. Nothing to set up beyond a place:

```swift
ClikgatePlace("home_stories")                        // SwiftUI
let stories = ClikgatePlaceView(key: "home_stories") // UIKit
```

A message tapped as a whole is read by VoiceOver as one button named by its label, then its own blocks.

**Tablets.** A message can be meant for phones or for tablets only: a tablet is a device whose screen is at least
600 points on its shorter side (the whole screen, also when your app is in a split window). On a wide screen,
messages keep to a readable column (dialogs 480 points, bottom sheets 640, full-screen messages and stories 600),
centred.

### Updates without an app restart

The add-on asks for the list of messages when the app opens. While the app is in the foreground it then asks
Clikgate a tiny question, "has anything changed?" (a few hundred bytes), when the app returns to the front, when the
network comes back, and every 180 seconds. Only when the answer has changed does it fetch the list again, after a
random wait of up to 30 seconds, and it keeps asking for that list (at the next check or return to the front) until
it has it. So a publish, an edit or a pause reaches phones within a few minutes while the app is open (at most two
intervals and the random wait), and at once when it is next opened (changes to your settings and theme reach phones when the app is
next opened). A place on the screen updates where it is; an open pop-up is never
changed under the person (the new version shows from the next display). A withdrawn or revoked message still closes
at once.

```swift
ClikgateMessages.configure(checkInterval: 120)   // seconds; optional
```

- **Default 180 seconds, allowed 60 to 900.** A value outside is clamped to the range, with one line in the debug
  log. Check my setup shows the interval each app uses.
- **Clikgate can only make it longer:** when Clikgate asks every phone to check less often, the longer of the two
  is used.
- **Saving data:** in Low Data Mode the check runs every 600 seconds at most (or your setting, if longer). A turn
  is skipped when the add-on talked to Clikgate within the interval (sending views, say), but never two in a row.
  Nothing is checked in the background, and never more than 60 times an hour in each launch. The list is asked
  for again after a change at most 30 times an hour (the opening, a language switch, a goal screen, a pairing and
  a preview ask for it besides). The add-on doesn't read the radio technology, so a 2G
  connection without Low Data Mode uses the normal interval.
- **Failures:** a failed check waits 60, 120, 240, 480, then 900 seconds before the next (never less than 600 in
  Low Data Mode, or Clikgate's minimum), and goes back to normal after a success; a list that couldn't be fetched
  is asked for again after the same waits. In Low Data Mode a reconnect checks only once 600 seconds have passed since the last check that worked (while
  checks are failing, a reconnect checks at once). Nothing is shown to the person, and the stored messages keep working, offline too. While
  Clikgate can't be reached a pause can't reach phones: the message keeps showing until then, or until its signed
  end.
- **Time:** a message's schedule (days, hours, start and end) must allow it by the phone's clock and by
  Clikgate's, which the add-on learns from each answer; Clikgate's time can only hold a message back.
- **Preview phones:** a paired phone keeps a connection open only while the dashboard's Preview on my phone or Show
  now panel is open, so previews arrive at once, and asks once per interval otherwise. Other phones never do.

### Preview on my phone, and the Test mode tools

- **Preview on my phone** works in a test build and in your app from the App Store, and needs no code in your app.
  The dashboard's QR code is a Clikgate link on your link domain: it opens your app like any of your links, and
  the SDK takes it like any link you forward to it (`Clikgate.shared.handle(url:)`, `continue(userActivity:)`).
  When the app has come to the front, the add-on asks the SDK which link brought the person (what
  `attributionMetadata()` says, read from memory) a few times over 25 seconds. For any other link, and for none,
  nothing happens at all. For a pairing link the phone asks first: "Pair this phone to preview drafts?", with your
  app's name and what pairing does. A link never pairs a phone by itself: only "Pair" sends the link's click to
  Clikgate, with a preview ID the phone makes then. Whoever made the code then confirms the phone in the
  dashboard, which shows that it arrived, before anything is sent to it. One link is asked about once, also when
  the app is opened again later, unless Clikgate couldn't be reached. Nobody is asked on a phone that opted out or hasn't consented (the SDK names no link
  there), in an app that switched messages off, or in one without signing keys. All of this also works before
  your first message is published.

  A code works once, for ten minutes. Where the QR code holds a code instead of a link (`clikgate-pair:<code>`,
  for an organisation without a link domain), or to type the code the dashboard shows:

  ```swift
  // Typed or scanned on a screen of your own (a debug menu, your scanner). The SDK never asks for the camera.
  // The phone asks its user the same question first, and pairs on "Pair"
  ClikgateMessages.pair(code: scannedText) { paired in }

  // A link that opened the app: hand it over. True when it is a pairing code as a link, which is then taken as
  // the code is, with the question first; false for any other link, which stays yours
  let isPairing = ClikgateMessages.pair(link: url.absoluteString) { paired in }

  // Ends it: the phone forgets its preview ID at once, a preview on screen leaves, and Clikgate is told
  ClikgateMessages.unpair()
  ```

  However the code came, nothing pairs a phone but its user: the question is asked as soon as a screen of your app
  is in front, never over a pop-up message, and `paired` is false for "Not now", for a text that is no code, and in
  an app that switched messages off or has no signing keys. A pairing is written to the phone at once.

  With the code the phone sends its model and a **preview ID** that it makes itself for this pairing, from the
  system's secure random source. Clikgate learns that ID and never chooses it. The phone keeps it with what it
  remembers about your keys (below), so it is still a preview phone when the app is opened again: for 90 days
  after it was paired or last shown a preview, or until it is paired again or unpaired. The dashboard lists your
  preview phones and lets one go when you remove it there.

  A preview of a draft is signed by your organisation for one phone, by that phone's preview ID: with your test key
  in a test build, and in the store's app with your live key and for at most 30 minutes. Only the phone it names
  shows it, at once and just as the message will look, never at or after its signed end, and it is never counted. On every other
  phone, and on a phone that isn't paired, it is nothing.
- **Show now** (test SDK keys only): the dashboard asks a paired test phone to show any Test message at once, also
  outside the time it was signed for, and can start that phone's limits again. With a live key neither is ever
  done: the store's app is only ever shown a preview on request.

- **Debug log** (debug builds of the SDK only): `ClikgateMessages.isDebugLogEnabled = true` explains in the Xcode
  console why each message did or didn't show, with internal ids only.
- **Clear cache** (test SDK keys only): `ClikgateMessages.clearCache()` deletes stored images and the stored list of
  messages, to try the first download again. What the phone remembers about your keys and versions (below) stays.
  With a live key it does nothing.

### Safety, accessibility and privacy

- **Only what your organisation signed is shown.** For each message the phone checks, in this order: a signature
  by one of the app's keys that isn't revoked and fits the SDK key's mode; that the signed text is a message for
  this mode and for this app (by its bundle identifier, or for every app of the organisation); that it is the
  message, version and variant the list names; when it is a preview, that it names this very phone; that its
  signed end hasn't passed; and that it isn't older than a version this phone has already seen. A message is
  never shown before its signed start either. Everything a message says, shows and opens comes from its signed text: its
  layout, words, images (by checksum), buttons, the destinations of its Clikgate links, its place, trigger and
  schedule. What isn't signed can only show a message less: who receives it, in which order, how often, and
  whether it is paused. A message that fails the check is left out and reported as a skipped render
  (`signature_invalid`); the other messages are used.
- **Revoking a key.** A revocation notice counts only when it was signed with your backup key and names your live
  key. The phone then refuses that key for good, also for messages it already holds. A message that leaves the
  list (it was withdrawn or paused, or its key was revoked) leaves the screen with it: its place empties, and a
  pop-up that shows it closes by itself. A message that changed (another version or variant of it) takes the old
  one's place where it is, without the screen being left and without a second view being counted. A pop-up that
  is open is never changed under the person who reads it: it stays as it is and the new version shows the next
  time, unless the list that brought the new version also revoked a key, in which case the pop-up closes. The revoked keys and the
  newest version seen of each message are kept in the app's Application Support folder, per mode, and nothing the
  SDK does deletes them. (A paired phone's preview ID is kept in the same place.)
- **Withdrawing a message.** When you end or archive a message, your signer signs a withdrawal notice for it, and
  the list carries the notice. A notice counts when it was signed with a key that signs messages of the app's mode
  (your live or backup key in Live, your test key in Test) and is for that mode. The phone then remembers the
  version after the one the notice names, so every version up to it is refused as older, for good: also when the
  message is listed again later without the notice, and also for a copy the phone already holds. A version you
  publish after the withdrawal shows like any other. Pausing a message makes no notice, so a pause can be undone.
- **Signed settings.** Your signer also signs your organisation's in-app message settings, one document for each
  mode, and the list carries it. From it the phone takes two things: the limits (messages a day, messages a week,
  pop-ups in a session) and whether the built-in quiet words (login, PIN, OTP, password, payment) apply, with the
  quiet words you added. It is checked like a message: a signature by one of the app's keys that isn't revoked and
  fits the mode, for this mode, before its signed end, and not an older version than the phone has seen. The phone
  keeps the last settings that passed, checks them again whenever it reads the list, and stops using them at
  their signed end, also in the middle of a session.
  - While the phone holds signed settings that pass, their limits count and nothing unsigned can raise them. Only
    signed settings can turn the built-in quiet words off.
  - When it holds none that pass any more (they ended, or their key was revoked) but accepted some before, it
    falls back to the built-in limits (one message a day, three a week, one pop-up in a session) with the built-in
    quiet words on. It never goes back to unsigned limits.
  - A phone that has never accepted signed settings uses the unsigned limits, each at least 1 and at most 50 a
    day, 200 a week and 5 pop-ups in a session, with the built-in quiet words on.
  - A limit a message carries for itself only narrows: the phone uses the lower of the message's own limit and
    your organisation's.
  - **Not verified on iOS in this release:** the list of quiet screens and the list of web domains a message may
    open. Both are taken from the unsigned settings in the list, as before, also when your settings are signed.
    Unsigned quiet screens can only add quiet screens. A message still opens only a web address that is part of
    its own signed text; the list of web domains narrows which of those open, and it is that narrowing which is
    not verified.
- **Values that fill placeholders** (`{first_name_of_referrer}`, `{campaign_name}`, `{partner_display_name}`,
  `{reward_amount}`) are per person, so they can't be part of the signed text. The phone accepts a value only in
  the narrow shape of its placeholder, and otherwise uses the words the message itself carries for that case. A
  name is a few words of letters of one script (a first name at most 30 characters and two words, with no digit; a
  campaign's or a partner's name at most 60 characters and five words, with a little punctuation and at most two
  digits, or one year from 1900 to 2100 and no other digit). A full stop only ends one letter (`J.`) or a short
  form like `Ltd.`, or stands inside a number (`2.5`). A name can't end like a web address, and it can't hold a
  word nobody should be asked for (a PIN, a one-time password, a card number), however that word is spelled, also
  with signs for letters (`P!N`). A campaign's or a partner's name can't hold a word that asks the reader to do
  something (`send`, `verify`) or one for a way to reach somebody (`call`, `WhatsApp`) either: a name like "Tell
  a Friend" is not shown, and the message's own words are. An amount is one number with a currency before it,
  after it or both; seven or more digits are an amount only next to a currency or with commas between the
  thousands. The same fixed tables decide this in every Clikgate SDK, so a value gets the same answer on every
  phone. Placeholders are filled in one pass: the value, else the message's words for it in the language shown,
  else those in the message's default language; what was put in is never read for placeholders again, and a
  message with a placeholder that has none of the three is not shown to that person. A value that came with
  delivery is drawn as a piece of its own (between the invisible marks U+2068 and U+2069), so a name in another
  script can't change the order of the signed words around it; the message's own words go in as they are. In an
  address a value is always percent-encoded as one piece, and only ever fills a parameter. `{goal_progress}` is
  never sent: the phone counts it
  ("2 of 3", in the language shown) from the goals of the message's progress bar, or else the message's other
  goals, and the goals this person has reached. A message that names no goal shows its own words for it.
- All message work runs off the main thread except drawing; an error in a message hides that message and is
  reported as a skipped render, never a crash. Repeated failures switch messages off for the session. A list of
  more than 200 messages is refused whole (the last list stays). When the file that holds what the phone
  remembers about your keys and versions can't be read, nothing the phone kept is shown until a list from the
  network has been checked.
- Screen readers read messages in order; images read their description; focus moves into pop-up messages and back
  on close. What is touched is at least 44 points across: a button (also a small one, or one on a design that is
  scaled down), a message that is tapped as a whole, the close button. No box moves for it; only where a touch
  counts grows, by a few points around the button or the message, also past the edge of its place. Every paragraph
  of a text is set from its first letter (from the right when that is a right-to-left one), whatever the app's or
  the phone's direction. Text follows the Dynamic Type setting from 1×
  (a smaller setting draws at 1×): Match my app up to 2×, custom designs up to your organisation's cap of 1.15× to
  1.3×. A custom design is laid out on its 360-unit frame and scaled evenly to its space, never past 480 points (a
  wider screen centres it); a pop-up taller than the screen scrolls, and is never cut or scaled down. Carousels don't move by themselves with Reduce Motion,
  VoiceOver or Switch Control on, or while an assistive technology (a keyboard with Full Keyboard Access, a
  switch) has its focus on something in the app, and their indicator moves between slides with a swipe up or
  down; its dots are drawn in your theme's colours for light and for dark. A countdown is read as its caption and
  the time left in words ("1 day, 2 hours, 3 minutes"), and a pop-up whose countdown hides at its end is drawn
  again without it. A pop-up keeps your app's own light or dark when your app sets one for itself.
- A picture is decoded off the main thread at the size it is shown, never larger than the file, and counted in a
  budget shared by all messages as large as it is in memory at that size (eight bytes a pixel for a file with
  more than eight bits a channel), before any pixel is decoded. One that doesn't fit is not shown (`memory_low`).
- The SDK sends message ids, event types, the language codes and the setup facts listed above. It never sends
  screen content, message text or anything that identifies the person: message calls carry your SDK key, the SDK
  version and the installation ID, and never the identity token you give `identifyUser`. Images are stored in the
  app's cache folder (at most 10 MB).
- A view is counted when a message has been at least half visible for a full second, once each time it shows. The
  second starts when the message has arrived on screen, and starts again if it is scrolled away or covered by a
  pop-up message; in a carousel each slide needs its own second in front.
- No new permissions, no web views in your app's process (web pages open in the system's in-app browser, which
  the SDK already uses for links), no third-party image libraries.

## 7d. Guidance: tooltips, spotlights and coach marks

Guidance is an in-app message that points at a part of your screen: a tooltip beside a button, a spotlight that
dims everything but one view, or coach marks that go through two to five views in turn. Your team designs it in
Clikgate; the app only names the views it may point at.

It is an add-on to in-app messages (section 7c): the Swift Package Manager product `ClikgateGuidance`, from the
same package (version 2.4.0 or later). An app that doesn't add it is unchanged and is shown no guidance. Every guidance message is signed by
your organisation's key and checked by Clikgate Engage exactly as an in-app message is, with the same keys, limits,
quiet screens, buttons and events, so `ClikgateMessages` must be set up first.

```swift
import ClikgateGuidance

// application(_:didFinishLaunchingWithOptions:), once
ClikgateGuidance.install()

// UIKit: name a view once, when it is made
depositButton.clikgateAnchor = "deposit_button"

// SwiftUI
Button("Deposit") { deposit() }.clikgateAnchor("deposit_button")
```

A name is lowercase letters, digits and `_`, starts with a letter and is at most 60 characters. Naming a view shows
nothing by itself, and the add-on reads only where a named view is and whether it can be seen: no text, no pixels,
no other view.

- **Which screen.** Guidance is shown on the screen your app names with `ClikgateMessages.setScreen(_:)` (or `.clikgateScreen(_:)`), like
  every in-app message.
- **An anchor that isn't there.** When the view isn't on the screen within a second (not named in this build,
  hidden, scrolled away), nothing is shown and Clikgate is told "anchor not found", which your team sees in the
  dashboard. The bubble is not put anywhere else.
- **Closed means closed.** A guidance message that was on the screen doesn't come back until the app is started
  again, however it left (the person closed it, its anchor went, the keyboard came up).
- **Calls.** The add-on asks for its list only when Clikgate Engage has just had an answer to its own list call
  (when the app opens and when its version of the list changes), never two calls at once. After a failure it waits
  a minute, doubling to an hour, and a key the API refuses waits an hour. A failed call is never tried again by
  itself: the next one follows Engage's next answer, so the add-on keeps Engage's pace in Low Data Mode too.
- **Reserved names.** Place names that start with `cg_g_` belong to the add-on. Don't use them for places of your
  own.
- **Always a way out.** A spotlight and coach marks always have a close button; VoiceOver's escape gesture closes
  any of them; the bubble goes when its anchor goes, when the screen changes and when the keyboard comes up.
- **Accessibility.** VoiceOver's focus moves to the bubble and reads it first; controls are at least 44 points;
  texts follow Dynamic Type; with Reduce Motion nothing fades.
- **Test mode.** In an app with a test key the add-on tells Clikgate the anchor names each screen has (names only,
  at most once a minute for a screen), so the dashboard can offer them in a list. An app with a live key sends none.
- **Views your app doesn't make itself** (React Native, Flutter): give the add-on a way to find them.
  `ClikgateGuidance.addAnchorFinder { window in ["deposit_button": someView] }` is asked for a name the add-on
  wasn't given, on the main thread. `install()` and `addAnchorFinder` can be called from any thread, and from
  Objective-C (`[ClikgateGuidance install]`).

## 8. Push tokens, uninstall tracking and pushes Clikgate sends

1. Turn on uninstall tracking in the dashboard (Settings › Features) and add your APNs key (.p8) under
   Connect › Apps › your app › Push credentials.
2. **Signing & Capabilities → Push Notifications** (the `aps-environment` entitlement; `npx @clikgate/setup`
   adds it). Background Modes → Remote notifications is not needed: the check reads APNs' reply, not delivery.
3. Keep the one forward line. Users don't have to allow notifications: with `automaticPushToken` (default
   `true`) the SDK calls `registerForRemoteNotifications()` on every launch while uninstall tracking (or Clikgate-sent
   push, below) is on, tracking
   isn't opted out, the SDK version isn't blocked and consent allows it. It never asks for notification permission
   and never shows anything. A debug log says when it registered; if no token has reached the SDK by the next
   launch, a warning names the missing forward line or the missing Push Notifications capability.

```swift
func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    Clikgate.shared.setPushToken(deviceToken: deviceToken)
}
// Using Firebase Messaging on iOS instead? Send the FCM token:
// Clikgate.shared.setPushToken(fcmToken: token)
```

4. Let Clikgate swallow its silent checks:

```swift
func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                 fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
    if Clikgate.shared.handleRemoteNotification(userInfo) { completionHandler(.noData); return }
    // ... your own handling
}
```

Clikgate's silent pushes are `{"aps":{"content-available":1},"cg":{"t":"uc"}}` (APNs), or a data message
`{"cg":"uc"}` (FCM). `Clikgate.isClikgateMessage(_:)` is a pure check you can use anywhere, including a
notification service extension. The SDK reads the APNs environment from the embedded provisioning profile.
Tokens are re-sent whenever they change. A token you pass to `setPushToken` always wins.

**Side effect.** Registering early also hands the APNs token to any other push tool in your app, which may count
the device as registered. Users still see no notifications without permission. To control push registration
timing yourself, set `ClikgateOptions(automaticPushToken: false)`, call `registerForRemoteNotifications()` when you
choose, and keep forwarding the token with `setPushToken`.

### Pushes Clikgate sends for your flows

When the app has **Send flow push messages** on (Connect › Apps › your app › Push credentials), a flow's push step
is sent by Clikgate with your APNs key. The SDK sends the device's push token only while that switch or uninstall
tracking is on (`/v1/sdk/config` says so); with both off it sends no token. Asking for notification permission
stays with your app: the SDK never asks.

Opened pushes, the opt-out and the permission are in a small module of their own, so apps that don't use Clikgate's
pushes don't carry it. With Swift Package Manager, add the `ClikgatePush` product of the same package to the app target
and `import ClikgatePush` where you make the two calls below; there is nothing to start. As a binary, add
`ClikgatePush.xcframework` next to `Clikgate.xcframework`. An app that uses the binary and makes neither call also needs
`-ObjC` in **Other Linker Flags**, or the notification permission isn't sent.

- **Permission and opt-out.** With the token the SDK sends the notification permission (`allowed`, `provisional` or
  `denied`, read at launch and each time the app is active again) and your app's own push opt-out. Clikgate never
  sends a flow push to a device that is `denied` or opted out:

  ```swift
  import ClikgatePush

  Clikgate.shared.setPushOptOut(true)   // the person turned marketing push off in your app's settings
  ```

- **Opens.** Pass every notification the person opens; the SDK reports Clikgate's own, each once, and ignores the rest.
  Opens passed before `configure` or before the first install has finished are reported after it:

  ```swift
  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
      Clikgate.shared.handlePushOpened(response.notification.request.content.userInfo)
      // ... your own handling (a flow push's deep link, when it has one, is `cg.l` in userInfo)
      completionHandler()
  }
  ```

- **Images.** A flow push with an image needs a Notification Service Extension. Add one (File › New › Target ›
  Notification Service Extension), add the `ClikgateNotificationService` product (SPM) or
  `ClikgateNotificationService.xcframework` to that target only, and make its class a subclass:

  ```swift
  import ClikgateNotificationService
  class NotificationService: ClikgateNotificationService {}
  ```

  Already have an extension? Call `ClikgateNotificationService.attachImage(to: request) { contentHandler($0) }` in
  its `didReceive`. Other pushes pass through unchanged. The helper stands alone (it doesn't need the Clikgate SDK
  and sends nothing).

Clikgate's flow pushes carry `cg.t == "fp"`, `cg.d` (the delivery ID), and `cg.l` / `cg.i` when the step has a deep
link or an image. `handleRemoteNotification` and `isClikgateMessage` stay false for them: they are meant to be shown.

## 8a. Rich pushes

A rich push is a design your team makes in Clikgate: a big image, a countdown, a progress bar or a carousel, with
up to three buttons. The phone draws it only after it checked that your organisation signed the design with a key
built into your app. When anything goes wrong (no network, a signature that doesn't hold, a picture that doesn't
match, the system's time for the extension running out), the push is shown as its plain title and text.

Rich pushes are an add-on of three Swift Package Manager products from the same package as the SDK (version 2.4.0
or later). An app that
doesn't add them is unchanged, and is sent plain pushes only.

| Product | Goes into | Needs |
|---|---|---|
| `ClikgateRichPush` | the app | `Clikgate` (it brings `ClikgateRichPushService`'s code with it: the shared folder, the calls and the signature check are written once) |
| `ClikgateRichPushService` | a Notification Service Extension | nothing |
| `ClikgateRichPushContent` | a Notification Content Extension | nothing |

### One-time setup

1. **App Group.** Add the App Groups capability to the app and to both extensions with the same group (for example
   `group.com.example.app.clikgate`), and put its name in each of the three Info.plist files:

   ```xml
   <key>ClikgateAppGroup</key>
   <string>group.com.example.app.clikgate</string>
   ```

   The app leaves the SDK key and your public signing keys there for the extensions; the service extension leaves
   the checked design there for the content extension. Nothing about the person is kept in it.

2. **Notification Service Extension** (File › New › Target › Notification Service Extension). Add
   `ClikgateRichPushService` to that target only and make its class a subclass:

   ```swift
   import ClikgateRichPushService
   class NotificationService: ClikgateRichPushService {}
   ```

   It also attaches the image of a flow push, so it takes the place of `ClikgateNotificationService` (section 8).
   Already have an extension with its own `didReceive`? Keep what `prepare` gives back and end it when the system
   says the time is up, so the push is still shown as its plain text:

   ```swift
   var job: ClikgateRichPushJob?
   override func didReceive(_ request: UNNotificationRequest,
                            withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
       job = ClikgateRichPushService.prepare(request) { contentHandler($0) }
   }
   override func serviceExtensionTimeWillExpire() { job?.expire() }
   ```

3. **Notification Content Extension** (File › New › Target › Notification Content Extension). Add
   `ClikgateRichPushContent` to that target only, delete the storyboard Xcode made, and make the class a subclass:

   ```swift
   import ClikgateRichPushContent
   class NotificationViewController: ClikgateRichPushViewController {}
   ```

   In the extension's Info.plist, under `NSExtension`:

   ```xml
   <key>NSExtensionPrincipalClass</key>
   <string>$(PRODUCT_MODULE_NAME).NotificationViewController</string>
   <key>NSExtensionAttributes</key>
   <dict>
       <key>UNNotificationExtensionCategory</key>
       <array>
           <string>cg_rp_big_image</string>
           <string>cg_rp_countdown</string>
           <string>cg_rp_progress</string>
           <string>cg_rp_carousel</string>
       </array>
       <key>UNNotificationExtensionDefaultContentHidden</key>
       <true/>
       <key>UNNotificationExtensionUserInteractionEnabled</key>
       <true/>
       <key>UNNotificationExtensionInitialContentSizeRatio</key>
       <real>0.6</real>
   </dict>
   ```

   Without this extension a rich push still shows its image or progress bar, its countdown as text ("Ends today at
   18:00") and its buttons; the carousel shows its first picture.

4. **The app.** Install the add-on when the app starts, with the same public keys you give in-app messages, and
   pass taps and background pushes on:

   ```swift
   import ClikgateRichPush

   // application(_:didFinishLaunchingWithOptions:)
   ClikgateRichPush.install(signingKeys: ["cgpk_main_…", "cgpk_backup_…"])
   ClikgateRichPush.onAction { action in
       switch action.kind {
       case .deepLink: router.open(action.path, action.data); return true
       case .custom: return myActions.run(action.key, action.data)
       default: return false   // a web page is opened for you
       }
   }

   func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                               withCompletionHandler completionHandler: @escaping () -> Void) {
       if !ClikgateRichPush.handle(response) {
           Clikgate.shared.handlePushOpened(response.notification.request.content.userInfo)
           // ... your own handling
       }
       completionHandler()
   }

   func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
       if ClikgateRichPush.handleBackgroundPush(userInfo, completion: { completionHandler(.newData) }) { return }
       // ... your own handling
   }
   ```

   The clean-up of a rich push arrives as a background push, so the app needs the Remote notifications background
   mode.

### What it does

- **Signature first.** Every design is checked against your public keys, your app and its end time before anything
  is drawn, also a design the phone already holds. A push can fill in two things only: when a countdown ends and
  how far a progress bar is. Titles, texts, pictures, buttons and where a tap goes come from the signed design.
- **Buttons.** A button opens something, reminds the person later (the phone shows the same push again after the
  hours the design says), or records an answer. What a tap asks for reaches your `onAction` handler as the design
  signed it.
- **Clean-up.** Once the person did what the push asked for (paid, finished, claimed), Clikgate takes the
  notification down or sets it to the design's "done" text. The app also checks when it is opened, for a clean-up
  that didn't arrive as a push.
- **What Clikgate is told.** That this build can draw rich pushes (once per app version, so only phones that can
  are sent one), and for each push: shown or shown as plain (with the reason), opened, which button, dismissed,
  cleaned up. These carry IDs and times, not the person's details, and stop when the person opted out of tracking.
- **Low Data Mode.** Pictures aren't downloaded; the push is shown as plain.
- **Pictures.** Designs carry WebP or PNG pictures. The extension checks each against the signed design and hands
  the system a PNG copy when the format isn't one a notification can attach (JPEG, PNG, GIF). A picture that can't
  be read is never left out silently: the push is shown as plain and Clikgate is told why.
- **Before the first unlock.** After a restart, until the phone is unlocked once, the shared folder can't be read,
  so a rich push that arrives then is shown as its plain title and text.
- **Calls.** Every wait inside the extension has an end, and a key the API refuses isn't tried again for an hour.
  A design the phone kept more than five minutes ago is asked about before it is drawn again ("has it changed?",
  a small call), so a design that ended and a signing key your organisation revoked reach the phone; with no
  answer, what the phone kept is used.
- **Accessibility.** Text follows the person's text size, colours follow light and dark mode, VoiceOver reads the
  countdown, the progress ("40 %") and each slide ("Shoes, 1 / 2"), and swipes between slides.

## 9. Privacy

- The SDK ships `PrivacyInfo.xcprivacy`. Collected data, none of it used for tracking:
  - device ID (installation id, push token)
  - user ID (if you call `identifyUser`)
  - product interaction (goals)
  - purchase history (goal values and payment references, when you send them)
  - advertising data (Apple's AdServices attribution token, the click IDs an ad network put in the link that
    opened the app, Google's on-device measurement value), sent once with the install when tracking and consent
    allow it, to measure your own advertising
- No required-reason APIs are used.
- No IDFA. ATT is never prompted. IDFV only for identity checks (§5b) and Apple Ads redownload linking, with consent.
- Mention the pasteboard read in your privacy policy if you opt in to `.automatic`.
- 1.2.0 removed every signal used only for probabilistic matching or fingerprinting: screen size / scale and
  the 1.1.0 jailbreak heuristics (`is_rooted`). `/install` still carries `is_emulator` (a compile-time
  Simulator flag). Details: [ios/CHANGELOG.md](../ios/CHANGELOG.md).

See [PRIVACY.md](PRIVACY.md).

## 10. Sample app and testing

- `ios/Sample` is a UIKit sample covering:
  - direct and deferred deep links (`/products/…` links open a product screen)
  - apply code, a referred-by banner at launch, `identify` with an optional identity token (core), and, through the Engage features, the invite link (shared to
    WhatsApp or the share sheet) and stats
  - the paste control
  - push registration
  - goals, the installation ID and opt-out
  - consent buttons (grant / deny / region hint), Firebase forwarding (enabled at launch; active only when
    the app links Firebase) and `attributionMetadata()`
- Set your SDK key, link domain and program id in `ios/Sample/Config.xcconfig` (or a git-ignored
  `Local.xcconfig`). Regenerate the project with `cd ios/Sample && xcodegen generate`.
- Unsigned simulator builds have no Keychain access, so reinstall detection needs a signed build.
- See [TESTING_DEEP_LINKS.md](TESTING_DEEP_LINKS.md).

```sh
cd ios
xcodebuild test -scheme Clikgate-Package -destination 'platform=iOS Simulator,name=iPhone 16'
# or, without booting a simulator (host Mac Catalyst run of the same unit tests, core + Engage):
xcodebuild test -scheme Clikgate-Package -destination 'platform=macOS,variant=Mac Catalyst'
./scripts/check_api.sh                  # public-API snapshots + core/Engage boundary (--update to accept)
./scripts/check_size.sh                 # size budgets: core < 410 KB, Engage < 95 KB
./scripts/build_xcframework.sh          # build/xcframework/<Module>.xcframework for every module + size report
./scripts/check_xcframework.sh          # builds an app and an extension with them
pod lib lint Clikgate.podspec --allow-warnings
```

## 11. Removing the SDK

1. Remove the dependency: the `Clikgate` package product (Xcode › Package Dependencies), or
   `pod 'Clikgate'` (2.1.7 and earlier) and run `pod install`, or the XCFrameworks.
2. Remove `Clikgate.configure(...)` and every `Clikgate.shared…` / `ClikgateEngage…` call (deep-link handler,
   `handle(url:)`, `continue(userActivity:)`, `goal`, `identifyUser`, consent, Firebase forwarding,
   `attributionMetadata`, `ClikgatePasteControl`).
3. Remove the app entries: the `applinks:<domain>` Associated Domains of your Clikgate link domains, the custom
   URL scheme (CFBundleURLTypes) if it was only for Clikgate, and Clikgate keys in Info.plist.
4. Remove push-token forwarding (`setPushToken`) and the `handleRemoteNotification` check (uninstall
   tracking); keep `registerForRemoteNotifications` only if your app needs it.
5. Remove Clikgate from your privacy policy and App Store privacy answers once the release without it ships.
6. In the Clikgate dashboard (Connect › Apps › your app), switch off **SDK enabled** (and remove its APNs key
   under **Push credentials**) so Clikgate stops
   uninstall checks and shows no "SDK missing" warnings.

The Keychain items `com.clikgate.installation-id.<bundle ID>` (`com.clikgate.installation-id` before 2.1.6) and
`Application Support/Clikgate` stay on devices that had the SDK; `Application Support/Clikgate` is deleted with the
app.

## Existing users (2.1.1)

When you ship your first release with Clikgate, people who already had the app are counted as **existing users, now
tracked**, not as installs, using the phone's own install date (no code needed). If your app can tell from its own
storage that the person used it before (for example a saved signed-in session), pass `ClikgateOptions(existingUser: true)` to `configure`; it only
counts when the phone's date can't be read. Call `identifyUser()` after sign-in **and at every app open when the user
is already signed in**. `attribution.isExistingUser` is true for them (`status` is `organic`), and applying a referral
code from such an installation fails with the existing-user error (code `existing_user`). Guide:
https://clikgate.com/docs/existing-users
