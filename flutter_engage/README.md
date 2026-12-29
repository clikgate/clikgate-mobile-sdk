# clikgate_engage

**Clikgate Engage for Flutter:** in-app messages your marketing team creates in [Clikgate](https://clikgate.com),
drawn in your app with Flutter widgets, in your app's own font and colours. Banners, cards and carousels appear in
places you name; bottom sheets, dialogs and full-screen messages appear over the screen in front.

It is an add-on to [`clikgate_flutter`](../flutter), which it needs and never changes. An app that doesn't use
in-app messages doesn't add it, and pays nothing for it.

| | Android | iOS |
|---|---|---|
| Minimum | API 21 | iOS 13 |
| Clikgate SDK | `clikgate_flutter` 2.1.8 and later, below 3.0.0 | the same |
| Permissions it adds | none | none |

## Install

```yaml
dependencies:
  clikgate_flutter: ^2.3.0
  clikgate_engage: ^3.2.0
```

Versions of this package start at 3.0.0. `clikgate_engage` 2.0.0 was an earlier package (referral links,
leaderboards, promo codes and share helpers); those are part of `clikgate_flutter` since 2.1.0
(`import 'package:clikgate_flutter/engage.dart'`).

pub keeps your app on a Clikgate SDK version this release works with. If an override puts another one in the app,
Engage doesn't start and writes one line to the log (`Clikgate Engage 3.2.0 needs Clikgate SDK 2.1.8 or later; this
app has …`). It never crashes the app.

## Set up

Once, in this order. Each step is one call or one widget;
[the Flutter guide](https://github.com/clikgate/clikgate-mobile-sdk/blob/main/docs/flutter.md#5f-in-app-messages-clikgate-engage)
has each of them in more depth.

**1. Add the package**, next to the Clikgate SDK (see [Install](#install)).

**2. Your signing keys, theme and languages**, after `Clikgate.configure`:

```dart
import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:flutter/material.dart';

await Clikgate.configure(sdkKey: 'cg_sdk_...');

ClikgateMessages.configure(
  // Your organisation's public signing keys, as your signing setup printed them. They are not secret.
  signingKeys: const ['cgpk_live_...', 'cgpk_backup_...', 'cgpk_test_...'],
  // The colours, corners and font "Match my app" messages are drawn with
  theme: const ClikgateMessageTheme(
    light: ClikgateMessageColors(primary: Color(0xFF0A7D4F), surface: Color(0xFFFFFFFF), text: Color(0xFF1B1B1F)),
    // Your darkTheme's colours. This example app has a darkTheme and follows the phone
    // (MaterialApp(themeMode: ThemeMode.system)), so messages do too
    dark: ClikgateMessageColors(surface: Color(0xFF1C1C1E), text: Color(0xFFF2F2F2)),
    appearance: ClikgateAppearance.system,
    cornerRadius: 12,
    fontFamily: 'Inter',
  ),
  // The languages your app has and the one it is in: the same list you give MaterialApp
  languages: AppLocalizations.supportedLocales,
  language: const Locale('en', 'NG'),
  // How often to ask Clikgate whether anything changed, while the app is in front (60 s to 15 min; default 3 min)
  checkInterval: const Duration(minutes: 3),
);

// When your app switches language itself
ClikgateMessages.setLanguage(const Locale('yo'));
```

**Light, dark or both.** The add-on can't read your Material theme (it brings no Material library into your
app), so it doesn't know whether your app has a dark mode. With the default, `appearance:
ClikgateAppearance.system`, messages follow the phone's light or dark setting. That is right only for an app that
has a `darkTheme` and follows the phone too, like the example above. An app that is always light passes
`appearance: ClikgateAppearance.light` (one that is always dark, `ClikgateAppearance.dark`); otherwise its messages
turn dark on a phone set to dark while the app around them stays light. An app that lets the person choose maps
its own `themeMode`, and gives the theme again with `ClikgateMessages.setTheme` when the choice changes:

```dart
ClikgateAppearance appearanceOf(ThemeMode mode) => switch (mode) {
      ThemeMode.light => ClikgateAppearance.light,
      ThemeMode.dark => ClikgateAppearance.dark,
      ThemeMode.system => ClikgateAppearance.system,
    };
```

**3. The host widget and the navigator observer**, on your app:

```dart
MaterialApp(
  // Required: Back closes a pop-up message instead of leaving the page under it, and screens are named
  // from your routes
  navigatorObservers: [ClikgateMessages.observer],
  // Pop-up messages are drawn here, over your app, and never as a page of your navigator
  builder: (context, child) => ClikgateMessagesHost(child: child!),
  home: const HomePage(),
);
```

With a router, give the observer to the router's `observers` (for `go_router`: `GoRouter(observers: [...])`).

**4. Places**, where a banner, a card or a carousel made for that place appears, or the circles of the stories
made for it (up to 8, sliding sideways; a tap opens the story full screen). Empty, a place takes no space at all:

```dart
const ClikgatePlace('home_top')
```

**5. Screens.** A page pushed with a name (`RouteSettings.name`, or your router's route names) is named by the
observer. Name any other screen yourself when it appears:

```dart
ClikgateMessages.setScreen('wallet');
```

**6. Pages of your app.** A button can open a page of your app by its path (`/wallet/fund?amount=5000`). Your
handler gets the path and the values that go with it; hand them to your router, usually with the same call you use
for `Clikgate.onDeepLink`. Return `false` when your app has no such page, and the button's fallback opens instead.
A link on your app's own scheme (`myapp://offers/summer`) comes to the same handler as the path it names
(`/offers/summer`) and is never handed to the system:

```dart
ClikgateMessages.onOpenPath((path, data) {
  router.go(path, extra: data);
  return true;
});

// Optional: the paths your app opens, offered in the editor's path picker. Once you list any, a button whose
// page matches none of them opens its fallback instead
ClikgateMessages.registerPaths(['/wallet/fund', '/product/:id', '/help/*']);
```

**7. Custom actions** (optional), that a button can run by their key:

```dart
ClikgateMessages.registerAction('open_kyc', (values) => kycFlow.start(values));
```

**Referral invite buttons** (only if your app uses Clikgate referrals). A button can open the share sheet with
the person's own referral link. That uses the Clikgate SDK's referral features, so it is a library of its own and
one line, and an app without referrals doesn't carry those features because of in-app messages:

```dart
import 'package:clikgate_engage/referral_invite.dart';

ClikgateMessages.onReferralInvite(shareReferralLink);
```

Without the line, a message with such a button isn't shown in your app, and "Check my setup" names the line.

**Question and Reveal blocks** (only if your team uses them). A message can ask a short question (choices, a
rating, a short answer) or hide a reward behind a cover to tap. They are drawn by an add-on of their own, so an app
without them doesn't carry them. Turn them on with one import and one line, before `ClikgateMessages.configure` or
right after it, in the same start-up code:

```dart
import 'package:clikgate_engage/blocks.dart';

ClikgateMessages.useBlocks(questionAndRevealBlocks);
```

Without the line, Clikgate never sends your app a message with one of these blocks. Called later (after an `await`,
or from a screen), the app asks for its messages twice at every launch. Answers leave the phone only
at the final Submit, as one `inapp_question_answered` event per question.

**Your app's own values** (optional). Names are shared with Clikgate; values stay on this device and are never
sent to Clikgate. A message can say `Hi {{first_name|there}}` with a name only your app knows: list the names once,
and give the values when a message that uses them is about to be drawn (within 300 ms, else the fallback shows):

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

Only the names and descriptions are reported, with your app's version. A value is plain text, used for that one
drawing, and never stored, logged or sent.

**8. A preview phone.** Your marketing team previews drafts on a phone paired with the dashboard, in a test
build or in the app from the store. Two ways to pair one:

- **The QR code.** The dashboard's QR code is a Clikgate link: scanned on the phone, it opens your app like any of
  your links. The add-on then asks on the phone, "Pair this phone to preview drafts?", with your app's name, and
  pairs only when the person taps "Pair". Your app needs no code for this, only what it already does to pass its
  links to the Clikgate SDK (and the host widget of step 3, where the question is shown). The pictures a paired phone
  takes for the dashboard always cover your app's own values: they never leave the phone.
- **A code.** Your app takes the code the dashboard shows on a screen of its own and hands it over. If your app
  scans the QR code itself, hand over the text it read (the pairing link): `pair` takes the code out of it. The
  add-on then asks on the phone the same question, over your app, and sends the code only when the person taps
  "Pair" (so call it with the host widget of step 3 on the screen).

  ```dart
  final taken = await ClikgateMessages.pair('K7P2QX');   // true when the person tapped "Pair" and Clikgate took the code
  ```

After either, whoever made the code confirms the phone in the dashboard. The phone shows nothing after the
answer: the dashboard shows whether the phone arrived. To end it:

```dart
await ClikgateMessages.unpair();
```

**9. Check my setup**, in a build with your test SDK key, after your app is on screen. Once the add-on is awake
(your organisation has published a Test message), the result is also shown in the dashboard. With a live SDK key
the list is empty:

```dart
final steps = await ClikgateMessages.checkSetup();
final failed = [for (final step in steps) if (!step.passed) step.name];   // for example [places]
```

`ClikgateMessages.setEnabled(false)` takes every message down at once and keeps them off until you set it to
`true` again. It is remembered across launches. While it is off, the phone can't be paired either.

**When nothing shows**, turn on the debug log. It works in a debug build with your test SDK key (never in a
release build) and says why each message did or didn't show, with internal ids and reason codes only:

```dart
ClikgateMessages.isDebugLogEnabled = true;
```

`ClikgateMessages.clearCache()` deletes the stored images and messages, for testing the first download again.
With a test SDK key it also forgets suspected crashes; with a live key they are kept.
It does nothing while the add-on sleeps.

## What you can rely on

- **Updates without an app restart.** While the app is in front, the add-on asks Clikgate a tiny "has anything
  changed?" question (its answer is about 300 bytes) every `checkInterval`, and fetches your messages only when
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
- **One small check per app launch until your organisation publishes its first message.** Once a launch, with the
  app in front, the add-on asks Clikgate whether your organisation has messages (a tiny call, never after
  `setEnabled(false)` and only with a signing key for the build's mode); if it has, messages start at once. Nothing
  else: no other network call, no file, no isolate, nothing drawn. While it waits, the add-on asks the Clikgate SDK one question (whether a message is
  published, answered from what the SDK already holds) and, each time the app comes to the front, asks it up to
  five times in the first 25 seconds which link opened the app, in case it is the dashboard's pairing QR code.
  Those looks are reads of what the SDK holds in memory: no network call, no file, nothing drawn.
- **Only messages your organisation signed are shown.** The app checks each message's signature against the keys
  you built in (Ed25519 or ECDSA P-256), and that the message is for this app, its mode (Live or Test) and its
  time. It checks every image against its signed checksum, never goes back to an older version of a message, and
  refuses for good a key that your backup key revoked. Clikgate holds no key the app trusts.
- **Ending a message and your delivery settings can be signed too.** A withdrawal notice your signer signs takes
  a message away for good, also when it is offered again later. Limits, quiet screens and words and allowed web
  domains that your signer signs are used whole, and nothing unsigned replaces or widens them; without them the
  app accepts at most 50 messages a day, 200 a week and 5 pop-ups in a session, and the built-in quiet words
  (login, pin, otp, password, payment) always apply. See "Signed settings and ended messages" in the guide.
- **A message can't break your app.** Every call into message code is wrapped and timed. When something goes
  wrong, that message isn't shown (or comes down), the reason is reported to Clikgate as a skipped render, and
  your app carries on. Repeated errors switch messages off until the next launch.
- **Nothing is shown half-loaded.** A message appears only when every image it needs is on the phone and checked.
  No network call is made when a message is shown.
- **A button opens only what is safe.** A page of your app, a link on your app's own scheme, an `https` page,
  another message, the referral share sheet, or an action your app registered. Never `javascript:`, `file:`,
  `http:`, another app's scheme or a raw IP address.
- **No web view, and no code from a message is ever run.** Messages are data; your app draws them.
- **Small.** Everything is Dart on top of Flutter itself, with no image, crypto, HTTP or storage package, and a
  few lines of native code for what only the phone knows (the app's own name and folders, free space, the kind of
  network, opening an address). See [Size](#size).
- **Stories.** Up to 10 full-screen parts, each 3 to 15 seconds, with progress bars, your app's name, the story's
  label and a close button; tap, hold, pull down and swipe sideways; with animations off or a screen reader on,
  parts wait and next and back buttons show. A story with a trigger follows the pop-up limits and quiet screens.
- **Tablets and wide windows.** Messages keep to a readable column on a wide window and follow the window's size
  (split screen, resizing); a message can be meant for phones or tablets only (a whole screen at least 600 logical
  pixels on its shorter side is a tablet).
- **Accessible.** Screen readers read a message in order, buttons have names and take touches in an area of at
  least 44 by 44 logical pixels however small they are drawn, a keyboard reaches them, a countdown says the time
  left, focus moves into a pop-up and back out, text grows with the phone's text size, and nothing moves by itself
  when animations are switched off, a screen reader is on, or focus is inside a carousel.

## Size

The add-on adds at most **547 KB to an app's compressed download**, on Android and on iOS, and its size check
(`tool/check_size.sh`) fails above that. It is measured as an app gets it: an app with the Clikgate SDK and the
add-on, minus the same app with the Clikgate SDK alone, both built for release for arm64 and compressed the way a
store download is. Code from Flutter that only the add-on brings into an app counts as the add-on's, and the
add-on's small native side is counted too, compressed the same way. The optional referral invite
(`package:clikgate_engage/referral_invite.dart`) uses the Clikgate SDK's referral features, which an app with
referrals carries already; it is not in the measure.

On the phone's disk nothing is compressed, so the same difference is larger there. Each release's notes give both
figures for both platforms.

The Question and Reveal blocks (`package:clikgate_engage/blocks.dart`) are measured apart, with limits of their own:
at most **60 KB on iOS and 55 KB on Android** of compressed download, in an app that already has a text field, as
nearly every app does. In an app with no text field at all they add about 15 KB more: Flutter's own keyboard code,
which the short answer uses. An app that doesn't turn them on carries none of them.

## Licence

Apache License 2.0. See [LICENSE](LICENSE).
