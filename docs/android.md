# Clikgate Android SDK — integration guide

`com.clikgate:clikgate-android` (the **core SDK**) adds deep links (direct and deferred), install
attribution, goals, identifyUser, referee-side referral calls (apply a code, "who referred
me") and uninstall tracking to an Android app. minSdk 21, Kotlin and Java, no Firebase dependency.

The core SDK only does what must happen on the device. Referral links and stats, leaderboards,
promo codes and share helpers are **not** in it:

- **Recommended:** your backend calls the Clikgate control-plane API (referrers, referral stats,
  leaderboards, identity signals, goals from your server) and your app renders its own screens.
- **Apps without a backend:** use the Engage features, `com.clikgate.engage.ClikgateEngage`, which
  ship in `com.clikgate:clikgate-android` (section 6d). See [engage.md](engage.md) for when to use which.

## 1. Install

```kotlin
// app/build.gradle.kts
dependencies {
    // Includes the Engage features (com.clikgate.engage) for apps without a backend; R8 drops them if unused.
    implementation("com.clikgate:clikgate-android:2.3.0")
    // Optional, only if you enable Play Integrity attestation:
    // implementation("com.google.android.play:integrity:1.6.0")
}
```

The AAR ships its consumer R8 rules; nothing to add to your ProGuard files.

In-app messages are not in this package: they come with a second one, Clikgate Engage
(`com.clikgate:clikgate-engage`), which an app adds next to it when it wants them (section 6e).

## 2. Configure in `Application.onCreate`

```kotlin
class MyApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Clikgate.configure(
            this,
            sdkKey = "cg_sdk_...",
            options = ClikgateOptions(
                linkDomains = listOf("inv.myapp.com"),   // every Clikgate link domain of your group
                logLevel = LogLevel.WARN,
                environment = Environment.PRODUCTION,
                attestation = Attestation.OFF,            // or PLAY_INTEGRITY_IF_AVAILABLE
                // apiBaseUrl = "http://10.0.2.2:8000",   // local backend from the emulator
                // deferredDeepLinkTimeoutMs = 5_000,
            ),
        )
        Clikgate.onDeepLink { link -> /* route, see §4 */ }
    }
}
```

`configure` returns immediately; work happens on a background thread. All methods are
thread-safe; callbacks run on the main thread. Calls made before `configure` (e.g.
`setTrackingEnabled(false)` from a consent screen) are queued and applied first.

Java:

```java
Clikgate.configure(this, "cg_sdk_...", new ClikgateOptions(Arrays.asList("inv.myapp.com")));
Clikgate.onDeepLink(link -> router.open(link.getPath(), link.getData()));
```

## 3. App Links and custom scheme

Add intent filters to the activity that should receive links, and forward intents:

```xml
<activity android:name=".MainActivity" android:exported="true" android:launchMode="singleTask">
    <intent-filter android:autoVerify="true">
        <action android:name="android.intent.action.VIEW" />
        <category android:name="android.intent.category.DEFAULT" />
        <category android:name="android.intent.category.BROWSABLE" />
        <data android:scheme="https" />
        <data android:host="inv.myapp.com" />
    </intent-filter>
    <!-- optional custom scheme; Clikgate links on it carry cg_click_id -->
    <intent-filter>
        <action android:name="android.intent.action.VIEW" />
        <category android:name="android.intent.category.DEFAULT" />
        <category android:name="android.intent.category.BROWSABLE" />
        <data android:scheme="myapp" />
    </intent-filter>
</activity>
```

```kotlin
override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    Clikgate.handleIntent(this, intent)          // cold start
}

override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    Clikgate.handleIntent(this, intent)          // warm start
}
```

`handleIntent` returns `true` for Clikgate links (host in your link domains, or your scheme
with `cg_click_id`); the resolved link arrives in `onDeepLink`. Each intent is processed once,
and intents replayed from Recents are ignored.

**Where the open came from.** With a link that `handleIntent` takes, the SDK tells Clikgate what the intent
says about the open, so that a link another app fires at yours to claim an install or a sale can be told
from one a person tapped. It sends:

- **the package name of the app that sent the link** (for example `com.whatsapp`), or the host of the web
  page it came from, without path or query. This is the activity's referrer (`Activity.getReferrer()`); for
  an intent that arrives in `onNewIntent`, the referrer that intent itself carries. **The referrer is what the
  sending app chose to say:** any app can name any package or site there, so Clikgate treats it as a claim;
- whether the intent has the `BROWSABLE` category, which a browser always sets;
- whether the SDK already held a click when the link arrived;
- on Android 15 and later, the package name of the app that started the activity
  (`Activity.getCurrentCaller()` inside `onNewIntent`, else `Activity.getInitialCaller()`). This is the only
  part that Android itself names, and it gives it only when that app shares its identity, so for most opens
  there is none.

Pass the activity, and call `handleIntent` from inside `onNewIntent` itself, as above: without an activity
only what the intent carries can be read. A value that isn't a package name or a host is left out. Nothing
changes in what your app receives, and the SDK never reads which apps are installed. A URL you pass to
`handleUrl` carries none of this. It needs no permission, isn't sent while tracking is off or consent is
missing, and is listed in [PRIVACY.md](PRIVACY.md); if your privacy notice or Play's Data safety form
lists what your app shares, add it.

**Several link domains.** When your Clikgate domain group has aliases (e.g. `ybr.ng` and
`go.yourbrand.com`, where `ybr.ng/a8K2` and `go.yourbrand.com/a8K2` are the same link), list **every**
domain of the group in `linkDomains` and add one `<data android:host="..." />` per domain to the
`autoVerify` intent filter:

```xml
<intent-filter android:autoVerify="true">
    ...
    <data android:scheme="https" />
    <data android:host="ybr.ng" />
    <data android:host="go.yourbrand.com" />
</intent-filter>
```

Clikgate serves `apple-app-site-association` and `assetlinks.json` on every active domain of the group, but the OS opens your app only for the domains the app itself declares. The SDK also adds the domains the server lists in `/v1/sdk/config` (`link_domains`, cached with the config, compared case-insensitively) and logs a warning naming each server domain missing from `linkDomains`: add it to `linkDomains` and to the intent filter.

**App Link verification.** Clikgate serves `/.well-known/assetlinks.json` for your link
domain from the package name and SHA-256 signing-certificate fingerprints configured for the
app (include the Play App Signing key). Check on a device:

```sh
adb shell pm verify-app-links --re-verify com.example.myapp
adb shell pm get-app-links com.example.myapp        # expect: inv.myapp.com: verified
adb shell am start -a android.intent.action.VIEW -d "https://inv.myapp.com/p/dress"
```

## 4. Deep links

```kotlin
Clikgate.onDeepLink { link ->
    // link.path, link.data, link.isDeferred, link.matchType, link.link, link.referral
    when {
        link.referral != null -> showReferralWelcome(link.referral!!)
        link.path?.startsWith("/products/") == true -> openProduct(link.data["product_id"] as? String)
    }
}
```

- **Deferred** (first launch after install via the Play Store): the link the user tapped
  before installing, from the Play Install Referrer. Delivered whenever `/install` answers,
  with `isDeferred = true`.
- **Direct** (App Link / scheme): resolved via the server, `isDeferred = false`.
- Links that arrive before a listener is set are buffered (latest 10).
- **Password and country-restricted links.** An App Link opens your app without Clikgate's
  redirect, so the SDK asks the server first. A password link opens in the browser app (the password page;
  `onDeepLink` isn't called). A link blocked for the visitor's country (or by a block rule) arrives with
  `link.blockMessage` set and no `path`, `clickId` or `link`: show the text and don't route
  (`link.blockMessage?.let { showNotice(it); return@onDeepLink }`).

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
switched off for the app does the SDK run in deep-link-only mode: `Clikgate.goal(...)` then logs one warning and does
nothing (nothing is sent; `onResult` gets `REFUSED` with `feature_disabled`), and attribution reads `organic`. `Clikgate.isFeatureEnabled(ClikgateFeatures.APP_ATTRIBUTION)` tells you which mode the app is in.
Once the monthly deferred deep link allowance is used, new installs open your home screen: the SDK gets its normal
"no deferred link" result, never an error. Links that open your app for people who already have it are sent with
the click they came from, so one tap is one click.

### Shared-domain links of other organisations (1.4.0)

`ciz.to`, `ciz.ng` and `dev.ciz.to` are shared by many Clikgate customers, so Android can
open your app for another organisation's link on them. When the server says the link isn't yours
(`/resolve` → `matched: false`), the SDK opens it in **Custom Tabs** (or, without Custom Tabs, the
browser app), always in an explicit browser package so it can't loop back into your App Links. No
deep link is delivered; you can observe the handoff:

```kotlin
Clikgate.onBrowserHandoff { h -> analytics.log("clikgate_handoff", h.host) }   // h.url, h.host
```

Turn it off with `ClikgateOptions(platformDomainBrowserFallback = false)` (the link is then dropped, as
before 1.4.0). Your own custom domains and matched links are unaffected. The SDK manifest adds the
`<queries>` entries Android 11+ needs to find browsers.

Install attribution:

```kotlin
Clikgate.attribution { a -> log(a.status, a.matchType) }   // waits ≤ deferredDeepLinkTimeoutMs on first launch
val a = Clikgate.awaitAttribution()                          // suspend variant
```

## 4a. Replacing Firebase Dynamic Links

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

```kotlin
// Before: Firebase Dynamic Links
Firebase.dynamicLinks.getDynamicLink(intent)
    .addOnSuccessListener(this) { data: PendingDynamicLinkData? ->
        val deepLink: Uri? = data?.link
        if (deepLink != null) route(deepLink.path, deepLink)
    }

// After: Clikgate (configure once in Application.onCreate, section 2)
Clikgate.onDeepLink { link ->
    if (link.blockMessage != null) return@onDeepLink showNotice(link.blockMessage!!)
    route(link.path, link.data)              // link.isDeferred is true for the first launch after install
}
// in the launcher activity's onCreate and onNewIntent (section 3)
Clikgate.handleIntent(this, intent)
```

Then remove the `firebase-dynamic-links` dependency and the `page.link` intent filter, and add your Clikgate link
domains to the `autoVerify` intent filter (section 3). Firebase Analytics, Crashlytics and Messaging are unaffected.
Test with "See it live" in the dashboard (Developers › SDKs › Test your app) and a `cg_sdk_test_…` key.

## 5. Identify your users

Optional: you need it for labels and the person timeline, referrals and leaderboards that need a verified user, and
"existing customer" checks. Anonymous users are tracked by click or installation without it. The customer ID is your
own internal user ID (never an email, phone, BVN or NIN), the same on app, website and server. Full guide:
https://clikgate.com/docs/identify-users

**Path A: identity token (the default).** Your server makes the token in one line with the server SDK (Node
`createIdentityToken`, Python `create_identity_token`, PHP `\Clikgate\IdentityToken::create`, Java / .NET
`IdentityTokens.create` / `Create`, Go `CreateIdentityToken`; the secret is `CLIKGATE_IDENTITY_SECRET`, or `CLIKGATE_IDENTITY_SECRETS` for
several apps, on the server only) and returns it in the sign-in response and the "current user" response the app
already calls at open. The app passes the newest token:

```kotlin
Clikgate.identifyUser(customerId = user.id, identityToken = me.clikgateIdentityToken)   // after sign-in, and at app open
Clikgate.identifyUser(label = "Ada (VIP)")                   // just the label (the customer ID is kept; Growth and up)
Clikgate.identifyUser(customerId = null)                     // sign-out
```

The token is `base64url_nopad(HMAC_SHA256(identity_secret, "<customer_user_id>.<issued_at>")) + "." + issued_at`,
always made on your server, never in the app. It lasts 30 days by default; no forced refresh.

**Path B: installation ID (no secret, no token).** The app sends this installation's ID with the sign-in request
(and at every signed-in app open); your server calls the server SDK's
`identifyUser({appId, installationId, customerId, label?})`:

```kotlin
val installationId: String? = Clikgate.getInstallationId()     // suspend; Java: Clikgate.getInstallationId(listener)
Clikgate.getInstallationId { id -> api.signIn(email, password, clikgateInstallationId = id) }
```

`getInstallationId()` returns the random UUID the SDK created at first launch and sends with every call (not personal
data; allowed in private mode). Right after `configure` it waits for the first launch's config answer (a few seconds
at most; offline it answers at once) and never blocks the main thread. A reinstall gets a new ID. It returns `null`
when tracking is off (`setTrackingEnabled(false)`, consent denied or not given yet where it's required, or
deep-link-only mode): your server then skips `identifyUser`.

**Installation header (2.1.6).** Instead of sending the installation ID in your own field, send the
`Clikgate-Installation` header with the sign-in request and with signed-in requests to your own server. Its value is
`<app ID>:<installation ID>`: the Clikgate app ID from the SDK's config and the installation ID above, so your server
knows which app (and platform) is calling without mapping platforms to Clikgate app IDs; the server SDK reads it.
Send it only to your own backend, over HTTPS, never to third parties (analytics, ad or other SDK endpoints).

```kotlin
// OkHttp: add the header to calls to your own API only
class ClikgateInstallationInterceptor : Interceptor {
    override fun intercept(chain: Interceptor.Chain): Response {
        val header = runBlocking { Clikgate.getInstallationHeader() }   // OkHttp runs this off the main thread
        val request = chain.request().newBuilder().apply { header?.let { header(it.name, it.value) } }.build()
        return chain.proceed(request)
    }
}
// Java: Clikgate.getInstallationHeader(header -> { if (header != null) builder.header(header.getName(), header.getValue()); });
```

`getInstallationHeader()` is `null` in exactly the cases where `getInstallationId()` is (tracking off, consent denied or not given yet where it's
required, deep-link-only mode), and also when the app ID isn't known yet (an offline first launch before any config
was received). Right after `configure` it waits a few seconds at most for the first config, never on the main
thread; offline it uses the config cached by an earlier launch. It never throws; before `configure` it waits until `configure` runs. Leave the header out when it's
`null`.

