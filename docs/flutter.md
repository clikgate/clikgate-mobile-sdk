# Clikgate Flutter plugin — integration guide

`clikgate_flutter` is the **core** plugin: a thin bridge over the native Clikgate Android and
iOS SDKs for what must happen on the device: deep links (direct and deferred),
install attribution, goals, `identifyUser`, `getInstallationId`, referee-side referral calls (`applyCode`,
`referredBy`), push token / uninstall tracking and feature switches. The core's attribution, goal and
referee-side referral logic runs natively; the Dart API is identical on both platforms. The Engage features
(§5d) are different: they call the Clikgate API from Dart over HTTPS (package `http`), with the
installation context the native SDK hands them. Tests use the fake in §10.

Referral links and stats, leaderboards, promo codes and share helpers are **not** in the core
plugin. Two ways to build those screens:

- **Recommended:** your backend calls the Clikgate control-plane API (referrers, referral stats,
  leaderboards, identity signals, goals from your server) and your app renders what it returns. The app
  only needs `clikgate_flutter`.
- **Apps without a backend:** the Engage features in the same package,
  `package:clikgate_flutter/engage.dart` (§5d). See [engage.md](engage.md) for when to
  use which.

Requirements: Flutter 3.24+ (tested with 3.35.4), Android minSdk 21, iOS 13 (build with Xcode 26 or newer).

## 1. Install

The quickest way is the setup command, in two steps from your Flutter project's folder:

```sh
flutter pub add clikgate_flutter
dart run clikgate_flutter
```

`dart run` only finds packages that are in `pubspec.yaml`, so add the package first. The second command is
the Clikgate setup command (the same program as `npx @clikgate/setup`, without Node.js): it signs you in,
configures app links on Android and iOS and adds the start-up code, showing every change before it writes
anything. The first run downloads the program for your computer once (about 41 MB; up to 55 MB on Linux and Windows), checks its SHA-256
against the checksum in this package, and keeps it in `~/.clikgate/setup/` (Windows:
`%LOCALAPPDATA%\clikgate\setup\`). `dart run clikgate_flutter:doctor` checks the setup and certifies whether live and test links open release and debug builds; it changes nothing unless you pass `--fix` or agree to its fixes.
Flags such as `--dry-run`, `--yes` or `doctor --json` work as with npx
([setup command docs](https://clikgate.com/docs/setup-command)). With fvm: `fvm dart run clikgate_flutter`.
`npx @clikgate/setup` still works if you have Node.js.

By hand: add the dependency and follow the sections below (configure, deep links, Android and iOS setup).

```yaml
dependencies:
  clikgate_flutter: ^2.3.0
```

## 2. Configure

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Clikgate.configure(
    sdkKey: 'cg_sdk_...',
    linkDomains: ['inv.myapp.com'],
    // apiBaseUrl: 'http://10.0.2.2:8000',      // local backend
    // logLevel: ClikgateLogLevel.debug,
    // attestation: ClikgateAttestation.ifAvailable,
    // pasteboardMode: ClikgatePasteboardMode.automatic,   // iOS only, opt-in (default off since 1.2.0)
    // deferredDeepLinkTimeout: const Duration(seconds: 5),
    // automaticPushToken: false,   // default true: push token for uninstall checks without app code (§6)
  );
  runApp(const MyApp());
}
```

## 3. Deep links

```dart
Clikgate.onDeepLink.listen((ClikgateDeepLink link) {
  router.go(link.path ?? '/', extra: link.data);   // link.isDeferred, link.referral, link.matchType
});

final attribution = await Clikgate.getAttribution(); // status: pending | attributed | organic
```

`onDeepLink` is a broadcast stream. Links that arrive before your first listener (e.g. the
deferred link on first launch, or the App Link that cold-started the app) are buffered and
replayed to the first subscriber, so subscribing in your root widget's `initState` is fine.

The plugin forwards App Links / Universal Links and custom-scheme opens to the native SDK
automatically (platform setup below). For URLs from elsewhere (QR codes):
`await Clikgate.handleUrl(url)`.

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
nothing (no error, nothing is sent), and attribution reads `organic`. `await Clikgate.isFeatureEnabled(ClikgateFeatures.appAttribution)` tells you which mode the app is in.
Once the monthly deferred deep link allowance is used, new installs open your home screen: the SDK gets its normal
"no deferred link" result, never an error. Links that open your app for people who already have it are sent with
the click they came from, so one tap is one click.

**Password and country-restricted links.** App Links and Universal Links open your app without
Clikgate's redirect, so the native SDK asks the server first. A password link opens in the system browser (the
password page; `onDeepLink` stays silent). A link blocked for the visitor's country (or by a block rule) arrives
with `link.blockMessage` set and no `path`, `clickId` or `link`: show the text and don't route.

**Shared-domain links of other organisations (1.4.0).** `ciz.to`, `ciz.ng` and
`dev.ciz.to` are shared by many Clikgate customers. When one of their links opens your app but the
server says it isn't yours, the native SDK opens it in an in-app browser (Custom Tabs /
`SFSafariViewController`) and `onDeepLink` stays silent. Observe it with:

```dart
Clikgate.onBrowserHandoff.listen((h) => debugPrint('handed off ${h.host}'));   // h.url, h.host
```

`Clikgate.configure(..., platformDomainBrowserFallback: false)` turns it off. Custom domains and
matched links are unaffected.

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

```dart
// Before: firebase_dynamic_links
final initial = await FirebaseDynamicLinks.instance.getInitialLink();
if (initial != null) router.go(initial.link.path);
FirebaseDynamicLinks.instance.onLink.listen((data) => router.go(data.link.path));

// After: clikgate_flutter (configure once at startup, section 2). One stream for the link that started the app,
// later links and the deferred link after install.
Clikgate.onDeepLink.listen((link) {
  if (link.blockMessage != null) return showNotice(link.blockMessage!);
  router.go(link.path ?? '/', extra: link.data);   // link.isDeferred is true for the first launch after install
});
```

Then remove `firebase_dynamic_links` from `pubspec.yaml`, the `page.link` intent filter (Android) and Associated
Domains entry (iOS), and add your Clikgate link domains (sections 7 and 8). Firebase Analytics, Crashlytics and
Messaging are unaffected. Test with "See it live" in the dashboard (Developers › SDKs › Test your app) and a `cg_sdk_test_…` key.

## 4. Identify your users, opt-out

Optional: you need it for labels and the person timeline, referrals and leaderboards that need a verified user, and
"existing customer" checks. Anonymous users are tracked by click or installation without it. The customer ID is your
own internal user ID (never an email, phone, BVN or NIN), the same on app, website and server. Full guide:
https://clikgate.com/docs/identify-users

**Path A: identity token (the default).** Your server makes the token in one line with the server SDK (Node
`createIdentityToken`, Python `create_identity_token`, PHP `\Clikgate\IdentityToken::create`, Java / .NET
`IdentityTokens.create` / `Create`, Go `CreateIdentityToken`; the secret is `CLIKGATE_IDENTITY_SECRET`, or `CLIKGATE_IDENTITY_SECRETS` for
several apps, on the server only) and returns it in the sign-in response and the "current user" response the app
already calls at open. The app passes the newest token:

```dart
await Clikgate.identifyUser(customerId: user.id, identityToken: me.clikgateIdentityToken); // after sign-in, and at app open
await Clikgate.identifyUser(label: 'Ada (VIP)');   // just the label (the customer ID is kept; Growth and up)
await Clikgate.identifyUser(customerId: null);     // sign-out
await Clikgate.setTrackingEnabled(false);          // opt-out
```

The token is `base64url_nopad(HMAC_SHA256(identity_secret, "<customer_user_id>.<issued_at>")) + "." + issued_at`,
always made on your server, never in the app. It lasts 30 days by default; no forced refresh.

**What `identifyUser` returns.** Nothing about the result: the call stores the customer ID and token on the
device, and the native SDK sends them in the background (queued, retried, and sent after the install is
recorded), so there is no answer to wait for. When a token doesn't verify, debug builds log the reason in one
line (`expired`, `bad_signature`, `secret_rotated`, `no_secret_set`, `not_yet_valid`); the customer ID is kept,
unverified. To check a token, use **Test a token** on the identity page (**Developers › SDKs** › your app › **Set up identity**), or Path B.

| Platform | `identifyUser` returns |
|---|---|
| Android | `Unit` (fire and forget) |
| iOS | `Void` (fire and forget) |
| Flutter | `Future<void>`: completes once the native SDK has the call, not when Clikgate answered |
| React Native | `Promise<void>`: same as Flutter |

**Path B: installation ID (no secret, no token).** The app sends this installation's ID with the sign-in request
(and at every signed-in app open); your server calls the server SDK's
`identifyUser({appId, installationId, customerId, label?})`:

```dart
final String? installationId = await Clikgate.getInstallationId();
await api.signIn(email, password, clikgateInstallationId: installationId);
```