## 5b. Send goals

One method for every goal, `Clikgate.goal(...)`:

```kotlin
import java.math.BigDecimal

// A Standard goal: counts when it's sent.
Clikgate.goal("account_opened", value = BigDecimal("2000000"), currency = "NGN", reference = "APP-55231", isFirst = true)
Clikgate.goal("kyc_passed")                                // no value, SDK-generated reference

// A Payment goal: send your payment provider's reference from the checkout's success callback.
Clikgate.goal("purchase", reference = transaction.reference, provider = Provider.PAYSTACK) { result ->
    // result.status: GoalStatus.COUNTED, WAITING, RECEIVED or REFUSED; result.reason says why
}
```

Java: `Clikgate.goal("purchase", null, null, "T123456", Provider.PAYSTACK)` (`@JvmOverloads`).

**The goal's kind is set in the dashboard, never in the call.** A **Standard** goal counts when it's
sent. A **Payment** goal (anything involving money) counts only when your payment provider or your
server confirms it, with the real amount: from the app it is a report that waits for that
confirmation, so pass `reference` and `provider`; a `value` sent from the app is ignored.

| `result.status` | Meaning |
|---|---|
| `GoalStatus.COUNTED` | Counted. |
| `GoalStatus.WAITING` | Stored, not counted yet: `reason = "waiting_for_confirmation"` for a Payment goal until it's confirmed. |
| `GoalStatus.RECEIVED` | Stored, not counted: the name isn't ticked as a goal in the dashboard yet (`reason = "not_counted_yet"`; "Seen from your app and website" › "Count this as a goal") or the goal is archived (`goal_archived`). A success: never retried. |
| `GoalStatus.REFUSED` | Not counted. `reason` is the server's code (`unattributed`, `goal_not_found`, `payment_goal_needs_confirmation` when a Payment goal is missing `provider` or `reference`, `unknown_goal` when the business has switched off "Allow unknown goal names" and the name isn't set up (final, never retried; debug builds log "Goal `{name}` isn't set up in Clikgate"), ...) or, on the device, `invalid_argument`, `feature_disabled` (deep-link-only mode), `opted_out`, `consent_denied` or `sdk_version_blocked`. |

`result.goalKind` (`GoalKind.STANDARD` / `PAYMENT`) and `result.valueIgnored` come from the server.
`onResult` runs on the main thread once Clikgate has answered; while the device is offline the goal
waits in the queue, and a goal still queued when the app closes is sent on a later launch, without a
result. With a test SDK key (`cg_sdk_test_...`) the SDK logs one line when a Payment goal is waiting
for confirmation and one when its value was ignored.

**Providers:** `Provider.PAYSTACK`, `Provider.FLUTTERWAVE`, `Provider.MTN_MOMO`, `Provider.STRIPE`, ...
(`Provider.entries` lists them). For a provider added after this SDK release, use
`Provider.fromString("newpay")` (null when the value isn't a provider key); the server checks it.

**Never put customer data in goal calls; use the business's reference only.** No names, emails,
phone numbers, account numbers or user ids in the key or the reference: `reference` is your own id
for the event (application number, order id, transaction reference).

- **Key:** snake_case, 2–40 characters (`^[a-z][a-z0-9_]*$`), one of the goals defined in the
  Clikgate dashboard (Grow › Goals). A name that isn't a goal yet, or an archived goal, is stored but
  not counted (`RECEIVED`); with "Allow unknown goal names" switched off, an unknown name is
  `REFUSED` (`unknown_goal`).
- **Value** (optional): normal units, never kobo or cents (₦2,000,000 is `2000000`), ≥ 0, at most
  15 significant digits; a `BigDecimal` (never a `Double`), sent as a decimal string. Whether a value is allowed or required, and how many decimal
  places the currency allows, is checked by the server (rejected goals are dropped and logged).
- **Currency** (optional): ISO 4217; omitted = the goal's default currency.
- **Reference:** 1–128 characters. Omit it and the SDK generates a UUID, which only protects
  against double sends from the app: your backend can't refer to it later (reversals, refunds), so
  pass your own when you have one. A second goal with the same key and reference is ignored.
- **isFirst** (optional): your statement that this is the customer's first such event (for
  "click to first purchase"). Clikgate never checks it against an identity.
- **label** (optional): sets the person's label, like `identifyUser(label = ...)` (Growth and up;
  dropped in private mode unless your organisation allows labels there).
- Delivery: queued (SQLite, ≤ 1000 / 1 MB), batched (at 20, every 15 s in foreground, on background and on start)
  and retried (WorkManager offline), attributed to the latest Clikgate link that opened the app, else the install.
  `goal()` is the only method for what happens in your app. Consent: while
  consent is required and `attribution` is unknown, goals wait on the device (up to 7 days); on deny
  they're dropped.
- **Private mode** (an organisation setting for banks, insurers, lenders and health): `goal()`
  works as usual, while the customer ID of `identifyUser()` is not sent (labels only when your organisation allows labels in private mode) (one warning
  in debug builds). Send outcomes and values through `goal()`.
- Goals completed on your server (a loan disbursed days later) should be sent by your backend
  (`POST /v1/goals/events`) with the click id from `attributionMetadata()`, saved with your own
  application when the user starts it.

## 6. Referrals (referee side)

```kotlin
val programId = "rpg_..."

Clikgate.referrals.applyCode(programId, "ADA42") { r ->
    when (r) {
        is ClikgateResult.Success ->
            if (r.value.isAlreadyReferred) toast("You were already invited by someone else") else showReferral(r.value)
        is ClikgateResult.Failure -> when (r.error.code) {
            "code_not_found" -> toast("Unknown code")
            "already_referred" -> toast("Already referred")
            "window_expired" -> toast("Too late to enter a code")
            "self_referral" -> toast("That's your own code")
            else -> toast(r.error.message)
        }
    }
}
Clikgate.referrals.referredBy { r -> r.getOrNull()?.referral?.let(::showInvitedByBanner) }

val referral = Clikgate.referrals.awaitApplyCode(programId, "ADA42")   // suspend; throws ClikgateError
val info = Clikgate.referrals.awaitReferredBy()
```

**Already invited by someone else.** A new user is credited in one referral programme only: the first
whose link or code they used. A later link or code from another programme is recorded with status
`already_referred` (final: it never qualifies), and `applyCode` returns that referral as a success, not an error.
`referredBy`, the deferred deep link and the attribution carry it too, with `winningReferralId` (the referral that
got the credit) when the server names it. Check `isAlreadyReferred` and show "You were already invited by someone
else" instead of a thank-you. The `already_referred` *error* is different: a code typed twice in the same programme.

Referral calls made before the first `/install` completes wait up to 10 s, then fail with
`install_pending`. Errors are `ClikgateError(code, message, status, param)`; backend referral
codes are never retried.

The referrer side (the user's own link and code, stats, sharing) is not in the core SDK: get it
from your backend, or use Engage (section 6d).

## 6a. Feature switches

Each organisation feature can be switched off (per organisation or per app) in the dashboard.
The SDK reads the resolved switches from `/v1/sdk/config` (cached, refreshed on launch and at
most hourly):

```kotlin
if (Clikgate.isFeatureEnabled(ClikgateFeatures.LEADERBOARDS)) showLeaderboardTab()
```

Before the first config is known: `referrals`, `leaderboards`, `offline_codes`,
`app_attribution` on; `identity_checks`, `whatsapp_attribution`, `skan_postbacks`, ... off;
unknown keys off.

Calls of a switched-off feature never crash and never hit the network: they fail with
`ClikgateError(code = "feature_disabled", feature = "leaderboards")`. If the cached config was
stale and the server answers with its no-op body (`200 {"accepted": false, "reason":
"feature_disabled"}`), the call fails the same way, the feature reads as off right away and the
config is re-fetched in the background.

| Feature | Calls |
|---|---|
| `referrals` | `Clikgate.referrals.*`; Engage `referrals.*` |
| `leaderboards` | Engage `leaderboards.*` |
| `offline_codes` | Engage `codes.redeem` |

## 6d. Engage features (apps without a backend)

Nothing extra to install: the Engage features are in `com.clikgate:clikgate-android` (since 2.1.0;
there is no separate `clikgate-engage` artifact). Import them from `com.clikgate.engage`.

`ClikgateEngage` (package `com.clikgate.engage`) calls the same `/v1/sdk/...` endpoints using the
core SDK's installation, SDK key and identity token; `Clikgate.configure` must have been called.
Every call has a callback (main thread) and a `suspend` variant with the same name (throws
`ClikgateError`).

```kotlin
// Referrer side (needs Clikgate.identifyUser)
ClikgateEngage.referrals.createLink(programId, displayName = "Ada") { r -> r.getOrNull()?.let { show(it.code, it.url, it.shortUrl) } }
val link = ClikgateEngage.referrals.createLink()                 // suspend: the default referral programme, no ID needed
val stats = ClikgateEngage.referrals.myStats(programId)          // suspend: clicks, installs, signups, qualified, ...
val mine = ClikgateEngage.referrals.myLink(programId)            // suspend: code, url, shortUrl from the device

// Share a link: each app gets its own version, and the share is recorded
ClikgateEngage.share.referralLink(activity, link, "Join me on MyApp:")                  // share menu
val opened = ClikgateEngage.share.link(activity, "https://inv.myapp.com/summer", "Our summer sale", ShareApp.WHATSAPP)  // false = menu used
// Plain text (nothing recorded)
ClikgateEngage.share.system(activity, "Join me on MyApp: ${link.url}")

// Leaderboards (build your own UI)
ClikgateEngage.leaderboards.top(board, LeaderboardPeriod.CURRENT, segment = null, limit = 50) { r -> }
val me = ClikgateEngage.leaderboards.me(board)                   // rank (null = unranked), score, pending, gapToNext, periodEndsAt
val around = ClikgateEngage.leaderboards.aroundMe(board, radius = 5)
ClikgateEngage.leaderboards.setOptOut(programId, optOut = true, callback = null)
val url = ClikgateEngage.leaderboards.hostedPageUrl(board)       // signed hosted-page URL for a WebView

// Promo / offline codes typed in the app
ClikgateEngage.codes.redeem(input.text.toString()) { r -> }      // offlineTouchId, code, referral?
```

`createLink()` without a `programId` uses the app's default referral programme (the organisation's when the app
has none of its own), so you can ship invites with no programme ID in the app. Its link is saved on the device
apart from links of programmes named by ID. `myStats` and `myLink` still take a `programId` (the stats read names
one programme). Link errors to handle: `EngageErrors.NO_DESTINATION` (the organisation has no website or app yet,
so the link has nowhere to send people), `EngageErrors.PLAN_FEATURE_UNAVAILABLE` (the plan doesn't include
referrals; `error.feature` is `referrals`) and `program_not_found` (no default programme).

Rules:

- A switched-off feature (`referrals`, `leaderboards`, `offline_codes`) fails with
  `feature_disabled` **without a network call**; a server `feature_disabled` answer also switches
  the feature off in the core SDK until the next config fetch.
- `createLink`, `myStats`, `me`, `aroundMe`, `setOptOut` and `hostedPageUrl` act for the user:
  they fail with `not_identified` (no network) until `Clikgate.identifyUser(customerId = userId, identityToken = token)`. Programs
  with `require_identity_token` answer `identity_required` until a valid token was given.
  `top` and `codes.redeem` don't need a user.
- `myLink`: the code and share links, returned instantly from the device (no network, no waiting); use it
  for share buttons. `identifyUser` brings the signed-in customer's referral links with its answer and they
  are saved on the device, so even the first `myLink` usually answers at once; if that identify is still on
  its way, `myLink` waits for it rather than sending a request of its own. Only a link that still isn't on the
  device is read from the server (the link alone, without counts). Saved links are refreshed in the
  background at most once a minute, and belong to the signed-in customer (cleared on sign-out or when
  another customer signs in). `myStats`: live counts. With an identity token stored, `myStats` (and a `myLink`
  read) is sent at once, without waiting for the first install or identify.
- Reads (`myStats`, `top`, `me`, `aroundMe`) are cached **in memory for 60 s** per user (nothing
  on disk); `createLink`, `setOptOut` and `redeem` clear the cache; `ClikgateEngage.clearCache()`
  drops it (e.g. pull to refresh). `hostedPageUrl` is never cached.
- At most **one retry, for network errors only** (interactive calls): HTTP errors such as 429 or
  5xx are reported at once.
- Errors are `ClikgateError` with the backend code: `referrer_not_found`, `client_link_creation_disabled`,
  `referral_link_limit`, `leaderboard_not_found`, `period_not_found`, `invalid_segment`,
  `code_not_found`, `code_expired`, `code_disabled`, `redemption_limit_reached`, `rate_limited`
  (5 code redemptions per hour), plus `hosted_page_unavailable` (server sent no `embed_url`) and
  `share_unavailable` (nothing can show a share sheet). Constants: `EngageErrors`. Referral errors
  from `redeem` carry `offlineTouchId` (the touch was recorded).