`getInstallationId()` returns the random UUID the native SDK created at first launch and sends with every call (not
personal data; allowed in private mode). Right after `configure` it waits for the first launch's config answer (a few
seconds at most; offline it answers at once). A reinstall gets a new ID. It returns `null` when tracking is off
(`setTrackingEnabled(false)`, consent denied or not given yet where it's required, or deep-link-only mode): your
server then skips `identifyUser`.

**Installation header (2.1.6).** Instead of sending the installation ID in your own field, send the
`Clikgate-Installation` header with the sign-in request and with signed-in requests to your own server. Its value is
`<app ID>:<installation ID>`: the Clikgate app ID from the SDK's config and the installation ID above, so your server
knows which app (and platform) is calling without mapping platforms to Clikgate app IDs; the server SDK reads it.
Send it only to your own backend, over HTTPS, never to third parties (analytics, ad or other SDK endpoints).

```dart
// dio: add the header to requests to your own API only
dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
  final h = await Clikgate.getInstallationHeader();
  if (h != null) options.headers[h.name] = h.value;
  handler.next(options);
}));
```

`getInstallationHeader()` is `null` in exactly the cases where `getInstallationId()` is (tracking off, consent denied or not given yet where it's
required, deep-link-only mode), and also when the app ID isn't known yet (an offline first launch before any config
was received). Right after `configure` it waits a few seconds at most for the first config, never on the main
thread; offline it uses the config cached by an earlier launch. It never throws: `null` before `configure` and when the plugin is missing. Leave the header out when it's
`null`.

Fraud signals (`is_emulator`, `is_rooted`, the Play install-referrer times) are collected by the
native SDKs on `/install` (native 1.1.0+); there is nothing to call or configure from Dart. See
[android.md §8](android.md#8-privacy-and-opt-out) and [ios.md §9](ios.md#9-privacy).

## 4a. Track your end goal

```dart
final result = await Clikgate.goal('account_opened',
    value: 2000000, currency: 'NGN', reference: 'APP-55231', isFirst: true);
// result.status: GoalStatus.counted, .waiting, .received or .refused (section 4b)
await Clikgate.goal('order_paid', value: '1500.50', currency: 'USD', reference: 'ORD-1001');
```

**Never put customer data in goal calls; use the business's reference only.** No names, emails,
phone numbers, account numbers or user ids in the key or the reference: `reference` is your own id
for the event (application number, order id, transaction reference).

- **Key:** snake_case, 2–40 characters (`^[a-z][a-z0-9_]*$`), one of the goals defined in the
  Clikgate dashboard (Grow › Goals). A name with no goal behind it, or an archived goal, is stored
  for 30 days but not counted (`GoalStatus.received`, reason `not_counted_yet` / `goal_archived`);
  with **Allow unknown goal names** switched off, live calls are refused (`unknown_goal` / `goal_archived`).
- **Value** (optional): normal units, never kobo or cents (₦2,000,000 is `2000000`), ≥ 0, at most
  15 significant digits; an `int`, a `double` or a numeric `String` (pass a string for exact amounts: it reaches the native SDK as a decimal string, never a double; doubles Dart prints with an exponent are rejected). Whether a value is allowed or required, and how many decimal
  places the currency allows, is checked by the server (rejected goals are dropped and logged).
- **Currency** (optional): ISO 4217; omitted = the goal's default currency.
- **Reference:** 1–128 characters. Omit it and the SDK generates a UUID, which only protects
  against double sends from the app: your backend can't refer to it later (reversals, refunds), so
  pass your own when you have one. A second goal with the same key and reference is ignored.
- **isFirst** (optional): your statement that this is the customer's first such event (for
  "click to first purchase"). Clikgate never checks it against an identity.
- **label** (optional): sets the person's label, like `identifyUser(label:)` (Growth and up; dropped in private
  mode unless your organisation allows labels there).
- Delivery: queued, batched and retried natively (the offline queue), attributed to the latest Clikgate link
  that opened the app, else the install. `goal()` is the only method for what happens in your app. Consent: while
  consent is required and `attribution` is unknown, goals wait on the device (up to 7 days); on deny
  they're dropped.
- **Private mode** (an organisation setting for banks, insurers, lenders and health): `goal()`
  works as usual, while the customer ID of `identifyUser()` is not sent (labels only when your organisation allows labels in private mode) (one warning
  in debug builds). Send outcomes and values through `goal()`.
- Goals completed on your server (a loan disbursed days later) should be sent by your backend
  (`POST /v1/goals/events`) with the click id from `attributionMetadata()`, saved with your own
  application when the user starts it.

## 4b. Payment goals

One method, `goal()`, sends every goal. Whether a goal is a **Standard goal** or a **Payment goal** is set in the
dashboard (Grow › Goals), never in the call. For a Payment goal, pass the payment provider and the
reference your checkout returned:

```dart
// In your checkout success callback (Paystack, Flutterwave, Monnify, Stripe, ...):
final result = await Clikgate.goal('purchase',
    reference: transaction.reference, provider: ClikgateProvider.paystack);
// result.status == GoalStatus.waiting, result.reason == 'waiting_for_confirmation'
```

- `Clikgate.goal(key, {value, currency, reference, provider, isFirst, label})` → `Future<GoalResult>`: `provider` is a payment provider: `ClikgateProvider.paystack`, `ClikgateProvider.mtnMomo`, … (`ClikgateProvider.values`), or `ClikgateProvider.fromString('newpay')` for a provider added after this SDK release
  (the server checks it and refuses unknown ones with `unknown_provider`).
- **A Payment goal waits for its confirmation.** The app can't make a payment count. Clikgate counts it only
  when a trusted source confirms the same reference: your server right after its own verification (the server
  SDKs' `goal()` or payment helpers), a gateway webhook, or the WordPress plugin / Shopify app. The amount and
  currency come from that confirmation: a `value` sent from the app is ignored (`valueIgnored: true`). Without
  `provider` or `reference` the goal is refused with `payment_goal_needs_confirmation`.
- **The result:** `status` is `GoalStatus.counted`, `GoalStatus.waiting`, `GoalStatus.received` (stored, not
  counted: the name isn't ticked as a goal in the dashboard yet, `not_counted_yet`, or the goal is archived,
  `goal_archived`; a success, never retried) or `GoalStatus.refused`; `reason` is null when counted, else a code such as
  `waiting_for_confirmation`, `pending_click`, `unattributed`, `outside_window`, `already_counted`,
  `payment_goal_needs_confirmation`, `unknown_goal`, `unknown_provider` or `invalid_argument` (bad input, checked on the
  device); `goalKind` is `GoalKind.standard` / `GoalKind.payment` when Clikgate said; `valueIgnored` says a value was dropped. `goal()`
  never throws: errors come back as refused results. The result arrives once Clikgate has answered: while the
  device is offline the goal stays queued (and the result pending), so don't block your UI on it.
- With a test SDK key (`cg_sdk_test_...`) the native SDK logs one line when a goal is waiting for its
  payment confirmation ("purchase is a Payment goal: waiting for confirmation") and when a value was
  ignored.
- Queued, retried and consent-buffered like every goal, idempotent by key and reference, unchanged in private
  mode. It works on every plan (basic app attribution is included).

## 5. Referrals (referee side)

```dart
const programId = 'rpg_...';

try {
  final referral = await Clikgate.referrals.applyCode(programId: programId, code: 'ADA42');
  if (referral.isAlreadyReferred) showMessage('You were already invited by someone else');
} on ClikgateException catch (e) {
  switch (e.code) {
    case 'code_not_found': ...
    case 'already_referred': ...
    case 'window_expired': ...
    case 'self_referral': ...
  }
}

final info = await Clikgate.referrals.referredBy();   // info.referred, info.referral
```

**Already invited by someone else.** A new user is credited in one referral programme only: the first
whose link or code they used. A later link or code from another programme is recorded with status
`already_referred` (final: it never qualifies), and `applyCode` returns that referral as a success, not an error.
`referredBy`, the deferred deep link and the attribution carry it too, with `winningReferralId` (the referral that
got the credit) when the server names it. Check `isAlreadyReferred` and show "You were already invited by someone
else" instead of a thank-you. The `already_referred` *error* is different: a code typed twice in the same programme.

`ClikgateException` has `code` (backend code or `not_configured`, `network_error`, `opted_out`,
`invalid_argument`, `timeout`, `install_pending`, `unsupported_platform`, `feature_disabled`, and
`existing_user`, thrown as its subclass `ExistingUserException`),
`message`, `status` (HTTP), `param`, `feature` (for `feature_disabled`) and `offlineTouchId`
(Engage `codes.redeem`).

The user's own link and stats (referrer side) come from your backend, or from the
Engage features (§5d).

## 5a. Feature switches

```dart
if (await Clikgate.isFeatureEnabled(ClikgateFeatures.leaderboards)) { /* show the tab */ }
```

Read from the native SDK's cached config. Calls of a switched-off feature (core
`referrals.*`, and every Engage call) throw `ClikgateException(code: 'feature_disabled',
feature: ...)` without a network call (also when the server answers with its
`feature_disabled` no-op body). Before the first config: `referrals`, `leaderboards`,
`offline_codes`, `app_attribution` and `deep_linking` on, the rest off.

## 5d. Engage features (`package:clikgate_flutter/engage.dart`, apps without a backend)

Nothing extra to install: the Engage features are in `clikgate_flutter` (since 2.1.0; they were the earlier
`clikgate_engage` 2.0.0 package). Today's `clikgate_engage` package, from 3.0.0, is something else: the add-on
for in-app messages (§5f). Import the Engage features with
`import 'package:clikgate_flutter/engage.dart';`. Apps that never import it don't ship it
(tree-shaking).

Unlike the core, Engage runs in Dart: it calls the Clikgate API (`/v1/sdk/*`) itself over HTTPS with
package `http`, using the core plugin's request context (installation ID, SDK key, environment, base URL,
identity token), which it gets from the native SDK through the core's internal `Clikgate.getRequestContext()`.
It keeps no attribution state. Only the share helpers and the saved referral links use the plugin's own
native side (channel `com.clikgate/engage`; no `share_plus` / `url_launcher`, so apps keep any version of
them). In widget tests the fake (§10) answers both the HTTP calls and the channel.