- `share.link(context, url, message?, app?, shareUrls?, chooserTitle?)` and
  `share.referralLink(context, link, message?, app?, chooserTitle?)`: each app Clikgate knows gets its own version of the link (a short ending so Clikgate knows where you shared it), other apps get the plain link, and the share is recorded as a share count (the app and the link; no personal data, never a click). The
  menu is `Intent.createChooser` with a per-app text for the apps Clikgate knows and an `IntentSender`
  callback (Engage's own receiver) that reports the app picked; "Copy" counts as another app. With `app`,
  the share goes straight into that app (its packages in turn, then the default SMS or email app) and
  falls back to the menu when it isn't installed; no `<queries>` entry is needed. `referralLink` keeps the
  referral code. Apps with a backend pass the link's `share_urls` (Clikgate API) as `shareUrls`.
- `share.whatsApp` starts `ACTION_SEND` text/plain for `com.whatsapp`, else `com.whatsapp.w4b`
  (WhatsApp Business), else the system chooser; no `<queries>` manifest entry is needed. Pass an
  Activity (with an application context the share starts in a new task).
- Codes: 3–30 characters after trimming (`invalid_argument` otherwise); case, spaces and dashes
  are normalised by the server. Limits are clamped: `limit` 1..100, `radius` 1..25.
- No UI components; no polling or push of rank changes (refresh while the screen is visible).
- Engage models are plain classes (no data-class `equals`/`copy`, to keep the Engage code under its
  44 KB budget). From Java: `ClikgateEngage.INSTANCE.getReferrals().createLink(programId, null, callback)`.

## 6e. In-app messages

Messages your marketing team creates in Clikgate and your app draws itself, in your app's own font, colours and
light or dark mode: inline banners, cards and carousels in named places inside your screens, and bottom sheets,
dialogs and full-screen messages over them. They are standard Android views (no web views, no downloaded code), and a
message only appears once its layout and every image are stored on the phone and checked.

**Packages.** In-app messages come in their own package, **Clikgate Engage**, which you add next to the Clikgate
SDK. The Clikgate SDK itself is the same with or without it:

```kotlin
dependencies {
    implementation("com.clikgate:clikgate-android:2.3.0")
    implementation("com.clikgate:clikgate-engage:1.2.0")   // in-app messages
}
```

Clikgate Engage has its own version, and each release works with a range of Clikgate SDK versions: 1.2.0 with
`clikgate-android` 2.3.0 and later, below 3.0.0. Its dependency names the lower end, so Gradle brings an older
Clikgate SDK up to it. If your app holds the Clikgate SDK at a version outside the range (a forced or strict
version), Clikgate Engage doesn't start and writes one line to Logcat (tag `ClikgateMessages`), for example
`Clikgate Engage 1.2.0 needs Clikgate SDK 2.3.0 or later; this app has 2.2.0. In-app messages are off.` Your app
runs as if Clikgate Engage weren't there: nothing crashes, and every `ClikgateMessages` call simply does nothing.
"Check my setup" in the dashboard shows which of your apps have Clikgate Engage, in which version, and whether
their Clikgate SDK is new enough. (The code is in the package `com.clikgate.messages`. The Engage features of
section 6d, `com.clikgate.engage`, are part of the Clikgate SDK and have nothing to do with this package.)

**Questions and rewards (optional).** Two blocks come in a package of their own, so apps that don't use them don't
carry them: the **Question** block (up to three questions, one at a time: one choice, several choices, a rating of
stars or faces, or a short answer) and the **Reveal** block (a reward under a cover that opens with a tap, with a
code that is copied with a tap). Add the package next to Clikgate Engage, always in the same version, and install
it once when the app starts:

```kotlin
dependencies {
    implementation("com.clikgate:clikgate-engage:1.2.0")
    implementation("com.clikgate:clikgate-engage-blocks:1.2.0")   // Question and Reveal blocks
}
```

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        ClikgateEngageBlocks.install()   // com.clikgate.messages.blocks; any thread, before or after Clikgate starts
    }
}
```

From then on the app tells Clikgate it can draw the two blocks each time it asks for its messages, and only then is
it sent messages that hold one. An app that never calls `install()` is never sent one, and nothing else about its
messages changes; if a message with a block reaches it all the same, nothing of that message is shown and Clikgate
is told why (`block_not_drawn`). `install()` returns `false`, and changes nothing, when the two packages aren't the
same version. What the blocks report: `inapp_question_answered` (one event a question, sent only when the person
taps the final Submit; a message closed before that sends nothing and asks again next time), `inapp_reveal` (once
per person and message; a message revealed before opens revealed) and `inapp_code_copied`. Answers are your
customers' own words: the SDK never writes them to Logcat and keeps them only until they are sent. Both blocks work
with a hardware keyboard and with TalkBack, and with animations switched off on the phone a Reveal opens with one
short fade. In a native Android app that already has Clikgate Engage the blocks add 46.3 KB after R8; our build
keeps them at or under 50 KB.

**Tooltips, spotlights and coach marks (optional).** Guidance points at an element of your screens: a **tooltip**
(a bubble with an arrow), a **spotlight** (the rest of the screen dimmed) or a **tour** of two to five coach marks.
It comes in a package of its own, in the same version as Clikgate Engage. Mark the elements your team may point at
with a stable name (lowercase letters, digits and `_`), then install it once:

```kotlin
dependencies {
    implementation("com.clikgate:clikgate-engage:1.2.0")
    implementation("com.clikgate:clikgate-engage-guidance:1.2.0")   // tooltips, spotlights, coach marks
}
```

```kotlin
ClikgateGuidance.install(this)            // com.clikgate.messages.guidance; in Application.onCreate
depositButton.clikgateAnchor("deposit_button")
// Jetpack Compose: Modifier.clikgateAnchor("balance_card")   (com.clikgate.messages.guidance.compose)
```

Only the name and where the element is on screen are used; nothing it shows is read. With a test SDK key the names
on each screen are sent to Clikgate (at most once a minute a screen) so the dashboard can list them. Guidance is
checked with your organisation's signing keys like any in-app message and follows the same limits, quiet screens
and Test mode; it never shows on top of an in-app message, a story, the keyboard or another guide. When the element
isn't on screen (not marked, hidden, no size, or off screen a second after the screen settles), nothing is shown
and Clikgate is told (`inapp_render_skipped`, reason `anchor_not_found`, once a session); a tour stops at the step
whose element is missing. A guide follows its element when the screen moves or scrolls, and closes when the element
goes, the keyboard opens or an in-app message comes up. The guidance list is asked for when the app opens and
then when Clikgate Engage's own check finds something new, never more often; a picture or list call that fails
waits a minute, doubling to an hour. A guide that was up, however it closed, doesn't come
back in the same session (sessions as Clikgate Engage counts them: a new one after half an hour away). Its pictures are fetched when its screen is in front, and
not while the phone's data saver holds back downloads on a metered network. The back button always closes a guide, a spotlight and a tour always have a close button,
the screen reader reads the guide first, every control is at least 48 dp, nothing moves, and text on the bubble is
black or white, whichever has the higher contrast. Events are the in-app ones (`inapp_view` after a second on
screen, `inapp_slide_view` for each step, `inapp_tap`, `inapp_dismiss`). Frameworks whose views carry their own name
can find elements without marking each view: `ClikgateGuidance.addAnchorFinder { root -> mapOf("name" to view) }`. In a native
Android app that already has Clikgate Engage, guidance adds 30.7 KB after R8; our build keeps it at or under 70 KB.

**One small check per app launch until you publish.** Until your organisation publishes its first message
(separately for Test and Live keys), the message code downloads nothing and draws nothing. It makes one small
check per app launch (a cold start with the app in front, not a return to it, and only when the app has a signing
key for its SDK key's mode): Clikgate's "has anything changed?" answer, which also says whether messages are on. When
they are, it starts at once, so the first message shows without waiting for the Clikgate SDK's hourly settings;
when they aren't, or the check fails, it waits for the next launch. It also looks once a launch, off the main
thread, whether this phone was paired for previews (below): a small file of its own, which a phone that was never
paired doesn't have, and which isn't made by looking. You can also switch
messages off yourself with `ClikgateMessages.setEnabled(false)` (any time, from any thread; remembered across
launches). Deep links, attribution, goals and referrals are never affected.

**Size.** In a native Android app that already has the Clikgate SDK, Clikgate Engage adds 356.3 KB after R8; our
build keeps it at or under 360 KB in a native app. With its Compose layer in use it is 362.5 KB, and in an app made with
React Native or Flutter, which also keeps the hooks those packages call, 362.1 KB; those two figures are measured
and have no limit.

**Only messages your organisation signed.** Before a message can be published, your organisation's own signing
service signs it with a key only your organisation holds. The app shows a message only when that signature checks
out against the public keys built into the app (step 1 below). Clikgate holds no key the app trusts, so nothing its
servers or the network send can add a message or change one. Without your keys in the app, in-app messages stay off.

### One-time setup

1. **Signing keys, attach and theme** (in `Application.onCreate`, after `Clikgate.configure`). Copy your
   organisation's public keys from Settings › In-app messages › Signing. "Match my app" messages take every colour
   and size from the theme, and every message uses your font:

   ```kotlin
   ClikgateMessages.setSigningKeys(listOf("cgpk_live_…", "cgpk_backup_…", "cgpk_test_…"))
   ClikgateMessages.attach(this)
   ClikgateMessages.setTheme(
       ClikgateMessageTheme(
           colors = mapOf(
               ClikgateMessageTheme.PRIMARY to getColor(R.color.brand),
               ClikgateMessageTheme.SURFACE to getColor(R.color.card),
               ClikgateMessageTheme.TEXT to getColor(R.color.ink),
           ),
           darkColors = mapOf(ClikgateMessageTheme.SURFACE to 0xFF1C1C1E.toInt(), ClikgateMessageTheme.TEXT to 0xFFF2F2F2.toInt()),
           cornerRadius = 12f,
           font = R.font.inter,        // your font family resource; 0 for the phone's own font
           fontName = "Inter",
       ),
   )
   ```

   The SDK reads the weights your font family resource lists (each `<font>` entry and its file) and reports them,
   so the editor only offers weights your app has; pass `fontWeights = mapOf(400 to R.font.inter_regular, …)` to
   confirm or correct them. Every weight is drawn with exactly that weight's file, never with a thickened regular; a
   weight your font doesn't have is drawn with the nearest one it has, the same one the previews show. If the font
   isn't a Google font, upload its file once in In-app messages › Theme so previews use it (it is never sent to
   phones). Bottom sheets, dialogs and full-screen messages need nothing more: they appear over the screen in front,
   inside its own content, and the back button or gesture closes them.

   With Jetpack Compose and Material 3, call `ClikgateMaterialTheme()` inside your `MaterialTheme` instead of passing
   colours (primary, secondary, surface, on surface, tertiary, on primary and outline are used).

   The signing keys are public: they can sit in your code or build config, and one list serves every build. A
   build with a live SDK key takes only messages signed with the live or the backup key; a build with a test SDK
   key takes only messages signed with the test key. Never put a secret key (`cgsk_…`) in an app: the SDK refuses
   it. A text that isn't a public key is left out, and the debug log says why: give each key exactly as it is
   shown, with nothing before or after it (a space or a line break at its end makes it another text). When your
   organisation changes a key, add the new public key in a new app version and keep the old one for as long as
   messages signed with it are live (the app trusts up to 8 keys).

2. **Places.** Add a named place wherever an inline message may appear. An empty place is `GONE`: no height, no
   margin, no gap. Give it the width the message should have and leave its height to it:

   ```xml
   <com.clikgate.messages.ClikgatePlaceView
       android:layout_width="match_parent"
       android:layout_height="wrap_content"
       app:clikgatePlace="home_top" />
   ```

   ```kotlin
   // In code
   val place = ClikgatePlaceView(context).apply { placeKey = "wallet_card" }

   // Jetpack Compose (apps that already use Compose 1.6 or later; the SDK never adds Compose)
   ClikgatePlace("home_top", Modifier.fillMaxWidth())
   ```

   Places are listed in the dashboard the first time the app reports them. Keys are lowercase letters, digits and
   `_`, starting with a letter.

3. **Screens.** Report each screen by name, so pop-up messages can show "on screen X" or after some seconds on it,
   and never on quiet screens (login, PIN, OTP, password, payment and any screen your organisation lists). Name the
   screen in `onCreate`, or in `onResume` before `super.onResume()`, so the name is known before a message can
   show; the SDK remembers it for that activity, so coming back to the screen needs no new call:

   ```kotlin
   override fun onCreate(savedInstanceState: Bundle?) {
       super.onCreate(savedInstanceState)
       ClikgateMessages.setScreen("wallet")
   }

   // Jetpack Compose
   ClikgateScreen("wallet")
   ```

   A pop-up message that is still being prepared when the person reaches a quiet screen waits for the next screen
   that isn't. Once your app names its screens, no pop-up message covers a screen it never named (a payment
   library's screen, a lock screen).

4. **Buttons that open a page in your app.** A button can name a path such as `/wallet/fund?amount=5000`. It reaches
   the listener you already gave `Clikgate.onDeepLink`, exactly as a tapped Clikgate link does (its `matchType` is
   `in_app_message`), so your existing deep link routing opens it with no new code. Set that listener before
   messages show: without one, the button opens its fallback (if your team gave it one) or does nothing.

   A button may also name the page by your app's link in its web form, such as
   `https://app.example.com/wallet/fund?amount=5000`. Your listener gets the same path, `/wallet/fund?amount=5000`,
   and the address itself is never opened: nothing is asked of its host, no link is resolved, no click is counted,
   and no browser, no other app and no screen of yours is started for it. So the page a button leads to is exactly
   the one your organisation signed, whoever serves that host. A link on your own scheme (`myapp://wallet/fund`)
   opens your app's own activity for it, and never another app. An address in any other form opens nothing, and
   the button's fallback is next.

   Optionally list the paths your app opens, for the editor's path picker:
   `ClikgateMessages.registerPaths(listOf("/wallet/fund", "/product/:id", "/help/*"))`. A `:name` or `{name}`
   segment stands for any one segment, and a last `*` for the rest of the path. Once you list any paths, a button
   whose path matches none of them opens its fallback instead (this version of your app doesn't have that page);
   list none and every path goes to your listener. "Check my setup" fails the paths step for a button whose path
   isn't listed and that has no fallback.

   A button that opens a web page (`https` only) shows it in a browser tab inside your app (Custom Tabs), or in the
   phone's browser when the message says so. It always goes to a browser, even when another app on the phone owns
   the address (a link to a store opens the store's web page). If the phone's browser doesn't declare itself as one,
   the page is opened as an ordinary web link, which an app that owns the address may then take (a
   `https://wa.me/…` address opens WhatsApp). A Clikgate link's web address opens like any web page; "Allowed web
   addresses" applies to web buttons, not to your own Clikgate links. What a Clikgate link hands your `onDeepLink`
   listener as its data is filled in like a message's texts (`{campaign_name}` and the like). Nothing to set up.

5. **Custom actions** (optional): `ClikgateMessages.registerAction("open_kyc") { values -> showKyc(values) }`. The keys
   you register are listed in the editor. Register them once, in `Application.onCreate`: a handler is kept for the
   life of the process, so it shouldn't hold on to a screen (look up the screen in front when it runs). The handler
   runs on the main thread just after the tap; if it throws, the message stays and the tap is reported as failed in
   the dashboard.

6. **Check my setup.** In a debug build with your test SDK key, run it once and see the result in the dashboard:

   ```kotlin
   ClikgateMessages.checkSetup { steps -> steps.forEach { Log.d("Setup", "${it.name}: ${it.passed}") } }
   ```

   It checks that the Clikgate SDK is a version Clikgate Engage works with, the theme, that the app has a signing
   key for its mode, that messages can appear
   over your screens, places, screens, every button's page and custom action in the messages this phone has,
   languages, a language switch (redrawn within a second) and whether your font has every letter of each language.
   The dashboard compares the IDs of the keys the app has with the keys your signing service signs with.

### Your app's own variables

Names are shared with Clikgate; values stay on this device and are never sent to Clikgate. A message can greet a
person by name or show a balance your app knows, written `{{first_name}}` or, with a fallback for that one use,
`{{first_name|there}}`. Tell the SDK which names your app can fill and what each one means (the dashboard lists
them for the editor), then give the values when a message asks:

```kotlin
ClikgateMessages.setLocalVariables(listOf(
    ClikgateLocalVariable("first_name", "The person's first name"),
    ClikgateLocalVariable("balance", "Wallet balance, formatted"),
))
ClikgateMessages.onMessageValues { needed -> mapOf("first_name" to user.firstName, "balance" to wallet.shown) }
```

- **Only names and descriptions are sent**, with your app version, and again only when they change. The debug
  log says `Local variables: names reported, values never sent`.
- **Values are asked for just before a message is drawn**, off the main thread, only for the names that message
  uses and that you listed. An answer that takes longer than 300 ms, or throws, leaves the fallbacks. Values
  are plain text, at most 60 characters (fewer when your Clikgate settings say so), and are never stored,
  logged or sent. A name without a value takes that use's fallback, then the one the message
  gives for the name.
- **Clikgate's own values** (`{{campaign_name}}`, `{{reward_amount}}` and the others) are written the same way and
  filled by Clikgate. A message with a value missing and no fallback is not shown.
- **Preview on my phone** always covers these values in its pictures, in texts and in button labels alike. They
  never leave the phone.

### Stories

A story is a short run of full-screen parts (up to 10) that people tap through. In a place, the stories for it show
as a row of up to 8 circles with their labels: a ring in your theme's primary colour for a story not seen yet, a
grey one once it was opened. Unseen stories come first, then by priority. Screen readers call each one "Story:
Offers, not seen" (or "seen"). A place shows its circles only once every picture of the story is on the phone; a
place with no story to show takes no space. A story with a trigger opens over the screen by itself instead, and
follows the same limits and quiet screens as other pop-ups.

Each part shows for its own time (3 to 15 seconds) with a bar per part at the top, your app's name, the story's label
and a close button. Tap the right side for the next part, the left side for the one before, hold to pause, pull down
to close. When the phone is set to remove animations, or a screen reader is on, parts wait to be moved on and next
and back buttons show. `ClikgateMessagesHost.setPopUpsAllowed(false)` closes a story that is up. The dashboard sees
`inapp_view`, `inapp_story_part_view` and `inapp_tap` with the part's ID, `inapp_story_close` with the part it was
closed on, and `inapp_story_complete` when the last part ran to its end. Nothing to set up beyond a place.

**Tablets.** A message can be meant for phones or for tablets only: a tablet is a device whose screen is at least
600 dp on its shorter side. On a wide screen, messages keep to a readable column (dialogs 480 dp, bottom sheets
640 dp, full-screen messages and stories 600 dp), centred.

### Languages

The SDK follows your app's language, not the phone's. On Android 13 and later it reads your app's languages from its
locale config (`android:localeConfig`) and the language chosen for your app (the per-app language, also set by
`AppCompatDelegate.setApplicationLocales`). On older versions, or to override, tell it once; when your app switches
language itself, tell it again, and messages on screen are redrawn in the new language within a second (or close
when they have no version in it and no fallback):

```kotlin
ClikgateMessages.configure(languages = listOf("en-NG", "pcm", "yo", "ha", "ig"), language = "yo")
ClikgateMessages.setLanguage("ha")
```

The version shown is the first that exists of: the exact code (`en-NG`), the base language (`en`), the message's
own fallback, your organisation's default. Nigerian Pidgin (`pcm`) never falls back to English unless the message
says so. A text can use one of your app's own translation keys (`wallet.fund_now` is the string resource
`wallet_fund_now`); it is read from your app's resources in its language, and the typed text is used when the key
isn't there. Right-to-left languages mirror the message.

### When messages show

Inline messages show whenever their place is on screen and a message is eligible (one per place; higher priority
first, then the one shown least; a place your organisation sets to rotate shows up to five as a carousel). Pop-up
messages show on app open, on a screen, after some seconds on a screen, after a goal is reached, or after the app is
opened from a Clikgate link (also on the first open after install, once the deferred deep link is matched), at most
one per session by default. Your organisation sets the limits (by default one message a day and three a week per
person) and quiet screens in Settings › In-app messages.

- **A message's own limit only narrows.** A message can be given a lower day or week limit than your
  organisation's. A higher one is not used: the organisation's limit is the ceiling.
- **The most the app accepts** is 50 messages a day, 200 a week and 5 pop-ups in a session, whatever it is sent.
- **The built-in quiet words** (login, pin, otp, password, payment) always apply, and the quiet screens and
  words your organisation lists are added to them. Only settings your organisation's own signer signed can
  turn the built-in words off (see "Signed settings" below).

**Updates without an app restart.** While your app is in front, the add-on asks Clikgate a tiny question, "has
anything changed?", and fetches the messages only when the answer changed (after a random wait of up to 30
seconds, so that phones don't all ask at the same moment). It asks when the app opens (and then fetches the
messages at once), when it comes back to the front, when the network comes back, and every 180 seconds while it is
in front. A new message, an edit or a pause reaches the phone within about 4 minutes while the app is open, and at
once when it is next opened.

```kotlin
ClikgateMessages.checkInterval = 120.seconds   // import kotlin.time.Duration.Companion.seconds
```

- **Default and range.** 180 seconds unless you set it; from 60 to 900 seconds. A value outside is brought into
  that range, and the debug log says so in one line. "Check my setup" in the dashboard shows the interval each app
  uses.
- **Saving data.** A "nothing changed" answer is under half a kilobyte. A check is skipped when the add-on talked to
  Clikgate within the interval (for example to send views), though never twice in a row. In Data Saver (on a
  metered network) or on a 2G connection the add-on checks every 10 minutes, or at your interval if that is longer.
  Clikgate can ask every phone to check less often, never more often. There are never more than 60 checks an hour.
- **Never in the background.** Nothing is checked or fetched while the app is in the background; one check comes
  when it is back in front.
- **When Clikgate can't be reached**, nothing is shown to the person and the messages stored on the phone keep
  working; the add-on tries again after 1, 2, 4 and 8 minutes, then every 15 minutes, and goes back to its interval
  after the next answer. A pause can't reach phones while Clikgate can't be reached: the message keeps showing until
  then, or until the end it was signed for. A schedule's start and end follow Clikgate's time when the phone's
  own clock is more than a minute off it; the start and end a message was signed for hold only when both clocks
  agree, so Clikgate's time can end a message sooner but never keep it on or start it early.
- **Faults.** Anything that goes wrong in the checks is caught inside the add-on and never reaches your app; the
  next check still comes on time. Three such faults within ten minutes switch in-app messages off until the app is
  next started.
- **What changes on screen.** A place on the screen the person is looking at updates where it is: a new message
  appears, a changed one is replaced, a paused one leaves (at once with animations off). A pop-up that is open is
  never changed under the person: a new version shows from its next display. A pop-up whose message was paused,
  stopped or revoked is taken off when the phone learns of it; nothing is counted as dismissed.

### Preview and test tools