```dart
final engage = ClikgateEngage();

// Referrer side (needs Clikgate.identifyUser)
final link = await engage.referrals.createLink(programId: programId, displayName: 'Ada');   // code, url, shortUrl
final byDefault = await engage.referrals.createLink();   // the default referral programme, no ID needed
final stats = await engage.referrals.myStats(programId: programId);    // clicks, installs, signups, inProgress, qualified, ...
final mine = await engage.referrals.myLink(programId: programId);      // code, url, shortUrl from the device
await engage.share.referralLink(link, message: 'Join me on MyApp:');   // share menu; each app gets its own version
final opened = await engage.share.link('https://inv.myapp.com/summer', app: ShareApp.whatsapp);   // false = menu used
await engage.share.system(text: 'Join me on MyApp: ${link.url}');      // plain text, nothing recorded

// Leaderboards (build your own UI)
const board = 'lb_...';
final page = await engage.leaderboards.top(board, period: LeaderboardPeriod.current, limit: 50);
// page.name, page.metric, page.period (key, status, startsAt, endsAt), page.entries (rank, display, score, pending, isMe)
final w42 = await engage.leaderboards.top(board, period: const LeaderboardPeriod.key('2026-W42'));
final me = await engage.leaderboards.me(board);          // rank (null = not ranked), score, pending, gapToNext, bestRank, periodEndsAt, optedOut
final around = await engage.leaderboards.aroundMe(board, radius: 5);   // name/metric null
await engage.leaderboards.setOptOut(programId: programId, optOut: true);
final embedUrl = await engage.leaderboards.hostedPageUrl(board);       // signed hosted-page URL for a web view

// Promo / offline codes typed in the app
try {
  final r = await engage.codes.redeem('LAGOS50');   // r.offlineTouchId, r.code.kind ('link' | 'referral'), r.referral
} on ClikgateException catch (e) {
  // code_not_found, code_expired, code_disabled, redemption_limit_reached, rate_limited,
  // invalid_argument (not 3-30 chars), feature_disabled, referral errors (e.offlineTouchId set)
}
```

`createLink()` without a `programId` uses the app's default referral programme (the organisation's when the app
has none of its own), so you can ship invites with no programme ID in the app. Its link is saved on the phone apart
from links of programmes named by ID. `myStats` and `myLink` still take a `programId` (the stats read names one
programme). Link errors to handle: `ClikgateEngageErrors.noDestination` (the organisation has no website or app
yet, so the link has nowhere to send people), `ClikgateEngageErrors.planFeatureUnavailable` (the plan doesn't
include referrals; `e.feature` is `referrals`) and `program_not_found` (no default programme).

Rules:

- Every network call checks `Clikgate.isFeatureEnabled` first: `feature_disabled` without a
  network call.
- `createLink`, `myStats`, `me`, `aroundMe`, `setOptOut` and `hostedPageUrl` act for the user:
  `not_identified` (no network call) until `Clikgate.identifyUser` was called. Programs with
  `require_identity_token` answer `identity_required` from the server until a valid token was
  passed to `identifyUser`. `top` and `codes.redeem` don't need a user.
- `myLink`: the code and share links, returned instantly from the device (no network, no waiting); use it
  for share buttons. `identifyUser` brings the signed-in customer's referral links with its answer and they
  are saved on the device, so even the first `myLink` usually answers at once; if that identify is still on
  its way, `myLink` waits for it rather than sending a request of its own. Only a link that still isn't on the
  device is read from the server (the link alone, without counts). Saved links are refreshed in the
  background at most once a minute, and belong to the signed-in customer (cleared on sign-out or when
  another customer signs in). `myStats`: live counts. With an identity token stored, `myStats` (and a `myLink`
  read) is sent at once, without waiting for the first install or identify.
- Reads (`myStats`, `top`, `me`, `aroundMe`) are cached in memory for 60 s per installation and
  user; writes (`createLink`, `setOptOut`, `redeem`) and `engage.clearCache()` drop the cache.
  Nothing is persisted. `hostedPageUrl` is never cached (short-lived token).
- At most one retry, for network errors only (no retry on HTTP errors such as 429/5xx).
- Leaderboard errors: `leaderboard_not_found`, `referrer_not_found`, `period_not_found`,
  `invalid_segment`, `identity_invalid`; `hosted_page_unavailable` when the server returns no
  `embed_url`. Share: `share_unavailable` when not even the share sheet can be shown.
- Ranks are live server-side; poll while the screen is visible and call `clearCache()` before
  an explicit refresh (the example refreshes every 15 s).