- **Preview on my phone / Show now:** pair the phone with the dashboard as a preview phone. It works in a test
  build (a test SDK key) and in the app people have from the store (a live SDK key).

  ```kotlin
  ClikgateMessages.pair(code) { taken -> }
  ClikgateMessages.pairFromClipboard(context) { taken -> }   // debuggable builds only
  ClikgateMessages.showPairingScreen(activity) { taken -> }  // debuggable builds only
  ClikgateMessages.unpair()
  ```

  - **Pairing with the QR code needs no code of yours.** When your organisation has a link domain, the dashboard's
    QR code is a Clikgate link on it. Scanning it with the phone's camera opens your app like any of your Clikgate
    links, and the Clikgate SDK takes it as it takes every link you already hand it (sections 3 and 4; your
    `onDeepLink` listener gets it with the path `/`). The phone then asks the person holding it: "Pair this phone
    to preview drafts?", with your app's name and what pairing does. Only "Pair" pairs the phone. Nothing is
    sent before that answer, "Not now" changes nothing, and one scan is asked about once. This works before your
    first message is published too. Any other link causes nothing: no call, no file, nothing on screen. For
    a person who opted out of tracking, and where consent is required until attribution consent is given, the
    SDK doesn't name the link that opened the app: pair with the code there.
  - **Pairing.** Give `pair` the code the dashboard shows, or the whole text of its QR code
    (`clikgate-pair:<code>`). The phone asks the person holding it first, on a small screen of the SDK's own:
    "Pair this phone to preview drafts?", with your app's name and what pairing does. Only "Pair" sends the code;
    "Not now" sends nothing and leaves the code unspent. `pair` needs a screen of your app in front to ask on.
    A code works once and for ten minutes. With the code the phone sends its model
    (for the dashboard's "Pair this Pixel 8?") and a preview ID that it makes for itself from random bits for
    each pairing: Clikgate learns that ID and never chooses it. The listener is called on the main thread, with
    `true` when Clikgate took the code, and `false` for a text that isn't a code, for "Not now" and when there
    was no screen to ask on. Whoever made the code then confirms the phone in the dashboard, and only
    after that is a preview sent to it; for the next ten minutes the app looks for its first preview every few
    seconds while it is in front, so nobody has to close and open it. The phone stays a preview phone for 90 days
    after it was paired or last got a preview; your team can remove it in the dashboard at any time. A pairing
    belongs to the SDK key the app was built with. Call `pair` after `attach` and `setSigningKeys`: before that
    it answers `false` and sends nothing, so a code is never spent on a phone that couldn't show a preview.
  - **Where the code comes from.** The SDK never asks for the camera. A phone is paired only by the person holding
    it, and the question above makes sure of it: whatever handed `pair` the code (a scanner or a field on a
    screen of yours, a link that opened the app), nothing is sent until that person has said "Pair" on the
    phone. In a debuggable build, `pairFromClipboard` reads the code you copied after scanning the QR code with
    the camera app and asks the same question, and `showPairingScreen` shows a small screen to type or paste the
    code into, which names your app and says what pairing does itself; in any other build
    `pairFromClipboard` doesn't read the clipboard and answers `false`, and `showPairingScreen` shows nothing and
    returns `false`.
  - **What a preview is.** A draft that your organisation's own signing service signed **for this one phone**
    (for its preview ID): with your test key in a test build, with your live key in the app from the store, where
    it ends 30 minutes after it was signed. The app shows it only when it names this phone's preview ID, letter
    for letter, and its end hasn't passed.
    No other phone shows it, also not another paired phone. It looks just as the message will, and it counts for
    nothing: no view, no tap and no limit. "Show now" of a published Test message works in test builds; in the app
    from the store only a preview is ever shown on request. A phone that isn't paired obeys no request to show a
    message.
  - **Before your first Live message.** A paired phone stays a preview phone from one launch to the next, in a
    test build and in the app from the store, also while nothing is published: at each launch the pairing the
    phone saved is looked up once, off the main thread. No call is made for it, and a phone that was never paired
    has nothing to look up. While a phone is paired and the app is in front, it waits for the dashboard's word
    while "Preview on my phone" or "Show now" is open there, so a preview arrives at once without restarting the
    app; with neither open it asks every few minutes. A preview stays in its place for as long as it lasts; a
    preview pop-up opens when the dashboard sends it, not again after it was closed.
  - **Unpairing.** `ClikgateMessages.unpair()` ends the phone's time as a preview phone at once: it forgets its
    preview ID, a preview that is on screen is taken off, and Clikgate is told so the dashboard lists the phone no
    more (the phone is unpaired also when that call doesn't get through). Call it from the same screen for your
    team that pairs. To preview again, pair the phone again.

  When a previewed message is on screen in its place (or as a pop-up), a paired phone sends the dashboard a picture
  of **the message alone** (never the rest of your screen), with three checks (it fits its place or the screen, no
  text is cut off, every image is drawn) and the phone's model, Android version, screen width, light or dark, text
  size and the language the message is in. Each look is sent once: switching to dark mode or another language
  sends a new one. A message changed in the dashboard since the phone got it is sent again once the phone has the
  new version. Nothing is sent from a phone that isn't paired, for a message that isn't a preview, or for a
  message opened out of its place.

- **Debug log** (debuggable builds with a test key): `ClikgateMessages.isDebugLogEnabled = true` explains in Logcat
  (tag `ClikgateMessages`) why each message did or didn't show, with internal ids only. A debuggable build that
  you shrink with R8 doesn't carry the log's lines: the add-on's own rules leave them out, to keep release apps
  small.
- **Clear cache** (a test SDK key): `ClikgateMessages.clearCache()` deletes stored images and messages, to try the
  first download again. In an app with a live key it does nothing. It never forgets a revoked key or the newest
  version it has seen of a message.

### Safety, accessibility and privacy

- **What the app checks before a message can show.** One of the keys built into the app signed exactly this
  message (Ed25519 or ECDSA P-256); it was signed for this app (its package name) and for its mode (Live or Test);
  its signed start has come and its signed end hasn't passed, by the phone's own clock; a preview of a draft was
  signed for this very phone. Every image is checked against the checksum inside the signed message, and
  everything the message shows and does (layout, text, buttons, links) is taken from the signed message alone. The
  app remembers the newest version it has seen of each message and never goes back to an older one. When your
  organisation revokes its main key with its backup key, the app refuses that key from then on, for good, and
  takes a message that only that key signed off the screen when it learns of it. A
  message that fails a check is never shown and is reported as a skipped render with the reason
  `signature_invalid`; with the debug log on, Logcat says which check failed.
- **Ending a message is signed too.** When your team ends or archives a message, your signer signs a
  withdrawal notice for it, and the app takes the notice in before it looks at any message. From then on the
  app refuses every version of that message up to the one that was ended, in every variant, also when the
  message is offered again later without the notice: this is kept with the versions the app remembers, for
  good. A version published after that shows as usual. A notice counts only when one of the keys built into
  the app signed it, for the app's mode; any other is ignored. Pausing a message makes no notice, so a pause
  can be undone. A notice, like a key's revocation, is taken in also when the answer says the messages are
  switched off, so nobody who controls what the app is sent can hold one back that way.
- **Signed settings.** Your organisation's limits, its quiet screens and words and its list of allowed web
  domains can be signed by your signer like a message. The app then uses the signed settings whole, and
  nothing unsigned can replace or widen them:

  | The app | Limits | Built-in quiet words | Quiet screens and words | Web domains |
  |---|---|---|---|---|
  | holds signed settings that are valid now | the signed ones | on, unless the signed settings turn them off | the signed ones | the signed list |
  | held signed settings before, and none is valid now (they ended, or their key was revoked) | 1 a day, 3 a week, 1 pop-up a session | on | the unsigned ones, added | the unsigned list, and only hosts the last signed list also had |
  | never received signed settings | the unsigned ones, at most 50 a day, 200 a week and 5 a session | on | the unsigned ones, added | the unsigned list |

  Signed settings always carry an end, and Clikgate asks your signer for new ones before it comes. The app
  keeps the signed text and its signatures, and nothing else that came with them. The app
  remembers the version of the settings it took in and never goes back to an older one. Once an app has
  taken in signed settings it never trusts unsigned limits again, so keep your signer reachable: if signed
  settings run out and no new ones arrive, messages keep showing at the lowest limits until they do.
- **Words filled in for one person** (a campaign's or a partner's name, a referrer's first name, a reward amount)
  come with delivery and aren't signed, so the app uses one only in a narrow shape, the same on every platform:
  - a name is a few words (two for a first name, five for a campaign or a partner) of letters of one script,
    with at most three marks on a letter, single spaces and a little punctuation. A first name holds no digit;
    a campaign's or a partner's name holds at most two, or one year and no other digit ("Sale 2026"), because
    a short code is a number to text or to dial. A full stop only ends one letter or a usual short form ("J.",
    "Ltd.") or stands inside a number. A name can't be written like a web address, and it can't hold a word
    nobody should be asked for (a PIN, a one-time password, a card number), however it is spelled: in
    capitals, with look-alike letters, digits or signs ("P!N"), with marks, spaced out or run together. A
    campaign's or a partner's name can't tell the reader to do something or how to reach somebody either
    ("send", "call", "WhatsApp");
  - an amount is one number with a currency before it, after it or both: no leading zero, at most nine digits
    before the decimal mark, thousands in threes when it is grouped, at most two digits after the mark.

  Anything else isn't used: the words your organisation signed for that case are shown, or the message isn't
  shown. A placeholder is replaced once, from the start of the text, by the value, else by your fallback for the
  language being shown, else by the one for the message's default language. A value that is used goes into the
  text as a piece of its own (between two invisible direction marks), so a name written in another script can't
  change the order of your words around it; your fallback text goes in as it is. Every paragraph is set from its
  first letter's direction, whatever the app's own. `{goal_progress}` is never taken from outside: the app counts it itself, as "2 of 3" in the app's
  language, from the goals of the message's progress bar (or the goals the message itself names) and the goals
  Clikgate says this person has reached.
- All message work runs off the main thread except building the views, which is done in short slices between
  frames. Every call into a message runs inside a guard with a time limit: an error in a message, or a call that
  holds a frame, takes that message down and is reported as a skipped render, and repeated failures switch
  messages off until the next launch. Nothing in a message is timed while nobody can see it: no countdown ticks
  and no view is measured while the app is in the background.
- Every call to Clikgate for messages, and every image download, has a time limit for the whole call (a minute)
  and a size limit. An answer is read as it arrives and given up as soon as it is larger than allowed (one that
  says beforehand that it is, at once), and a call still going when its time is up is ended, also while the server
  is still sending its headers. A faulty proxy or server can't fill the app's memory or keep its messages waiting.
- TalkBack reads messages in order; headings are marked as headings, images read their description (an image
  with no description in the language shown is passed by), buttons have
  labels and touch areas of at least 48 dp and can be reached with a keyboard or a switch, and focus moves into
  pop-up messages and back on close (a pop-up is read part by part, never as one control). A countdown is read
  with its label and the time left as it is when it is read ("Offer ends in, 2 hours, 13 minutes left"); nothing
  is announced every second. The time is said in words in English and French, and as numbers ("2:13:44") in
  Yoruba, Hausa, Igbo and Nigerian Pidgin. A progress bar is read with its value ("2 of 5"). A banner, card or
  slide that opens with a tap anywhere on it is read
  as one button named by its words, and TalkBack can open it; the buttons on it stay buttons of their own.
  Carousels don't move by themselves with animations off, while any accessibility service is on (TalkBack,
  Switch Access, Voice Access) or while keyboard or switch focus is inside them, and with animations off a swipe
  comes to rest at once. They announce "Slide 2 of 4" (also with the
  indicator set to none), and are read as a pager: TalkBack's page actions, and the indicator, move between
  slides. The indicator is drawn light on a dark screen. At its first and last slide, a carousel that doesn't
  loop leaves a sideways swipe to the screen around it (a pager or a drawer of yours).
- **Text size, light and dark.** "Match my app" text grows with the phone's text size as your app's own text does
  (up to 2×, the largest size Android offers). Custom designs and Image banners keep their fixed design: their
  text grows up to your organisation's cap of 1.15× to 1.3×. In a carousel each slide follows its own design. A
  message that has grown taller than its room scrolls inside it. When the text size or light and dark mode change
  while a message is up, it is drawn again as it should look now, in its place or over the screen, whether the
  system rebuilds your screen or your screen handles the change itself (`android:configChanges`). It is the same
  showing: no second view is counted and nothing is dismissed. A change that makes no difference to a message
  doesn't draw it again.
- **The same layout everywhere.** Messages follow the shared layout rules (1.3.0) that the dashboard's preview
  and every Clikgate platform follow, and pass the same layout suite box for box. Custom designs and Image banners
  are laid out once on their design frame and scaled to the width they get, at most 480 dp: on a wider screen
  they are centred. Lines break only at spaces, never inside a letter, an emoji or a flag, and a no-break space
  keeps its words together. The messages of a rotating place share the height of the tallest, so the place
  doesn't jump. A message larger than any message may be (a text over 2,000 letters or 200 lines, a frame over
  4,000 units) isn't shown and is reported as a skipped render with a reason that says which limit
  (`text_too_long`, `too_many_lines`, `frame_too_tall`, `box_out_of_bounds`, `image_size`). A countdown set to
  hide at its end goes, with its gap, when it ends while the message is up: the message is drawn again as the same
  showing, with no second view counted.
- The SDK sends message ids, event types, the language codes and the setup facts listed above, with the IDs of
  the signing keys built into the app (an ID names a public key; it is not a key), Clikgate Engage's version and
  the Clikgate SDK's. It never sends
  screen content, message text or anything that identifies the person: in-app message calls carry the SDK key, the
  SDK version and the installation id, and never the customer ID or identity token you give `identifyUser`. Images
  are stored in the app's cache folder (at most 10 MB); the SDK's own state is in the no-backup folder, never in
  backups.
- No new permissions, no web views, no third-party image libraries; Compose is used only when your app has it.

## 7. Push token, uninstall tracking and pushes Clikgate sends

Turn on uninstall tracking in the dashboard (Settings › Features) and upload your FCM credentials
(Connect › Apps › your app › Push credentials). If the app ships
Firebase Cloud Messaging, that is all: on each launch the SDK reads the FCM token itself
(`FirebaseMessaging.getInstance().getToken()`, by reflection; the SDK still has no Firebase
dependency) and sends it when it changed, which also picks up rotated tokens. Users don't have to
allow notifications: the SDK never asks for notification permission and never shows anything.
Without Firebase Messaging in the app nothing happens (one debug log).

The automatic token is used only while uninstall tracking or Clikgate-sent push (below) is on for the app (cached
config counts),
tracking isn't opted out, the SDK version isn't blocked and consent allows tracking; it is
re-checked when consent or opt-out changes to allowed. A token you pass to `setPushToken` in the same
launch always wins.

Keep the one filter line so Clikgate's silent checks never reach your own handling:

```kotlin
class MyMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        if (Clikgate.isClikgateMessage(message.data)) return   // uninstall check: show nothing
        // your own handling
    }
}
```

To control push registration timing yourself, set `ClikgateOptions(automaticPushToken = false)`
and pass the token:

```kotlin
// After Firebase is initialised:
FirebaseMessaging.getInstance().token.addOnSuccessListener { Clikgate.setPushToken(it, PushProvider.FCM) }

class MyMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) = Clikgate.setPushToken(token, PushProvider.FCM)
    // onMessageReceived as above
}
```

Side effect, honestly: reading the token early creates the app's FCM registration at launch, and
any other push tool in the app that reads the same token gets it too (it may count the device as
registered). Users still see no notifications without permission. If you turned off FCM auto-init
(`firebase_messaging_auto_init_enabled = false`) to delay registration, set
`automaticPushToken = false` and call `setPushToken` when you are ready.

The SDK's consumer R8 rules keep the two Firebase methods it calls and use `-dontwarn`, so apps
without Firebase build cleanly. The token is sent only when it changed. Clikgate's checks are
data-only messages (`{"cg": "uc"}`, normal priority, TTL 0); they never show a notification and
need no notification permission. Uninstalls are detected only for installs that registered a token
and only after you upload FCM credentials in Clikgate.

### Pushes Clikgate sends for your flows

When the app has **Send flow push messages** on (Connect › Apps › your app › Push credentials), a flow's push step
is sent by Clikgate with your Firebase credentials. The SDK sends the FCM token only while that switch or uninstall
tracking is on (`/v1/sdk/config` says so); with both off it sends no token. Asking for notification permission
(`POST_NOTIFICATIONS` on Android 13+) stays with your app: the SDK never asks.

- **Permission and opt-out.** With the token the SDK sends whether notifications are allowed (read each time the
  app comes to the foreground) and your app's own push opt-out. Clikgate never sends a flow push to a device with
  notifications off or opted out:

  ```kotlin
  Clikgate.setPushOptOut(true)   // the person turned marketing push off in your app's settings
  ```

- **Opens.** A tap on a push the system showed while the app was in the background opens your launcher activity
  with the push's data; `Clikgate.handleIntent` (which you already call in `onCreate` / `onNewIntent`) reports it.
  When you show the notification yourself (the app was in the foreground), put `message.data` in its intent's
  extras, or call:

  ```kotlin
  Clikgate.handlePushOpened(message.data)   // true for Clikgate's flow pushes, false (and nothing sent) otherwise
  ```

Clikgate's flow pushes are FCM notification messages whose data has `cg_t = "fp"`, `cg_d` (the delivery ID), and
`cg_l` when the step has a deep link; the image is the notification's own image. `isClikgateMessage` stays false
for them: they are meant to be shown.

### Rich push designs (optional add-on)

Rich push designs are pushes your team designs in Clikgate: a big image with up to three buttons, a countdown, a
progress bar or a carousel of two to five pictures. They are drawn on the phone by an add-on to Clikgate Engage,
`com.clikgate:clikgate-engage-rich-push`, in the same version as Clikgate Engage. Phones of an app version without
it are sent the plain push instead, with the same title and text.

```kotlin
dependencies {
    implementation("com.clikgate:clikgate-engage:1.2.0")
    implementation("com.clikgate:clikgate-engage-rich-push:1.2.0")
}
```

```kotlin
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        ClikgateRichPush.install(this)   // com.clikgate.messages.richpush; any thread
        // Optional: your channel, small icon and colour (else Firebase's manifest defaults, else its own channel)
        ClikgateRichPush.setNotificationChannel("offers")
    }
}

class PushService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        if (Clikgate.isClikgateMessage(message.data)) return
        if (ClikgateRichPush.handle(this, message.data)) return   // true: a rich push, drawn or cleaned up
        // your own pushes
    }
}
```

- **Signed designs only.** A design is fetched from Clikgate (or the phone's cache) and drawn only when your
  organisation's signature on it holds against the keys you gave `ClikgateMessages.setSigningKeys`, for this app,
  in its signed time. The push itself carries ids and a few values; values are taken only in the shapes in-app
  messages allow.
- **Always a notification.** When anything fails (no network, a picture that didn't arrive or whose bytes don't
  match, a signature that doesn't hold, a value the design needs that wasn't sent), the push's plain title and text
  are shown, and Clikgate is told why (`rich_push_fallback` with a reason code).
- **Both senders.** Pushes your own server sends through Clikgate's API (with values only your server knows, such
  as an amount due) are drawn the same way as the ones Clikgate sends for your flows.
- **Buttons and taps.** Buttons open a page of your app, your own link, a web page, another in-app message or a
  custom action you registered with Clikgate Engage; "remind me later" shows the push again after the hours the
  design names (a reminder that would fall between 21:00 and 07:00 on the phone waits for 07:00, one the flow
  cleaned up meanwhile isn't shown, and one lost to a restart is set again when the app next opens), and an answer
  button notes the answer (on Android 12 and later only once the phone is unlocked). Taps, button presses, dismissals and answers are reported
  with ids only: never the push's words, its values or anything about the person.
- **Pushes that clean up after themselves.** When the person does what the push asked (pays, finishes sign-up),
  Clikgate takes the push off the phone or replaces it with the design's signed "done" version. The add-on also
  checks for such clean-ups when the app opens; for pushes your own server sends, that check is how they arrive.
- **Notification permission.** The add-on adds no permissions to your app. On Android 13 and later, declare
  `<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />` in your app's manifest and ask the
  person for it yourself, as for any push; until they allow it, rich pushes aren't shown.
- **Notifications off.** When the person turned the app's notifications or the push's channel off, nothing is
  drawn, fetched or reported.
- **Small icon.** Set a white-on-transparent small icon with `ClikgateRichPush.setSmallIcon` (or Firebase's
  manifest entry). Without one the app's launcher icon is used, and on Android 8.0, where an adaptive launcher icon
  can't be drawn there, a plain system icon.
- **Web buttons** follow your organisation's allowed web domains, as in-app message buttons do.
- **Battery savers.** Rich pushes are sent as high-priority data messages. Without the design cached, the plain
  version is shown first and the design replaces it in place, without a second sound, so a phone that ends the work
  early has still shown the push. All the work fits in 8 seconds. When the app opens on Wi-Fi (or mobile data the
  data saver allows), the app's live designs and their pictures are fetched ahead, so most pushes draw without a
  network call. With the data saver on a metered network, or on 2G, no picture is downloaded: a design whose
  pictures aren't on the phone shows its plain version. After a call Clikgate didn't answer (or answered "not
  now"), the add-on waits before asking again: a minute, doubling to an hour, and at least what Clikgate asks for. On phones that stop apps in the background unless they are allowed to start by themselves (Tecno,
  Infinix, itel and other brands with an "auto-start" or "app launch" list), data messages reach the app only when
  it is allowed there; ask your users to allow it if your pushes matter to them.

In a native Android app that already has Clikgate Engage, the rich push add-on adds 45.0 KB after R8; our build
keeps it at or under 60 KB.

Apps without native Clikgate Engage, such as Flutter apps, get the same designs from
`com.clikgate:clikgate-rich-push-core`, which needs only the Clikgate SDK; the Flutter package brings it in, so
there is nothing to add by hand.

## 8. Privacy and opt-out

```kotlin
Clikgate.setTrackingEnabled(false)   // clears the queue, tells Clikgate to erase device data, stops all calls
Clikgate.setTrackingEnabled(true)    // resumes (same installation)
```

Opting out before the first launch's install records only an organic, opted-out
installation. While opted out, Clikgate links still reach `onDeepLink` with the URL's path and
query parameters (no server call).

**Fraud signals.** The install request carries `is_emulator` and `is_rooted` (1.1.0+) from cheap
on-device heuristics (Build properties; `test-keys`, `su` paths and, below Android 11, known root
apps), plus the Play Install Referrer click and install-begin times. They need no permission and
no `<queries>` entry, never block the install, and are hints for Clikgate's fraud scoring, not
proof. Not sent when the user opted out.

**Backup.** The SDK keeps its state and its event database in the app's no-backup folder
(`noBackupFilesDir`), which Android never includes in Auto Backup or device transfer (a restored
app is a new installation). State written by an earlier SDK version is moved there on the first
launch after the update. The SDK's manifest also excludes the earlier locations,
`clikgate.prefs.xml` and `clikgate_events.db`, for app versions that still hold them. If your app declares
its own `android:fullBackupContent` / `android:dataExtractionRules` (Android Studio's templates
do), `npx @clikgate/setup` adds these excludes to your files and resolves the merge with
`tools:replace`; `npx @clikgate/setup doctor` checks it (`android.backup_rules`). By hand:

```xml
<application
    android:fullBackupContent="@xml/backup_rules"
    android:dataExtractionRules="@xml/data_extraction_rules"
    tools:replace="android:fullBackupContent,android:dataExtractionRules">
```

```xml
<!-- in <full-backup-content> and in both <cloud-backup> and <device-transfer> -->
<exclude domain="sharedpref" path="clikgate.prefs.xml" />
<exclude domain="database" path="clikgate_events.db" />
<exclude domain="database" path="clikgate_events.db-journal" />
```

## 8a. Consent (1.2.0)

```kotlin
Clikgate.setConsentRegion("DE")   // optional hint: "EEA", "UK" or an ISO 3166-1 alpha-2 country
Clikgate.setConsent(
    analytics = ConsentState.GRANTED, attribution = ConsentState.GRANTED,
    adUserData = ConsentState.DENIED, adPersonalization = ConsentState.DENIED,
)                                  // a null / omitted purpose stays unchanged
val consent = Clikgate.getConsent() // purposes + region + required (null while unknown)
```

- Purposes: `analytics`, `attribution`, `adUserData`, `adPersonalization`; each `GRANTED`, `DENIED` or
  `UNKNOWN` (default). Stored on the device and sent with every request.
- Whether consent is **required** comes from the app's consent mode in Clikgate (EEA, UK and
  Switzerland by default) for the device's region (your hint, else the IP country). Before the first
  config only a hint in those regions counts.
- Required and `attribution` **unknown**: the SDK buffers on the device (up to 7 days or 1,000 goals)
  and sends nothing identifying (no install, open, goals; `/config` without the installation id).
  Clikgate links still reach `onDeepLink` (delivered locally with their query parameters), and the
  install referrer is kept. **Granted** sends the install and the buffer; **denied** drops it (and, if
  your organisation enabled anonymous counts, sends one identifier-free install count).
- Referral calls refused because of consent fail with `ClikgateError.CONSENT_REQUIRED`.
- `setTrackingEnabled(false)` still wins over consent. All consent calls work before `configure`.
- Screen size is sent only when probabilistic matching is enabled for the app **and** attribution
  consent allows it (otherwise Android sends no probabilistic-matching signal).

## 8b. Google click ids and the version policy

- `gclid` / `gbraid` / `wbraid` in a Clikgate App Link that opens the app, or in the Play install
  referrer (Google Ads auto-tagging), are sent with the install, `/resolve` and the next app open.
- LinkedIn `li_fat_id`, Snap `ScCid` and X `twclid` arrive in the same Clikgate links (and the Play referrer) when your app
  passes ad click IDs (dashboard, per network); they reach Clikgate inside the launch / resolved URL and the
  referrer, unchanged.
- Clikgate tells old SDK versions to update: a deprecated version logs a warning once per launch; a
  blocked version logs an error and only makes basic calls (links then open locally; goals only if Clikgate allows them). Calls a blocked
  version may not make fail with `ClikgateError.SDK_VERSION_BLOCKED`.

## 8c. Firebase forwarding and sales metadata

```kotlin
// On every launch (before or after configure):
Clikgate.enableFirebaseForwarding(FirebaseForwardingOptions())

// Paystack / Flutterwave checkout: put these in metadata / meta so Clikgate can match the sale.
val metadata: Map<String, String> = Clikgate.attributionMetadata() // {"cg_click_id": ..., "cg_link_id": ...}
```

- Needs Firebase Analytics in your app (`com.google.firebase:firebase-analytics`; the SDK finds it by
  reflection and has no Firebase dependency), GA4 forwarding switched on for the app in Clikgate, and
  `analytics` consent. Logs `clikgate_attribution` once per install (`cg_source`, `cg_medium`,
  `cg_campaign`, `cg_channel`, `cg_link_id`, `cg_match_type`), sets `cg_first_source` /
  `cg_first_campaign`, and reports
  Firebase's app instance id to Clikgate for server-side GA4. Without Firebase it does nothing.
- `attributionMetadata()` is empty when nothing is attributed, when tracking is off, or when consent
  is required and attribution isn't granted.

## 9. Play Integrity (optional)

Add `com.google.android.play:integrity` (the SDK compiles against it but doesn't ship it; it's detected
at runtime, Android 6.0+) and set `attestation = Attestation.PLAY_INTEGRITY_IF_AVAILABLE`. When the
app's Clikgate settings enable Play Integrity (`monitor` / `enforce`) and identity-check consent allows
it (`analytics`, or your organisation's "fraud prevention" basis), the SDK attests the install and
re-attests every 7 days.

- With your Google Cloud project number (`ClikgateOptions.cloudProjectNumber`, or set it in the
  Clikgate dashboard, which sends it in the config) the SDK uses **standard** requests (warmed-up token
  provider, `requestHash` = Clikgate's nonce). Without it, **classic** requests (`nonce`).
- Identity checks on Android use only the Play Integrity verdicts and app-scoped identifiers (the
  installation id); no persistent hardware ids.

## 10. Testing deep links locally

```sh
# Direct App Link (app installed)
adb shell am start -a android.intent.action.VIEW -d "https://inv.myapp.com/p/dress"
# Deferred deep link: install from a Play internal test track after tapping the link.
# The Install Referrer only works for Play installs.
```

Point `apiBaseUrl` at a local backend (`http://10.0.2.2:8000` from the emulator; allow
cleartext for that host in a debug network security config). Plain `http://` is accepted only in a
debuggable build or to `localhost`; a release build with any other non-https `apiBaseUrl` uses the default.

## 11. Sample app

`android/sample` demonstrates direct and deferred deep links, apply code / referred-by (core),
invite link + WhatsApp share and stats (Engage features), goals, the installation ID, FCM token forwarding and (1.2.0)
consent buttons, an EEA region hint, Firebase forwarding (`firebase-analytics` as a runtime-only
dependency) and `attributionMetadata()`. Build:

```sh
cd android
./gradlew :sample:installDebug -Pclikgate.sdkKey=cg_sdk_... -Pclikgate.apiBaseUrl=http://10.0.2.2:8000 \
  -Pclikgate.linkDomain=inv.myapp.com -Pclikgate.programId=rpg_...
```

It builds without `google-services.json` (the google-services plugin isn't applied). For push, pass
your Firebase app's values as Gradle properties; the sample initialises Firebase from them, and
without them push registration is skipped:

```sh
./gradlew :sample:installDebug ... -Pclikgate.firebaseApiKey=... -Pclikgate.firebaseAppId=1:...:android:... \
  -Pclikgate.firebaseProjectId=... -Pclikgate.firebaseSenderId=...
```

For the recommended backend path (invite link, stats and leaderboards from your server), see
[`samples/backend`](../samples/backend/README.md); the identity token it returns from
`POST /auth/demo-login` can be pasted into the sample's identity token field.

## 12. Removing the SDK

1. Remove the dependency `com.clikgate:clikgate-android` (and
   `com.google.android.play:integrity` if you added it only for Clikgate).
2. Remove `Clikgate.configure(...)` and every `Clikgate.*` / `ClikgateEngage.*` call: `onDeepLink`,
   `handleIntent` / `handleUrl` in your activities, `goal`, `identifyUser`, consent, Firebase forwarding,
   `attributionMetadata`, referral calls.
3. Remove the manifest entries you added for Clikgate: the `autoVerify` App Link intent filters for your
   Clikgate link domains and the custom-scheme intent filter (if it was only for Clikgate), plus the
   backup-rule excludes (`clikgate.prefs.xml`, `clikgate_events.db`) if you merged them into your own
   rules.
4. Remove push-token forwarding (`Clikgate.setPushToken`) and the `Clikgate.isClikgateMessage` check in
   your `FirebaseMessagingService` (uninstall tracking).
5. Update your Play Data safety answers and privacy policy once the release without the SDK ships.
6. In the Clikgate dashboard (Connect › Apps › your app), switch off **SDK enabled** (and remove its FCM
   credentials under **Push credentials**) so
   Clikgate stops uninstall checks and doesn't warn that the SDK is missing.

The SDK's state file (`clikgate.prefs.json`) and event database (`clikgate_events.db`), both in the app's
no-backup folder, are deleted with the app; an update without the SDK leaves them unused there (delete them
on first launch if you want).

## API summary

| API | Notes |
|---|---|
| `Clikgate.configure(context, sdkKey, options)` | once, `Application.onCreate` |
| `Clikgate.handleIntent(activity, intent): Boolean` | `onCreate` + `onNewIntent` |
| `Clikgate.handleUrl(uri / url): Boolean` | URLs from other sources (QR codes) |
| `Clikgate.onDeepLink { }` | single listener, buffered |
| `Clikgate.attribution { }` / `awaitAttribution()` | |
| `Clikgate.goal(key, value?, currency?, reference?, provider?, isFirst?, label?, onResult?)` | `value` is a `BigDecimal`; `provider` a `Provider`; `onResult` gets a `GoalResult` |
| `Clikgate.onBrowserHandoff(listener?)` | 1.4.0; another organisation's shared-domain link opened in Custom Tabs |
| `Clikgate.identifyUser(label?, customerId?, identityToken?)` | customer ID dropped in private mode, label only when allowed; [identify-users](https://clikgate.com/docs/identify-users) |
| `Clikgate.getInstallationId(): String?` (suspend) / `getInstallationId(listener)` | identity Path B; null when tracking is off |
| `Clikgate.getInstallationHeader(): ClikgateInstallationHeader?` (suspend) / `getInstallationHeader(listener)` | 2.1.6; `Clikgate-Installation` header for your own server; null when tracking is off or the app ID isn't known yet |
| `Clikgate.setTrackingEnabled(Boolean)` | |
| `Clikgate.setPushToken(token, PushProvider)` / `isClikgateMessage(data)` | |
| `Clikgate.referrals.applyCode / referredBy` | callbacks + `awaitApplyCode` / `awaitReferredBy` |
| `Clikgate.isFeatureEnabled(key): Boolean` | cached config; `ClikgateFeatures.*` |
| `Clikgate.setConsent(analytics?, attribution?, adUserData?, adPersonalization?)` / `getConsent()` | 1.2.0; `ConsentState`, `ClikgateConsent` |
| `Clikgate.setConsentRegion(region?)` | 1.2.0; `EEA`, `UK` or a country code |
| `Clikgate.enableFirebaseForwarding(FirebaseForwardingOptions)` | 1.2.0; Firebase detected at runtime |
| `Clikgate.attributionMetadata(): Map<String, String>` | 1.2.0; `cg_click_id`, `cg_link_id` |
| `Clikgate.sdkVersion` | |
| *Engage features* (`com.clikgate.engage`, in `clikgate-android`) | callback + same-name `suspend` variants |
| `ClikgateEngage.referrals.createLink(programId?, displayName?)` / `myStats(programId)` | `ReferralLink` / `ReferralStats`. `createLink` without `programId` (2.1.8): the app's default programme, else the organisation's |
| `ClikgateEngage.referrals.myLink(programId)` | 2.1.7+; `ReferralLink`. `myLink`: the code and share links, returned instantly from the device after the first time; use it for share buttons. `myStats`: live counts. |
| `ClikgateEngage.share.link(context, url, message?, app?, shareUrls?, chooserTitle?)` / `referralLink(context, link, message?, app?, chooserTitle?)` | `Boolean` (`app` itself opened); `ShareApp` |
| `ClikgateEngage.share.system(context, text, chooserTitle?)` / `whatsApp(context, text)` | `Unit` / `Boolean` (WhatsApp opened) |
| `ClikgateEngage.leaderboards.top(id, period, segment?, limit)` | `LeaderboardPage` |
| `ClikgateEngage.leaderboards.me(id, period, segment?)` / `aroundMe(id, radius, period, segment?)` | `MyRank` / `LeaderboardPage` |
| `ClikgateEngage.leaderboards.setOptOut(programId, optOut)` / `hostedPageUrl(id, period)` | `Unit` / `String` |
| `ClikgateEngage.codes.redeem(code)` | `Redemption` |
| `ClikgateEngage.clearCache()` / `ClikgateEngage.version` | |

## Existing users (2.1.1)

When you ship your first release with Clikgate, people who already had the app are counted as **existing users, now
tracked**, not as installs, using the phone's own install date (no code needed). If your app can tell from its own
storage that the person used it before (for example a saved signed-in session), pass `ClikgateOptions(existingUser = true)` to `configure`; it only
counts when the phone's date can't be read. Call `identifyUser()` after sign-in **and at every app open when the user
is already signed in**. `attribution.isExistingUser` is true for them (`status` is `organic`), and applying a referral
code from such an installation fails with the existing-user error (code `existing_user`). Guide:
https://clikgate.com/docs/existing-users