`share.link(url, {message, app, shareUrls})` / `share.referralLink(link, {message, app})`:
each app Clikgate knows gets its own version of the link (a short ending so Clikgate knows where you shared it), other apps get the plain link, and the share is recorded as a share count (the app and the link; no personal data, never a click). They use the native SDK's Engage share menu (the plugin's
`com.clikgate/engage` channel, over `com.clikgate.engage` on Android and `ClikgateEngage` on iOS; everything else stays Dart),
so the behaviour is the [Android](android.md) and [iOS](ios.md) one. With CocoaPods nothing extra is
needed (the plugin's pod carries the native iOS SDK); the monorepo example substitutes the native SDK from `../../../android` (see Native SDK dependency below).

Share helper setup:

- **iOS:** listing `whatsapp` in `LSApplicationQueriesSchemes` (`ios/Runner/Info.plist`) is
  recommended (the native SDKs and docs use it), but the helper doesn't depend on it: the
  plugin opens the URL with `UIApplication.open` (no `canOpenURL`), and a failed open
  falls back to the share sheet (`UIActivityViewController`).
- **Android:** nothing required. `whatsapp://send?text=` is opened with an `ACTION_VIEW` intent,
  which needs no `<queries>` entry; if no app handles it, the share sheet (`ACTION_SEND`
  chooser) is used. Unlike the native Android Engage `whatsApp`, the helper opens the
  `whatsapp://` link rather than targeting WhatsApp Business by package name.

## 5e. Consent, Firebase forwarding and sales metadata (1.2.0)

The native SDKs implement the behaviour; the plugin only
passes the calls through.

```dart
// Call from your consent banner. Omitted purposes stay unchanged; all are unknown until set.
await Clikgate.setConsent(
  analytics: ConsentState.granted,       // usage measurement, Firebase forwarding
  attribution: ConsentState.granted,     // link installs and conversions to their source
  adUserData: ConsentState.denied,       // send user data to ad platforms
  adPersonalization: ConsentState.denied,
);
await Clikgate.setConsentRegion('DE');  // optional hint (EEA, UK or ISO country); else the IP country
final c = await Clikgate.getConsent();   // c.required: true / false / null (unknown yet)
```

- Where consent is required (the app's Clikgate consent mode; EEA, UK and Switzerland by
  default) and `attribution` is `unknown`, the SDK sends nothing identifying: goals are buffered
  on the device (up to 7 days or 1,000 goals), Clikgate links still open the right screen
  (delivered locally), and everything is sent once `attribution` is granted. `denied` drops the
  buffer. Consent travels with every request.
- `setConsent` / `setConsentRegion` may be called before `configure` (put them first when you
  already know the answer).
- `Clikgate.enableFirebaseForwarding(...)` (call on every launch): `clikgate_attribution` once per
  install, user properties `cg_first_source` / `cg_first_campaign`, and
  the Firebase app instance id for server-side GA4. Needs `firebase_analytics` in the app (detected
  natively, no dependency of this plugin), GA4 forwarding enabled for the app in Clikgate, and
  `analytics` consent.
- `Clikgate.attributionMetadata()` → `{cg_click_id, cg_link_id}` for Paystack `metadata` /
  Flutterwave `meta`; empty when nothing is attributed or consent doesn't allow it.
- `Clikgate.enableGoogleOnDeviceMeasurement()` (iOS only, no-op on Android): with Google's
  `GoogleAdsOnDeviceConversion` pod in the app, the on-device measurement info goes with the first
  install. Call it before `configure`.
- Google click ids (`gclid`, `gbraid`, `wbraid`) in Clikgate links and the Android install
  referrer are picked up natively; nothing to do in Dart. LinkedIn `li_fat_id`, Snap `ScCid` and X `twclid` in the same links
  and referrer reach Clikgate unchanged, inside the launch / resolved URL. On iOS the Apple Ads token is requested
  when the install is sent (after consent when it is required) and never kept on the device.

## 5f. In-app messages (Clikgate Engage)

Messages your marketing team creates in Clikgate and your app draws itself, with Flutter widgets, in your app's own
font, colours and light or dark mode: banners, cards, carousels and story circles in named places inside your
screens, and bottom sheets, dialogs, full-screen messages and stories over them. No web view and no downloaded code: a message is data, and it
appears only once its layout and every image are on the phone and checked.

**A package of its own.** In-app messages come in the add-on **Clikgate Engage**, `clikgate_engage`, which you add
next to `clikgate_flutter`. The Clikgate SDK is the same with or without it. (The Engage features of §5d are part
of `clikgate_flutter` and have nothing to do with this package.)

```yaml
dependencies:
  clikgate_flutter: ^2.3.0
  clikgate_engage: ^3.2.0   # in-app messages
```

Clikgate Engage has its own versions, and each release works with a range of Clikgate SDK versions: 3.2.0 with
`clikgate_flutter` 2.1.8 and later, below 3.0.0. pub keeps your app inside that range. If an override puts another
version in the app, Clikgate Engage doesn't start and writes one line to the log, for example `Clikgate Engage 3.2.0
needs Clikgate SDK 2.1.8 or later; this app has 2.1.6. In-app messages are off.` Your app runs as if the add-on
weren't there: nothing crashes, and every `ClikgateMessages` call does nothing. The dashboard shows which of your
apps have Clikgate Engage, in which version, and whether their Clikgate SDK is new enough.

**One small check per app launch until you publish.** Until your organisation publishes its first message
(separately for Test and Live keys), the add-on makes one small check per app launch (with the app in front, never
after `setEnabled(false)`, only with a signing key for the build's mode): when Clikgate says your organisation has
messages, they start at once, without waiting for the Clikgate SDK's cached configuration. Otherwise it starts no
isolate, writes no file and draws nothing. While it waits
it asks the Clikgate SDK one question (whether a message is published, answered from what the SDK already holds)
and, each time the app comes to the front, asks it up to five times in the first 25 seconds which link opened the
app, in case it is the dashboard's pairing QR code (step 7). Those looks are reads of what the SDK holds in memory:
no network call, no file, nothing drawn. Deep links,
attribution, goals and referrals are never affected by it.

**Only messages your organisation signed.** Before a message can be published, your organisation's own signing
service signs it with a key only your organisation holds. The app shows a message only when that signature checks
out against the public keys built into the app (step 1 below). Clikgate holds no key the app trusts, so nothing its
servers or the network send can add a message or change one. Without your keys in the app, in-app messages stay
off.

### One-time setup

1. **Signing keys, theme and languages**, once, after `Clikgate.configure`:

   ```dart
   import 'package:clikgate_engage/clikgate_engage.dart';

   ClikgateMessages.configure(
     signingKeys: const ['cgpk_live_…', 'cgpk_backup_…', 'cgpk_test_…'],
     theme: const ClikgateMessageTheme(
       light: ClikgateMessageColors(
         primary: Color(0xFF0A7D4F),
         surface: Color(0xFFFFFFFF),
         text: Color(0xFF1B1B1F),
       ),
       // Your darkTheme's colours: this app has a darkTheme and follows the phone (themeMode: ThemeMode.system)
       dark: ClikgateMessageColors(surface: Color(0xFF1C1C1E), text: Color(0xFFF2F2F2)),
       appearance: ClikgateAppearance.system,
       cornerRadius: 12,
       fontFamily: 'Inter',
       fontWeights: [400, 600, 700],
     ),
     languages: AppLocalizations.supportedLocales,
     language: const Locale('en', 'NG'),
     checkInterval: const Duration(minutes: 3),
   );
   ```

   - **Signing keys.** Your organisation's public keys, as your signing setup printed them. They are public: they
     can sit in your code or build config, and one list serves every build. A build with a live SDK key takes only
     messages signed with the live or the backup key; a build with a test SDK key takes only messages signed with
     the test key. Never put a secret key (`cgsk_…`) in an app: the add-on refuses it. Give each key exactly as it
     is shown, with nothing before or after it. When your organisation changes a key, add the new public key in a
     new app version and keep the old one for as long as messages signed with it are live (the app trusts up to 8
     keys).
   - **Theme.** "Match my app" messages take every colour and corner from it, and every message uses your font.
     The add-on brings no Material library into your app, so it doesn't read your `ThemeData` itself: fill the
     colours in from your colour scheme (primary, secondary, surface, text, accent, on-primary, muted). Colours you
     leave out keep a neutral default. Name your font family as your app uses it; with no name, the add-on takes
     the one font family your app registered in `pubspec.yaml` (icon fonts aside), else the phone's own font. List
     the weights your font really includes: only those are drawn, and a message that asks for another weight gets
     the nearest one. The font and its weights are reported to Clikgate, so the editor offers only weights your app
     has. If the font isn't a Google font, upload its file once in the dashboard so previews use it (it is never
     sent to phones). Call `ClikgateMessages.setTheme(theme)` when your theme changes while the app runs.
   - **Light, dark or both.** For the same reason the add-on doesn't know whether your app has a dark mode. With
     the default, `appearance: ClikgateAppearance.system`, messages follow the phone's light or dark setting,
     drawn with your `dark` colours on a phone set to dark. That fits an app that has a `darkTheme` and follows the
     phone (`MaterialApp(themeMode: ThemeMode.system)`), as in the example. An app that is always light passes
     `appearance: ClikgateAppearance.light`, and one that is always dark `ClikgateAppearance.dark`: otherwise its
     messages turn dark on a phone set to dark while the app around them stays light. An app that lets the person
     choose maps its own `themeMode` (`ThemeMode.light` to `ClikgateAppearance.light`, `ThemeMode.dark` to
     `ClikgateAppearance.dark`, `ThemeMode.system` to `ClikgateAppearance.system`) and calls `setTheme` again when
     the choice changes.
   - **Languages.** Messages follow your app's language, not the phone's. Give the same list of locales you give
     `MaterialApp.supportedLocales`, and the locale your app is in. When your app switches language itself, tell
     the add-on, and messages on screen are drawn again in the new language (or close when they have no version in
     it and no fallback):

     ```dart
     ClikgateMessages.setLanguage(const Locale('yo'));
     ```

     The version shown is the first that exists of: the exact code (`en-NG`), the base language (`en`), the
     message's own fallback, your organisation's default language. Nigerian Pidgin (`pcm`) never falls back to
     English unless the message says so. A heading, a text or a badge can use one of your app's own
     translation keys (`wallet.fund_now`): give the add-on a way to look a key up in your app's language, and the
     typed text is used when it has none. A button always shows the words written for it in the dashboard.
     Right-to-left languages mirror the message.

     ```dart
     ClikgateMessages.setTranslations((key) => myStrings.lookup(key));   // null when there is no text for the key
     ```

2. **The host widget and the navigator observer.** Both go on your app, once:

   ```dart
   MaterialApp(
     navigatorObservers: [ClikgateMessages.observer],
     builder: (context, child) => ClikgateMessagesHost(child: child!),
     home: const HomePage(),
   );
   ```

   `ClikgateMessagesHost` is where bottom sheets, dialogs and full-screen messages are drawn, over your app and
   never as a page of your navigator. Without it no pop-up message can show. The observer is **required**: a
   pop-up message isn't a page of your navigator, so without the observer the phone's Back (and Android's
   predictive back gesture) goes to your page under the message instead of closing it, and with one page the app
   may close. It also names your screens from your routes (step 4). With a router, give the observer to the
   router's own list of observers (for example `GoRouter(observers: [ClikgateMessages.observer])`).

3. **Places.** Put a named place wherever a banner, a card or a carousel may appear. An empty place takes no space
   at all; give it the width the message should have, and leave its height to it:

   ```dart
   Column(children: [
     const ClikgatePlace('home_top'),
     // your screen
   ]);
   ```

   Places are listed in the dashboard the first time the app reports them, with the screen each was first seen on.
   Keys are lowercase letters, digits and `_`, starting with a letter (at most 60 characters).

4. **Screens.** Pop-up messages can show on a screen, or after some seconds on it, and never on quiet screens. A
   page pushed with a name (`RouteSettings.name`, or your router's route names) is named by the observer. A page
   without a name, a tab or a screen your router draws without a route of its own, you name yourself when it
   appears:

   ```dart
   ClikgateMessages.setScreen('wallet');
   ```

   A name you give belongs to the page on top when you give it, so coming back to that page needs no new call.
   Names are your own words for your screens, at most 100 characters; what follows a `?` or `#` in a route's name
   is left out. Once your app names its screens, no pop-up message covers a page without a name (a payment
   library's page, for example).

5. **Pages of your app.** A button can open a page of your app by its path, such as `/wallet/fund?amount=5000`.
   The add-on hands the path and the values that go with it to your handler, usually the same router call you use
   for `Clikgate.onDeepLink` (§3).
   Return `false` when your app has no such page: the button's fallback opens instead (if your team gave it one).
   Without a handler, every such button opens its fallback:

   ```dart
   ClikgateMessages.onOpenPath((path, data) {
     router.go(path, extra: data);   // data: what a Clikgate link hands your app besides the path
     return true;
   });
   ```

   Optionally list the paths your app opens, for the editor's path picker:
   `ClikgateMessages.registerPaths(['/wallet/fund', '/product/:id', '/help/*'])`. A `:name` or `{name}` segment
   stands for any one segment, and a last `*` for the rest of the path. Once you list any paths, a button whose path
   matches none of them opens its fallback instead (this version of your app doesn't have that page); list none and
   every path goes to your handler.

   A link on your app's own scheme (`myapp://offers/summer?c=1`) goes to the same handler, as the path it names
   (`/offers/summer?c=1`), and is never handed to the system, where another app that claims the same scheme could
   take it. A button can also open your app's link in its web form, an `https` web page or another message.
   Nothing more to set up for those. (The referral share sheet takes one line: see below.)

6. **Custom actions** (optional). An action your app runs when a button names its key:

   ```dart
   ClikgateMessages.registerAction('open_kyc', (values) => kycFlow.start(values));
   ```

   The keys you register are listed in the editor (lowercase letters, digits and `_`, starting with a letter). A
   message whose button names a key your app hasn't registered isn't shown. The handler runs just after the tap,
   with the values the message gives; what it throws reaches your app's own error handlers, the tap is reported as
   failed in the dashboard, and the message stays.

   **Referral invite buttons** (only if your app uses Clikgate referrals). A button can open the share sheet with
   the person's own referral link, in the programme the button names or in your app's default programme. It uses
   the referral features of the Clikgate SDK (§5d), so it is a library of its own and one line:

   ```dart
   import 'package:clikgate_engage/referral_invite.dart';

   ClikgateMessages.onReferralInvite(shareReferralLink);
   ```

   An app without referrals leaves the line out and doesn't carry those features because of in-app messages. A
   message with a referral invite button isn't shown in an app without the line; it is shown as soon as the line
   is there. The person must be known to the SDK (`Clikgate.identifyUser`); when there is no link to share, the
   tap is reported as failed and the message stays. You can give a handler of your own instead of
   `shareReferralLink`: it gets the programme's ID (or null) and answers true when the sheet was shown.

   **Question and Reveal blocks** (only if your team uses them). A message can ask the person a short question
   (single or multiple choice, a rating with stars or faces, a short answer, up to three questions with Next and
   Skip) or hide a reward behind a cover they tap to reveal (with an animation, confetti, and a code they can
   copy). The blocks are drawn by an add-on of their own, so an app that doesn't use them doesn't carry them. Turn
   them on with one import and one line, before `ClikgateMessages.configure` or right after it, in the same
   start-up code:

   ```dart
   import 'package:clikgate_engage/blocks.dart';

   ClikgateMessages.useBlocks(questionAndRevealBlocks);
   ```

   From then on every manifest request says that the app draws the two blocks, and only then does Clikgate send
   it messages that hold one; without the line such a message is never sent to the app (and one that arrives
   anyway is refused with `block_not_drawn`). Called later (after an `await`, or from a screen), the app asks for
   its messages twice at every launch: once without the blocks and once with them. Answers stay on the phone until the person taps the final Submit:
   then one `inapp_question_answered` event per question goes out through the add-on's event queue, with the
   options chosen, the rating, the words typed (trimmed) or `skipped`. A question that was answered isn't asked
   again on this phone, and a reward that was revealed opens revealed. A Reveal sends `inapp_reveal` once, and a
   copied code `inapp_code_copied` once a showing. In a story the part's time stands still while a question is
   answered. When the phone asks for less motion, a reveal is one short fade. An error in a block closes the
   message; it never reaches your app.

7. **A preview phone.** Your marketing team previews drafts on a phone paired with the dashboard, in a test build
   or in the app from the store, also before anything is published. Two ways to pair one:

   - **The QR code.** The dashboard's QR code is a Clikgate link: scanned on the phone, it opens your app like any
     of your links. The add-on then asks on the phone, "Pair this phone to preview drafts?", with your app's name,
     and pairs only when the person taps "Pair" ("Not now" pairs nothing, and that link isn't asked about again).
     Your app needs no code for this, only the deep link setup of §3 (the app passes Clikgate links to the Clikgate
     SDK) and the host widget of step 2, where the question is shown.
   - **A code.** Your app takes the code the dashboard shows on a screen of its own and hands it over. If your
     app scans the QR code itself, hand over the text it read (the pairing link, `https://…/_pair/<code>`): `pair`
     takes the code out of it. The add-on then asks on the phone the same question, over your app, and sends the
     code only when the person taps "Pair" (so call it with the host widget on the screen).

     ```dart
     final taken = await ClikgateMessages.pair(code);   // true when the person tapped "Pair" and Clikgate took the code
     ```

   A code works once and for ten minutes. After either, whoever made the code confirms the phone in the dashboard,
   and only then is a preview sent to it. The phone shows nothing after the answer (no "done" or "failed" line):
   the dashboard shows whether the phone arrived. A phone can be paired only in an app that was given its signing
   keys and hasn't switched messages off with `setEnabled(false)`.

   The phone makes a preview ID of its own for the pairing, and a preview is signed for that ID only, so no other
   phone shows it. A preview looks just as the message will and counts for nothing: no view, no tap, no limit. The
   phone stays a preview phone for 90 days after it was last used. To end it at once:

   ```dart
   await ClikgateMessages.unpair();   // previews leave the screen; the dashboard lists the phone no more
   ```

   The phone is unpaired at once, also when the call to Clikgate doesn't get through. To preview again, pair it
   again.

8. **Check my setup**, in a build with your test SDK key, after your app is on screen (the host widget and the
   observer are looked for in it):

   ```dart
   final steps = await ClikgateMessages.checkSetup();
   final failed = [for (final step in steps) if (!step.passed) step.name];   // for example [navigator_observer]
   ```

   Once the add-on is awake, the result also goes to Clikgate and is shown in the dashboard. In the app from the
   store (a live SDK key) it checks nothing, sends nothing and answers an empty list. The steps:

   | Step | Passes when |
   |---|---|
   | `sdk_version` | the Clikgate SDK in the app is a version Clikgate Engage works with |
   | `theme` | you gave the theme your colours |
   | `overlay_host` | `ClikgateMessagesHost` is in your app |
   | `navigator_observer` | `ClikgateMessages.observer` is given to your navigator |
   | `places` | a `ClikgatePlace` has been on screen |
   | `screens` | a screen has been named |
   | `paths` | you gave `onOpenPath` a handler, and every button of the messages on this phone that opens a page of your app can open it: the path is one you listed, or the button has a fallback |
   | `custom_actions` | every custom action those buttons run is registered |
   | `signing_keys` | a signing key for this build's mode is built in (a test key in a test build) |
   | `languages` | you gave your app's languages |
   | `language_switch` | messages are in the language your app is in now (after a switch, you called `setLanguage`); listed when the host widget has a `Localizations` above it, as it has in `MaterialApp.builder` |
   | `referral_invite` | listed only when a message on this phone has a referral invite button: you added `ClikgateMessages.onReferralInvite(shareReferralLink)`. When it fails, the phone's log names the line |

   Before your organisation has published a Test message (or while the add-on is switched off) it is still asleep:
   the steps are then `sdk_version`, `activated` (false), `overlay_host` and `navigator_observer`, and nothing is
   sent. The dashboard compares the IDs of
   the keys the app has with the keys your signing service signs with.

### Your app's own variables

Names are shared with Clikgate; values stay on this device and are never sent to Clikgate. A message can greet a
person by name or show a balance your app knows, written `{{first_name}}` or, with a fallback for that one use,
`{{first_name|there}}`. Tell the add-on which names your app can fill and what each one holds (the dashboard lists
them for the editor), then give the values when a message asks:

```dart
ClikgateMessages.setLocalVariables([
  ClikgateLocalVariable('first_name', description: 'Customer first name'),
  ClikgateLocalVariable('balance', description: 'Wallet balance, like ₦12,400'),
]);

ClikgateMessages.onMessageValues((needed) async => {
  'first_name': session.user?.firstName,
  'balance': formatNaira(await wallet.currentBalance()),
});
```

(`Engage` and `LocalVariable` are the same as `ClikgateMessages` and `ClikgateLocalVariable`, under the short names
some examples use.)

- **Only names and descriptions are sent**, with your app version, to Clikgate and in what the app reports about
  itself, and again only when they change. A name is a letter followed by up to 39 letters, digits or `_`; others
  are left out. The debug log says `Local variables: names reported, values never sent`.
- **Values are asked for just before a message or a story part is drawn**, only for the names it uses and that you
  listed, matched by name. Your function may be `async`; an answer that takes longer than 300 ms, isn't text, or
  throws leaves the fallbacks, and the message still shows on time. Values are plain text, at most 60 characters
  (fewer when your Clikgate settings say so), go into the words of that one drawing only, and are never stored,
  logged or sent. A name without a value takes that use's fallback, then the one the message gives for the name.
- **Clikgate's own values** (`{{campaign_name}}`, `{{reward_amount}}` and the others) are written the same way and
  filled by Clikgate's values for this person. A message with one of them missing and no fallback is not shown.
- **Preview on my phone** always covers these values in its pictures, in texts and in button labels alike. They
  never leave the phone.

### Stories

A story is a short run of full-screen parts (up to 10) that people tap through. In a place, the stories made for it
show as a row of up to 8 circles with their labels, sliding sideways when they don't all fit: a ring in your theme's
primary colour for a story not seen yet, a grey one once it was opened (a new version of it is new again). Unseen
stories come first, then by priority. Screen readers call each one "Story: Offers, not seen" (or "seen"). A place
shows its circles only once every picture of every part is on the phone and checked; a place with stories shows
the circles alone, and with no story to show it takes no space. Showing circles is not a view. A story with a
trigger opens over the screen by itself instead, and follows the same limits and quiet screens as other pop-ups; a
story the person opens from its circle counts against no limit.

Each part shows for its own time (3 to 15 seconds, 5 when not set) with a bar per part at the top, your app's
name, the story's label and a close button. Tap the right side for the next part, the left side for the one before
(mirrored for a language written from the right), hold to pause, pull down to close, swipe sideways for the next
or previous story; after the last part, the next story not seen yet opens. When the phone is set to remove
animations, or a screen reader is on, parts wait to be moved on and next and back buttons show. Back closes a
story; `setEnabled(false)` and a quiet screen (for a story a trigger opened) close it too. The dashboard sees
`inapp_view` once per story opened, `inapp_story_part_view` and `inapp_tap` with the part's ID,
`inapp_story_close` with the part it was closed on, and `inapp_story_complete` when it was watched to its end; a
story sends no dismissal. Nothing to set up beyond a place (and the host widget of step 2, where a story is drawn).

**Tablets.** A message can be meant for phones or for tablets only: a tablet is a device whose whole screen is at
least 600 logical pixels on its shorter side (a split window on a tablet is still a tablet). On a wide window,
messages keep to a readable column (dialogs 480, bottom sheets 640, full-screen messages, stories, banners and
cards 600), centred. A full-screen message with a colour of its own fills the window with it; without one, your
app stays dimmed around it.

### When messages show

Inline messages show whenever their place is on screen and a message is eligible (one per place; a place your
organisation sets to rotate shows several as a carousel). Pop-up messages show when the app opens, on a screen,
after some seconds on a screen, after a goal is reached, or after the app was opened from a Clikgate link. Your
organisation sets the limits (by default one message a day and three a week per person, and one pop-up per
session) and the quiet screens. No pop-up appears while the keyboard is up or the app is in the background.

- **A message's own limit only narrows.** A message can be given a lower day or week limit than your
  organisation's. A higher one is not used: the organisation's limit is the ceiling.
- **The most the app accepts** is 50 messages a day, 200 a week and 5 pop-ups in a session, whatever it is sent.
- **The built-in quiet words** (login, pin, otp, password, payment) always apply, and the quiet screens and
  words your organisation lists are added to them. Only settings your organisation's own signer signed can
  turn the built-in words off (see "Signed settings and ended messages" below).

### Signed settings and ended messages

- **Ending a message is signed too.** When your team ends or archives a message, your signer signs a
  withdrawal notice for it, and the app takes the notice in before it looks at any message. From then on the
  app refuses every version of that message up to the one that was ended, in every variant, also when the
  message is offered again later without the notice: this is kept with the versions the app remembers, for
  good. A version published after that shows as usual. A notice counts only when one of the keys built into
  the app signed it, for the app's mode; any other is ignored. Pausing a message makes no notice, so a pause
  can be undone.
- **Signed settings.** Your organisation's limits, its quiet screens and words and its list of allowed web
  domains can be signed by your signer like a message. The app then uses the signed settings whole, and
  nothing unsigned can replace or widen them:

  | The app | Limits | Built-in quiet words | Quiet screens and words | Web domains |
  |---|---|---|---|---|
  | holds signed settings that are valid now | the signed ones | on, unless the signed settings turn them off | the signed ones | the signed list |
  | held signed settings before, and none is valid now (they ended, or their key was revoked) | 1 a day, 3 a week, 1 pop-up a session | on | the unsigned ones, added | the unsigned list, and only hosts the last signed list also had |
  | never received signed settings | the unsigned ones, at most 50 a day, 200 a week and 5 a session | on | the unsigned ones, added | the unsigned list |

  Signed settings always carry an end, and Clikgate asks your signer for new ones before it comes. The app
  keeps the signed settings it took in last beside what it remembers about signatures (`clearCache()` leaves
  both), checks them again at every launch and with every answer from Clikgate, and never goes back to an
  older version of them. Once an app has taken in signed settings it never trusts unsigned limits again, so
  keep your signer reachable: if signed settings run out and no new ones arrive, messages keep showing at the
  lowest limits until they do.

### How changes reach the phone

How messages reach the phone without an app restart: while the app is in front, the add-on asks Clikgate a tiny
"has anything changed?" question (its answer is about 300 bytes) every `checkInterval`, and fetches your messages only when
the answer changed, after a random wait of up to 30 seconds. It also asks once when the app opens (the messages
come at once then too), once when the app comes back to the front after the interval, and when another call of
the add-on succeeds after one that couldn't reach Clikgate. A publish, edit or pause reaches an open app within about 4 minutes with the default interval.

- `checkInterval`: 60 seconds to 15 minutes, 3 minutes when left out. A value outside is clamped, with one line in
  the debug log. Clikgate may lengthen it for every phone, to one check an hour at the most; it is never shorter than what you set. "Check my setup"
  shows the interval each app uses.
- A check is skipped when the add-on talked to Clikgate within the interval anyway (sending events, for example).
- Never in the background: the timers stop when the app leaves the front.
- At most 60 checks an hour, whatever happens. A failed check shows nothing and changes nothing on screen: the
  messages the phone holds keep working, and it tries again after 1, 2, 4, 8, then every 15 minutes.
- Data Saver, Low Data Mode and 2G slow the check to every 10 minutes on Android and iOS. This Flutter package
  doesn't read those settings (it would take more native code than its size allows), so in Flutter they don't
  slow it. Nor does it hear when the network comes back: after a failure, the next try is its retry wait, a
  return to the front, or another call of the add-on that succeeds.
- The add-on keeps its HTTPS connection open for up to 16 minutes, so a check reuses it where Clikgate's server
  keeps it open too; otherwise a check opens a new connection, which costs a few KB more.
- Schedules follow Clikgate's time when the phone's date is more than a minute off. The time a message was signed
  for, and everything the add-on stores, always follow the phone's own date.
- A place on screen updates where it is (a withdrawn message fades out, at once with animations off). A pop-up the
  person has open is never changed under them: the new version shows from the next display. A message that is
  withdrawn or whose key is revoked still closes.
- A preview phone keeps a live connection to Clikgate only while the dashboard's "Preview on my phone" or "Show
  now" panel is open, so previews arrive at once; other phones never do.

### When nothing shows

Turn on the debug log first. It works in a debug build with your test SDK key; in a release build it stays off and
costs nothing:

```dart
ClikgateMessages.isDebugLogEnabled = true;
```

It explains, in your IDE's debug console and in DevTools' logging view (under `ClikgateEngage`), why each message
did or didn't show, with internal ids and reason codes only. Then look for:

- **Nothing published yet in this mode.** A build with a test SDK key gets Test messages only, and one with a live
  key Live messages only. Until a message is published in the key's mode, the add-on stays asleep ("Check my setup"
  says `activated: failed`).
- **No signing keys, or none for this mode.** With no key, or a key given with something before or after it, the
  add-on stays off; a test build needs your test key. The `signing_keys` step says so, and a message that fails
  its signature check is reported in the dashboard as a skipped render (`signature_invalid`).
- **An off switch.** `ClikgateMessages.setEnabled(false)` is remembered across launches until you set it to
  `true`. Your organisation's "Pause all", or Clikgate stopping messages, takes them down on every phone within one
  check. After the app closed twice while a message was being drawn, messages are off on that phone for a day; after
  repeated errors, until the next launch.
- **A quiet screen.** No pop-up shows on a screen whose name holds `login`, `pin`, `otp`, `password` or `payment`
  (or a quiet word your organisation added), on a screen your organisation listed as quiet, or on a page without
  a name while your app names its others.
- **An image still downloading.** A message appears only once every image it needs is on the phone and checked.
  The first time, that takes a moment; `ClikgateMessages.clearCache()` deletes the stored images and messages so
  you can try the first download again (while the add-on sleeps it does nothing). It never forgets a revoked key,
  the newest version seen of a message (an ended message stays ended) or your organisation's signed settings. With a test SDK key it also forgets suspected crashes; with a live key they
  are kept, so the crash protection stays on.
- **No host widget or observer.** Without `ClikgateMessagesHost` no pop-up can show; without the observer Back
  doesn't close one. "Check my setup" names both.
- **A limit.** A person who already saw a message as often as it allows doesn't see it again. On a paired preview
  phone your team can reset the limits from the dashboard.

### What is sent to Clikgate, and what isn't

- **What the app reports about itself**, a few seconds after something in it changes, and only when it differs from
  what was sent last: the add-on's version, the Clikgate SDK's and the oldest one the add-on works with; your theme
  (font family, its weights, colours, corner radius, light or dark); the names of places with the screen each was
  seen on, of screens, of custom actions and of paths; your app's languages and the one it is in; your app's
  version; the names and descriptions of your app's own variables (never their values); and the IDs of the signing
  keys built into it (an ID names a public key; it is not a key). In a test build, "Check my setup" adds its steps.
- **What happened to each message:** its id and version, the event (view, tap, dismissal, slide view, a story's
  part reached, where a story was closed, a story watched to its end, skipped render), the button or the tapped
  block and the kind of action, a story's part, a reason code, the language code it was shown in, and how long and
  how much of it was on screen.
- **Preview on my phone** sends a picture of the previewed message with whether it fits, the phone's model, its
  screen width, light or dark, text size, whether it is a phone or a tablet and which way it is held, and for a
  story the checks of each part.
- **Pairing a preview phone** sends the code (or the click of the pairing QR code), the phone's own preview ID and
  the phone's model name (for the dashboard to show which phone asks); unpairing sends the preview ID.
- **Every in-app call carries** the SDK key, the SDK's version and the installation ID, and never the customer ID
  or identity token you give `Clikgate.identifyUser`. Messages are chosen without knowing who the person is.
- **Never sent:** what is on your screens, the words of a message, the values filled into it (Clikgate's or your
  app's own), addresses a button opens, or anything that identifies the person. Names of screens, places, actions and paths are your app's own
  words; keep personal data out of them.
- **On the phone:** images in the app's cache folder; the add-on's own state (limits, events waiting, a pairing) in
  a folder of the app's that the system never empties and Android never backs up.

### Accessibility

- Screen readers read a message in the layout's order: headings as headings, images by their description in the
  language shown, and buttons by their names. A banner or card that opens with a tap anywhere on it offers that tap
  on one button, named by its heading (or its picture's description, which is then not read a second time), and
  its other parts are still read one by one. A countdown says its label and the time left.
- Focus moves into a pop-up message when it appears and back where it was when it closes. The app under a pop-up is
  not read out while the pop-up is up.
- "Match my app" text grows with the phone's text size as your app's text does. Custom designs keep their fixed
  design; their text grows up to your organisation's cap (1.15× to 1.3×). A message taller than its room scrolls
  inside it.
- A button takes touches in an area of at least 44 by 44 logical pixels, however small its design draws it. Its
  drawn box and the layout don't change for it. The close button of a pop-up is 44 by 44. A keyboard (or a switch
  working as one) reaches a message's buttons, and Enter or Space taps them.
- Story circles are buttons of 76 by 101 or more, read as "Story: {label}, not seen" or "seen"; their labels grow
  with the phone's text size up to your organisation's cap. A story's close, next and back buttons are 48 by 48,
  named, and reached by a keyboard too. With animations off or a screen reader on, a story's parts never move on by
  themselves and next and back buttons show.
- The add-on's own question (before a phone is paired) and its note on a preview phone grow with the phone's text
  size up to twice their size, and the question scrolls when it is taller than the screen.
- Nothing moves by itself when animations are switched off or a screen reader is on, or while keyboard, switch or
  screen reader focus is on a carousel's slide: carousels stand still. A carousel's indicator is light on a dark
  screen. With
  animations switched off, pop-up messages appear and leave without motion. A carousel tells a screen reader which
  slide it is on.

## 6. Push token, uninstall tracking and pushes Clikgate sends

1. Turn on uninstall tracking in the dashboard (Settings › Features) and add the app's push credentials
   (Connect › Apps › your app › Push credentials: APNs key `.p8` for iOS, Firebase service account JSON for Android).
2. iOS: add the Push Notifications capability (the `aps-environment` entitlement; `npx @clikgate/setup` adds it).
   No AppDelegate code: the plugin is an application delegate and passes the APNs token to the SDK itself.
3. Android: nothing, when `firebase_messaging` (Firebase Messaging) is in the app.

Users don't have to allow notifications. With `automaticPushToken` (default `true`), while uninstall tracking (or
Clikgate-sent push, below) is on, tracking isn't opted out, the SDK version isn't blocked and consent allows it, the SDK gets a push token on
every launch: on iOS it calls `registerForRemoteNotifications()` and the plugin receives the token through
Flutter's official app-delegate callback (no swizzling; `firebase_messaging` gets the same callback, so both keep
working); on Android it fetches the FCM token when Firebase Messaging is in the app. It never asks for notification
permission and never shows anything.

A token you pass with `setPushToken` always wins. On iOS, once Dart has passed a token the plugin stops passing on
the APNs token (so an FCM token and the APNs token don't take turns).

```dart
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  if (Clikgate.isClikgateMessage(message.data)) return;   // pure Dart: works in this isolate
  // your handling
}

// after Firebase.initializeApp():
FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
FirebaseMessaging.onMessage.listen((m) {
  if (Clikgate.isClikgateMessage(m.data)) return;
  // your handling
});
// Optional: send the FCM token yourself (it wins over the automatic one).
// await Clikgate.setPushToken(await FirebaseMessaging.instance.getToken(), provider: PushProvider.fcm);
// FirebaseMessaging.instance.onTokenRefresh.listen((t) => Clikgate.setPushToken(t, provider: PushProvider.fcm));
```

Clikgate's silent uninstall checks (`{"cg": "uc"}`) must never produce a notification.

**Side effect.** Registering early also hands the push token to any other push tool in your app, which may count
the device as registered. Users still see no notifications without permission. To control push registration
timing yourself, pass `automaticPushToken: false` to `configure` and call `setPushToken` (FCM token, or the hex
APNs token with `provider: PushProvider.apns`) when you choose.

### Pushes Clikgate sends for your flows

When the app has **Send flow push messages** on (Connect › Apps › your app › Push credentials), a flow's push step
is sent by Clikgate. The SDK sends the push token only while that switch or uninstall tracking is on; with both off
it sends no token. Asking for notification permission stays with your app: the SDK never asks. With the token the
native SDK sends the notification permission and your app's own push opt-out; Clikgate never sends a flow push to a
device that has notifications off or is opted out.

```dart
await Clikgate.setPushOptOut(true);   // the person turned marketing push off in your app's settings

// Opens: pass every push the person opens; Clikgate's own are reported, the rest ignored.
FirebaseMessaging.onMessageOpenedApp.listen((m) => Clikgate.handlePushOpened(m.data));
final initial = await FirebaseMessaging.instance.getInitialMessage();   // after Clikgate.configure
if (initial != null) await Clikgate.handlePushOpened(initial.data);
```

On Android, taps on pushes the system showed while the app was in the background are reported without this (the
plugin hands the launch intent to the SDK); passing the same push to `handlePushOpened` as well is fine, each push is
reported once. `handlePushOpened` and `setPushOptOut` never throw, so a bare listener is safe; an open passed before
`configure` is reported right after it. Nothing to add on iOS for these calls, with CocoaPods or Swift Package
Manager. For images on iOS, add a Notification Service Extension with the `ClikgateNotificationService` product of
the Clikgate Swift package, also in apps that use CocoaPods (see the iOS guide, section 8). Clikgate's flow pushes carry `cg.t == "fp"`
(APNs) or `cg_t == "fp"` (FCM data); `isClikgateMessage` stays false for them: they are meant to be shown.

## 7. Android setup

1. **Intent filters** on your `MainActivity` (keep `launchMode="singleTop"` from the Flutter
   template, so warm-start links arrive through `onNewIntent`):

   ```xml
   <activity android:name=".MainActivity" android:launchMode="singleTop" ...>
       <!-- Let Clikgate handle links instead of Flutter's built-in deep-link router -->
       <meta-data android:name="flutter_deeplinking_enabled" android:value="false" />

       <intent-filter android:autoVerify="true">
           <action android:name="android.intent.action.VIEW" />
           <category android:name="android.intent.category.DEFAULT" />
           <category android:name="android.intent.category.BROWSABLE" />
           <data android:scheme="https" />
           <data android:host="inv.myapp.com" />
       </intent-filter>
       <intent-filter>
           <action android:name="android.intent.action.VIEW" />
           <category android:name="android.intent.category.DEFAULT" />
           <category android:name="android.intent.category.BROWSABLE" />
           <data android:scheme="myapp" />
       </intent-filter>
   </activity>
   ```

   **Several link domains**: when your Clikgate domain group has aliases (e.g. `ybr.ng` and
   `go.yourbrand.com`, the same links on both), list **every** domain in `linkDomains`, add one
   `<data android:host="..." />` per domain to the `autoVerify` filter and one `applinks:<domain>`
   per domain to the iOS Associated Domains ([iOS setup](flutter_ios_setup.md)). Clikgate serves `apple-app-site-association` and `assetlinks.json` on every active domain of the group, but the OS opens your app only for the domains the app itself declares. The SDK also adds the domains the server lists in `/v1/sdk/config` (`link_domains`, cached with the config, compared case-insensitively) and logs a warning naming each server domain missing from `linkDomains`: add it to `linkDomains` and to the intent filter / Associated Domains.

   To keep the domain out of the manifest, use a placeholder
   (`android:host="${clikgateLinkDomain}"` + `manifestPlaceholders["clikgateLinkDomain"] = "inv.myapp.com"`
   in `app/build.gradle.kts`), as the example app does.

2. **Intent forwarding is automatic.** The plugin is `ActivityAware`: it hands the launch intent
   to the SDK when the activity attaches (kept until `Clikgate.configure` runs in Dart) and
   every `onNewIntent`. You don't need to override anything in `MainActivity`. If you also call
   `Clikgate.handleIntent` natively, each intent is still processed once.

3. **App Link verification**: Clikgate serves `assetlinks.json` for your link domain from the
   app's package name and signing-certificate SHA-256 fingerprints (add the Play App Signing
   key). Check with `adb shell pm get-app-links <applicationId>`.

4. **minSdk** 21 (the SDK) — `firebase_messaging` needs at least 23 (24 for newer releases).

5. **Backup**: if your app declares `android:fullBackupContent` / `android:dataExtractionRules`,
   `npx @clikgate/setup` adds Clikgate's excludes and `tools:replace`; by hand, see
   [android.md §8](android.md#8-privacy-and-opt-out).

6. **Cleartext for a local backend**: `apiBaseUrl: 'http://10.0.2.2:8000'` needs a debug
   network security config allowing cleartext to `10.0.2.2`. Clikgate Engage (`clikgate_engage`) calls plain
   `http` only on the phone itself (`localhost`, `127.0.0.1` or `[::1]`), so for in-app messages run
   `adb reverse tcp:8000 tcp:8000` and use `http://localhost:8000` (with cleartext allowed to `localhost`).

### Native SDK dependency

The plugin's Android side depends on `com.clikgate:clikgate-android` (same version as the
plugin), resolved from Maven Central. Nothing to configure for published versions.

Developing against an unpublished SDK:

- **This monorepo**: `flutter/example/android/settings.gradle.kts` includes `../../../android`
  as a Gradle composite build and substitutes the module with the `:clikgate` project, so the
  example always builds the native SDK from source. Pass `-Pclikgate.useLocalSdk=false` to use
  the published artifact.
- **Another app**: either add the same block to your `android/settings.gradle.kts`

  ```kotlin
  includeBuild("/path/to/clikgate_mobile_sdk/android") {
      dependencySubstitution {
          substitute(module("com.clikgate:clikgate-android")).using(project(":clikgate"))
      }
  }
  ```

  (your app must use AGP 8.9.1 / Kotlin 2.1.0 like the SDK build, since Gradle can't mix AGP
  versions in one build), or publish locally (`cd android && ./gradlew :clikgate:publishToMavenLocal`)
  and set `clikgate.useMavenLocal=true` in your app's `android/gradle.properties`.

## 8. iOS setup

Associated Domains (Universal Links), the Push Notifications capability, the
`UISceneDelegate` forwarding for scene-based apps, pasteboard modes and APNs tokens are
covered in [flutter_ios_setup.md](flutter_ios_setup.md).

## 9. Example app (two variants)

`flutter/example` is the primary demo. It builds in two variants, chosen at build
time with `--dart-define=CLIKGATE_VARIANT=backend|engage` (default `backend`). The value is a
compile-time constant, so the unused implementation is tree-shaken; one entrypoint
(`lib/main.dart`) and one Android / iOS project serve both.

Same in both variants (core `clikgate_flutter` only): product deep link screen (`/products/…`,
direct and deferred), referral welcome screen, apply-code screen, referred-by banner on the home
screen, `firebase_messaging` token registration (optional, below).

| | `backend` (recommended path) | `engage` (no backend) |
|---|---|---|
| Sign-in | Demo login on [`samples/backend`](../samples/backend/README.md) → session + identity token → `Clikgate.identifyUser(customerId: id, identityToken:)` | `Clikgate.identifyUser(customerId: id)` (no token: the program must not require one) |
| Invite link, share, stats | `GET /me/referral-link`, `/me/referral-stats` (the backend calls `/v1/referral-programs/{id}/referrers`) | `engage.referrals.createLink` / `myStats`, `engage.share.system` / `whatsApp` |
| Weekly leaderboard (live ranks, "my rank", around me) | `GET /leaderboards/{id}`, `/me`, `/around-me` (backend calls `/v1/leaderboards/{id}/entries`, `/referrers/{id}`, `/entries/around/{id}`) | `engage.leaderboards.top` / `me` / `aroundMe`, plus the "hide me" switch (`setOptOut`) |
| Promo codes | not in the app (a backend redeems with `POST /v1/codes/redeem`) | `engage.codes.redeem` screen |
| "Buy something" | `POST /orders` → the `purchase` goal from the server (`POST /v1/goals/events`, credited to the signed-in customer ID; the sample backend also accepts an `installation_id` from `getInstallationId()`) | `Clikgate.goal('purchase', …)` from the app |

The screens are shared: they use a small `ReferralFeatures` interface
(`lib/src/variants/features.dart`) with `BackendFeatures` (package `http`) and `EngageFeatures`
(the Engage features). The leaderboard screen polls every 15 s while visible and clears client
caches first (Engage keeps reads for 60 s).

```sh
# Backend variant: start samples/backend first (see its README), then
cd flutter/example
flutter run \
  --dart-define=CLIKGATE_VARIANT=backend \
  --dart-define=SAMPLE_BACKEND_URL=http://10.0.2.2:8080 \
  --dart-define=CLIKGATE_SDK_KEY=cg_sdk_... \
  --dart-define=CLIKGATE_API_BASE_URL=http://10.0.2.2:8000 \
  --dart-define=CLIKGATE_LINK_DOMAIN=inv.myapp.com \
  --dart-define=CLIKGATE_PROGRAM_ID=rpg_... \
  --dart-define=CLIKGATE_LEADERBOARD_ID=lb_... \
  -Pclikgate.linkDomain=inv.myapp.com

# Engage variant (no backend): same, with
#   --dart-define=CLIKGATE_VARIANT=engage   (SAMPLE_BACKEND_URL not needed)
# optional push: --dart-define=FIREBASE_API_KEY=... FIREBASE_APP_ID=... FIREBASE_MESSAGING_SENDER_ID=... FIREBASE_PROJECT_ID=...
```

`SAMPLE_BACKEND_URL` defaults to `http://10.0.2.2:8080` (the host from the Android emulator); use
`http://localhost:8080` on the iOS simulator. In the backend variant `CLIKGATE_PROGRAM_ID` is used
only by the apply-code screen; the invite link and stats use the backend's program.

Push is optional in both variants: without the `FIREBASE_*` defines Firebase is not initialised,
push setup is skipped (the home screen says so) and no `google-services.json` /
`GoogleService-Info.plist` is needed.

Widget tests cover both variants (`flutter test`): `test/backend_variant_test.dart` against a
fake of the sample backend's HTTP API, `test/engage_variant_test.dart` with a fake core and
mocked `/v1/sdk/*` responses, `test/core_screens_test.dart` for the shared core screens.

Integration tests against a sandbox backend (skipped unless `CLIKGATE_API_BASE_URL` is set):

```sh
flutter test integration_test --dart-define=CLIKGATE_API_BASE_URL=http://10.0.2.2:8000 \
  --dart-define=CLIKGATE_SDK_KEY=cg_sdk_... --dart-define=CLIKGATE_PROGRAM_ID=rpg_...
```

## 10. Testing your app

Without a device, every plugin call fails with `ClikgateException(unsupported_platform)`. In widget and unit
tests, install the fake from `package:clikgate_flutter/testing.dart` instead: one call answers the core plugin
and the Engage features, records every call, and removes itself when the test ends.

```dart
import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:clikgate_flutter/testing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ClikgateFake clikgate;
  setUp(() => clikgate = ClikgateFake.install());

  testWidgets('sign-in identifies the user; checkout sends a Payment goal', (tester) async {
    await tester.pumpWidget(const MyApp());
    await tester.tap(find.text('Sign in'));
    await tester.pumpAndSettle();
    expect(clikgate.identifyCalls.single.customerId, 'user_42');

    await tester.tap(find.text('Pay with Paystack'));
    await tester.pumpAndSettle();
    final goal = clikgate.goals.last;
    expect(goal.provider, ClikgateProvider.paystack);
    expect(goal.result.status, GoalStatus.waiting); // Payment goals wait for their confirmation
  });

  testWidgets('a typed referral code that does not exist', (tester) async {
    clikgate.applyCodeError = 'code_not_found'; // applyCode throws ClikgateException('code_not_found')
    // ...
  });

  testWidgets('a deep link opens the product screen', (tester) async {
    await tester.pumpWidget(const MyApp());
    clikgate.pushDeepLink('https://yourapp.dev.ciz.to/products/42');
    await tester.pumpAndSettle();
    expect(find.text('Product 42'), findsOneWidget);
  });
}
```

`testing.dart` is for tests only: import it from `test/`, never from `lib/`. It uses `flutter_test`, which the
plugin depends on only for this library; your app's code never imports it, so nothing of it is in your builds.
`pumpAndSettle` is enough: Clikgate calls (Engage's HTTP calls included) need no `tester.runAsync`.
Cancel `onDeepLink` / `onBrowserHandoff` subscriptions wherever suits your code (in a widget's `dispose`, in the
test body, before or after `clikgate.uninstall()`, or in `tearDown`) and await the cancel if you like. When the fake
removes itself, subscriptions still open get their done event and never see a later test's links.

What the fake answers (change any of it on the fake, at any time):

| Call | Default | Change it with |
|---|---|---|
| `configure` | succeeds | `clikgate.configureArguments` has what was passed |
| `getInstallationId` / `getInstallationHeader` | `3f2b8c1e-…` (a UUID) / `Clikgate-Installation: app_01JD8X…:3f2b8c1e-…` | `installationId`, `appId`; `installationId = null` or `setTrackingEnabled(false)` gives `null` |
| `identifyUser` | recorded in `identifyCalls`; the identity is kept like the native SDK keeps it (`customerId`, `identityToken`) | `ClikgateFake.install(customerId: …, identityToken: …)` starts signed in |
| `goal` | `counted`; Payment goals (with a `provider`) `waiting` (`waiting_for_confirmation`) | `goalStatus`, `paymentGoalStatus`, or `onGoal: (g) => GoalResult(...)` |
| `isFeatureEnabled` | `referrals`, `leaderboards`, `offline_codes`, `app_attribution` on, the rest off | `features['referrals'] = false` |
| `referrals.applyCode` / `referredBy` | succeeds (referrer `Ada`) / not referred | `applyCodeError = 'already_referred'` (`existing_user` throws `ExistingUserException`), `referredBy = Referral(...)` |
| `getAttribution` | `organic` | `attribution = ClikgateAttribution(...)` |
| `onDeepLink` / `onBrowserHandoff` | nothing | `pushDeepLink(url, isDeferred: …, data: …)`, `pushBrowserHandoff(url)`; `handleUrl` on `linkDomain` pushes one too |
| Engage `referrals.createLink` / `myStats` | a link with code `ADA-7Q2ZPX` at `https://yourapp.dev.ciz.to/r/ADA-7Q2ZPX` | `referralCode`, `linkDomain`, `createLinkError` |
| Engage `codes.redeem`, `leaderboards.*` | a redemption; a three-entry board with you at rank 2 | `redeemError`, or `onEngageRequest: (request) => http.Response(...)` for any request |
| Engage `share.*` | recorded in `shares`; the asked-for app "opens" | `shareAppInstalled = false` falls back to the share menu |

Recorded: `calls` (every channel call, with `callsTo('setPushToken')`), `goals`, `identifyCalls`, `appliedCodes`,
`shares`, `engageRequests` (method, path, headers and JSON body of each Engage request), `pushToken`.

As on a device, Engage calls that act for a user throw `ClikgateException(not_identified)` until the app has called
`identifyUser` (or the fake was installed with `customerId:`). The fake replaces the plugin's channels
(`com.clikgate/sdk`, `com.clikgate/engage`, `com.clikgate/deep_links`) and the HTTP client Engage creates by itself;
an `httpClient` you pass to `ClikgateEngage(...)` yourself still wins. The channel messages are the plugin's
internal protocol and can change in any release, so mock through the fake rather than by hand. Full example:
[`flutter/test/testing_sample_app_test.dart`](../flutter/test/testing_sample_app_test.dart); the example app's
[`test/clikgate_fake_test.dart`](../flutter/example/test/clikgate_fake_test.dart) uses it with the example's screens.

## Existing users (2.1.1)

When you ship your first release with Clikgate, people who already had the app are counted as **existing users, now
tracked**, not as installs, using the phone's own install date (no code needed). If your app can tell from its own
storage that the person used it before (for example a saved signed-in session), pass `Clikgate.configure(existingUser: true)` to `configure`; it only
counts when the phone's date can't be read. Call `identifyUser()` after sign-in **and at every app open when the user
is already signed in**. `attribution.isExistingUser` is true for them (`status` is `organic`), and applying a referral
code from such an installation fails with the existing-user error (code `existing_user`). Guide:
https://clikgate.com/docs/existing-users
