# Changelog: Clikgate Engage for Flutter

Clikgate Engage is the add-on for in-app messages: `clikgate_engage`, next to the Clikgate SDK
(`clikgate_flutter`), which it needs and never changes. It has its own versions. The Clikgate SDK's changes are in
[../flutter/CHANGELOG.md](../flutter/CHANGELOG.md).

## 3.2.0: Question and Reveal blocks

- **Question and Reveal blocks**, an optional add-on inside the package: `import 'package:clikgate_engage/blocks.dart';`
  and `ClikgateMessages.useBlocks(questionAndRevealBlocks);` before `configure` or right after it, in the same
  start-up code (called later, the messages are asked for twice at every launch). A Question asks one to three
  questions, one at a time (single or multiple choice, a rating with stars or faces, a short answer), with Next,
  Skip, Submit and a thank-you. A Reveal hides a reward behind a cover the person taps (flip, open, shine or burst,
  optional confetti and haptic), and may hold a code to copy. Laid out by the shared layout rules, box for box with
  Android and iOS.
- Answers leave the phone only at the final Submit: one `inapp_question_answered` event per question, through the
  existing event queue. `inapp_reveal` is sent once per message on a phone, `inapp_code_copied` once a showing. An
  answered question isn't asked again; a revealed reward opens revealed.
- Without the call nothing changes: the app doesn't carry the blocks, every manifest request says layout version 3
  without `Clikgate-Layout-Blocks`, and Clikgate sends it no message that holds one (one that arrives anyway is
  refused with `block_not_drawn`).
- In a story, the part's time stands still while a question is answered.
- **Size.** The base package adds 545.4 KB to an app's compressed download on iOS and 515.3 KB on Android (limit
  547 KB). The blocks add 55.4 KB on iOS and 55.0 KB on Android (limits 60 and 55 KB), measured in an app that already
  has a text field; in an app with no text field at all they add about 15 KB more, Flutter's own keyboard code.

## 3.1.0: Signed settings, ended messages stay ended

- **Signed settings.** Your organisation's limits, its quiet screens and words and its list of allowed web domains
  can be signed by your own signer, like a message. The app then uses the signed settings whole, and nothing
  unsigned can replace or widen them. When signed settings end, or their key is revoked, and no new ones have
  arrived, the app falls back to the lowest limits (1 message a day, 3 a week, 1 pop-up a session) until they do;
  it never goes back to unsigned limits. `clearCache()` leaves them, as it leaves revoked keys.
- **Ending a message is signed too.** When your team ends or archives a message, your signer signs a withdrawal
  notice for it. The app takes the notice in before it looks at any message and from then on refuses every version
  of that message up to the one that was ended, also when it is offered again later without the notice. A version
  published afterwards shows as usual. Pausing makes no notice, so a pause can be undone.
- Both need a signer with the settings and withdrawal purposes (the server SDKs' signing module) and Clikgate API
  1.10.0 or later. Nothing to change in the app.
- **Limits the app holds by itself.** Whatever it is sent, the app accepts at most 50 messages a day, 200 a week
  and 5 pop-ups in a session. A message's own limit only narrows: one higher than your organisation's is not used.
- **The built-in quiet words** (login, pin, otp, password, payment) always apply; your organisation's quiet screens
  and words are added to them. Only signed settings can turn the built-in words off.
- **https only.** In a release build the add-on makes no call to an address that isn't https (this device itself
  aside).
- **Taps.** A message takes no tap while it is still coming in: a touch that lands as it appears was aimed at the
  screen underneath.
- Clikgate can lengthen the wait between version checks to one check an hour at the most (a day before).
- **Size.** The add-on adds 545.9 KB to an app's compressed download on iOS and 517.8 KB on Android; its size
  check holds it to 547 KB (538 KB before).
- Nothing removed from the API. Works with `clikgate_flutter` 2.1.8 and later, below 3.0.0.

## 3.0.1: Safer retries, readable dark mode

- **Retries.** A manifest that can't be read, or that fails while it is taken in, now waits like one that got no
  answer (60, 120, 240, 480, then 900 seconds). Only a manifest taken in resets the wait.
- **Dark mode keeps badges and buttons readable.** In dark mode the text on a badge or a filled button is now decided
  by what it sits on (the primary colour for a button, the accent for a badge): of the app's on-primary colour and the
  neutral dark one (`#0B1220`), the one with the better contrast there. A dark on-primary the app gives is used as
  given, and light mode is unchanged.
- Nothing added to or removed from the API. Works with `clikgate_flutter` 2.1.8 and later, below 3.0.0.

## 3.0.0: In-app messages

- **Stories.** A place can show a row of up to 8 story circles, sliding sideways: a ring in the theme's primary
  colour until a story is opened, grey after (a new version is new again); not seen first, then by priority; named
  for screen readers ("Story: Offers, not seen"); shown only once every picture of every part is stored and
  checked. A place with stories shows the circles alone. A tap opens the story full screen: up to 10 parts, each 3
  to 15 seconds, with a bar per part, the app's name, the story's label and a close button; tap, hold, pull down
  and swipe sideways; next and back buttons when animations are off or a screen reader is on. A story with a
  trigger opens by itself and follows the pop-up limits and quiet screens; one opened from its circle counts no
  limit. `setEnabled(false)` closes a story. New events: `inapp_story_part_view`, `inapp_story_close` (with the
  part it was closed on) and `inapp_story_complete`; a story sends no `inapp_dismiss`. The whole story is one
  signed message, checked before any part of it is used.
- **Any block can take a tap.** Besides buttons, up to four blocks of a message can open something, each with a
  name for screen readers and a press effect. A tap this version can't read or do leaves only that block without
  it; the message still shows. Each tap area is at least 44 logical pixels and no two overlap. A tap on the whole
  message, or on a story's part, is reported with `button_id` `message`. The manifest is asked for with
  `Clikgate-Layout-Schema: 2`.
- **Your app's own variables.** Names are shared with Clikgate; values stay on this device and are never sent to
  Clikgate. `ClikgateMessages.setLocalVariables([ClikgateLocalVariable('first_name', description: '…')])` reports
  the names and descriptions (to `/v1/sdk/inapp/variables` when they change, and with the app's report);
  `ClikgateMessages.onMessageValues((needed) async => {...})` gives the values just before a message is drawn
  (300 ms at most, plain text, 60 characters at most, never stored, logged or sent). Messages write them
  `{{first_name}}` or `{{first_name|there}}`, and Clikgate's own values the same way. `Engage` and `LocalVariable`
  are the same calls under the short names some examples use.
- **Tablets and wide windows.** Messages can be meant for phones or tablets (a whole screen at least 600 logical
  pixels on its shorter side). On a wide window dialogs keep to 480, bottom sheets to 640 (and nine tenths of the
  height), full-screen messages, stories, banners and cards to a centred column of 600; Custom designs grow to 1.5
  times their 360-wide frame at most; tall content scrolls; everything follows the window's size, not the device's.
  A full-screen message with a colour of its own fills the window with it; without one the app stays dimmed around
  it. The layout follows the shared layout rules 1.5.0.
- **Preview on my phone** sends whether the device is a phone or a tablet and which way it is held, and for a story
  the checks of each part (it passes only when every part was checked and passed). Pairing can be "Pair and show my
  values", so pictures taken on that phone show your app's own values instead of covering them.
- **Updates without an app restart.** The fixed manifest refresh (the manifest's `refresh_seconds`, and every 30
  seconds on a preview phone) is gone. While the app is in front, the add-on asks `GET /v1/sdk/inapp/version`
  every `checkInterval` and fetches the manifest only when the version changed, after a random wait of 0 to 30
  seconds; once at app open, on return to the front after the interval, and when a call succeeds after one that
  couldn't reach Clikgate.
  `ClikgateMessages.configure(checkInterval: ...)`: 60 seconds to 15 minutes, default 3 minutes, clamped with one
  debug line, reported to "Check my setup"; Clikgate's remote switch can only lengthen it. A check is skipped
  after other Clikgate traffic within the interval, never runs in the background, is capped at 60 an hour where
  calls are made, and retries a failure after 60, 120, 240, 480, then 900 seconds, showing nothing. A manifest
  that keeps failing waits 60, 120, 240, 480, then 900 seconds, and at most 30 manifests are asked for in an
  hour (one the cap refuses is not a failure). With no key that fits the build's mode, no call is made. An engine
  with no lifecycle state yet counts as away unless it has a screen to draw on. This package doesn't read Data
  Saver, Low Data Mode or 2G, nor hear a network come back, so neither changes the check here. Schedules follow Clikgate's `server_time` when the phone's date is more than a minute
  off (dropped when the phone sleeps or its date changes); signed windows and stored dates always follow the
  phone's own date. The connection is kept open for up to 16 minutes so checks can reuse it.
- **Preview phones** wait on `POST /v1/sdk/inapp/preview/wait` only while the dashboard has a preview session
  open (capped at 240 an hour); a waiting preview, "Show now" or limits reset is fetched at once. A preview for a
  place shows there while it is listed; a preview pop-up opens only on a fresh "Show now".
- **On screen:** a withdrawn message fades out of its place (at once with animations off); an open pop-up isn't
  changed under the person, and a new version shows from the next display; withdrawal and revocation still close
  it.
- **Dark mode keeps buttons readable.** A primary colour given for light mode only also serves dark mode, and now
  the text on it goes with it: dark mode takes the light on-primary colour unless the app gives a dark primary or a
  dark on-primary (the neutral dark on-primary, made for the neutral dark primary, read at 3.6:1 on a brand green).
- **The preview note** for a banner, card or carousel on a preview phone is a small card at the bottom of the
  screen, inside the safe area, in the app's colours and font, light or dark, and in a text style of its own (under
  a `MaterialApp` it was a dark box over the whole screen with underlined words). It reads "This message appears on
  {screen} ({place})", or "This message appears in {place}" before the place was seen on a named screen, and
  **Show it here** opens the message in a preview sheet. It dims nothing and takes no touch outside the card. It
  goes after 8 seconds, after 4 when the place is on the screen in front (the message is drawn there already), and
  stays while a screen reader is on; a screen reader hears it when it comes and can dismiss it.
- **This package is now the add-on for in-app messages, and its versions start at 3.0.0.** `clikgate_engage` 2.0.0
  was an earlier package with referral links and stats, leaderboards, promo codes and share helpers. Those moved
  into `clikgate_flutter` 2.1.0 (`import 'package:clikgate_flutter/engage.dart'`) and are not part of this package
  any more: an app that used 2.0.0 for them takes `clikgate_flutter` 2.1.0 or later, and adds this package only if
  it wants in-app messages.
- **A package of its own.** Add `clikgate_engage: ^3.0.0` next to `clikgate_flutter`. The Clikgate SDK is the same
  with and without it, byte for byte. This release works with Clikgate SDK 2.1.8 and later, below 3.0.0: pub
  keeps an app inside that range, and with a Clikgate SDK outside it the add-on doesn't start and writes one line
  to the log (`Clikgate Engage 3.0.0 needs Clikgate SDK 2.1.8 or later; this app has …`). It never crashes the
  app. It tells Clikgate its version and the Clikgate SDK's, so the dashboard can show which apps have it and what
  to update.
- **Drawn with Flutter widgets**, in the app's own font and colours, light and dark: inline banners, cards and
  carousels in named places (`ClikgatePlace('home_top')`; an empty place takes no space), and bottom sheets,
  dialogs and full-screen messages over the screen in front (`ClikgateMessagesHost` near the app's root). Everything
  is Dart: no image, crypto, HTTP or storage package, and a few lines of native code for what only the phone knows.
- Until your organisation publishes its first message, the add-on makes one small check per app launch and nothing
  else: no other network call, no file, no isolate, nothing drawn. The check (`GET /v1/sdk/inapp/version`, made
  once a launch with the app in front, never past `setEnabled(false)` and only with a signing key that fits the
  build's mode) wakes the add-on at once when Clikgate says the organisation has messages, so a first message
  doesn't wait for the Clikgate SDK's cached configuration (up to an hour); a no or a failure waits for the next
  launch. While it waits, the add-on also asks the Clikgate SDK one question and looks at which link opened the
  app (for the pairing QR code). `ClikgateMessages.setEnabled(false)` takes every message down at once and is remembered
  across launches until it is set to `true`.
- **Only messages your organisation signed are shown.** Give the app your organisation's public keys once, with
  `ClikgateMessages.configure(signingKeys: [...])`. The app checks every message's signature against them (Ed25519
  or ECDSA P-256), and that the message is for this app, its mode (Live or Test) and its time. It checks every
  image against its signed checksum, never goes back to an older version of a message, and refuses for good a main
  key that your backup key revoked. Without keys, in-app messages stay off.
- **A message can't break the app.** Every call into message code is wrapped and timed; a message that fails is
  hidden and reported as a skipped render with its reason, and repeated errors switch messages off until the next
  launch. Nothing is shown half-loaded, no network call is made when a message is shown, and a button opens only a
  page of the app, a link on the app's own scheme, an `https` page, another message, the referral share sheet or
  an action the app registered.
- **Your app's look.** `ClikgateMessageTheme` (seven colours for light and for dark, corner radius, light, dark or
  as the phone is set, the font family and its weights), given with `configure(theme: ...)` or `setTheme`. The font
  and the weights the app really includes are reported to Clikgate, so the editor offers only those; a weight the
  font doesn't have is drawn with the nearest one it has.
- **Your app's languages.** `configure(languages: ..., language: ...)` with the locales the app gives
  `MaterialApp`, and `setLanguage` when the app switches: messages on screen are drawn again in the new language.
  The version shown is the exact code, then the base language, then the message's fallback, then the
  organisation's default; right-to-left languages mirror the message. `setTranslations` lets a text use one of
  the app's own translation keys.
- **Screens and Back.** `ClikgateMessages.observer` on the app's navigator is required: the phone's Back closes a
  pop-up message instead of leaving the page under it, and screens are named from the app's routes.
  `setScreen` names any other screen. Pop-up messages show when the app opens, on a screen, after some seconds on
  it, after a goal or after the app was opened from a Clikgate link, and never on a quiet screen.
- **Buttons.** A page of the app named by its path goes, with its values, to the handler given with `onOpenPath`,
  usually the same router call the app uses for `Clikgate.onDeepLink`. A link on the app's own scheme goes to the
  same handler as the path it names and is never handed to the system. `registerPaths` lists the app's paths for
  the editor; once any are listed, a path that matches none of them opens the button's fallback. `registerAction`
  registers an action of the app's own that a button runs by its key.
- **Referral invite buttons** take one line in an app that uses Clikgate referrals:
  `ClikgateMessages.onReferralInvite(shareReferralLink)` with
  `import 'package:clikgate_engage/referral_invite.dart'`. It is a library of its own, so an app without
  referrals doesn't carry the Clikgate SDK's referral features because of in-app messages. Without the line a
  message with such a button isn't shown, and "Check my setup" names the line.
- **Preview on a phone.** A phone is paired as a preview phone in a test build or in the app from the store, in
  one of two ways. The dashboard's QR code is a Clikgate link that opens the app like any of its links; the add-on
  then asks on the phone ("Pair this phone to preview drafts?", with the app's name) and pairs only on "Pair". The
  app needs no code for it. Or the app hands a code over with `pair(code)` from a screen of its own (the text of
  the QR code, when the app scanned it itself, works too); the add-on asks the same question first and sends the
  code only on "Pair". Whoever made
  the code then confirms the phone in the dashboard; the phone itself shows nothing after the answer. `unpair()`
  ends it. A preview is signed for that one phone, looks just as the message will and is never counted.
- **For testing.** `clearCache()` deletes the stored images and messages (and, with a test SDK key only, forgets
  suspected crashes), and the debug log (`isDebugLogEnabled`,
  in a debug build with a test SDK key) says why each message did or didn't show, with internal ids only.
- **What the app reports, and "Check my setup".** A few seconds after something changes, and only when it differs
  from what was sent last, the app tells Clikgate its theme, places and the screens they were seen on, screens,
  custom actions, paths, languages, its version, the versions of the add-on and of the Clikgate SDK, and the IDs
  of the signing keys built into it. `ClikgateMessages.checkSetup()` in a test build checks the setup on the phone
  (the Clikgate SDK's version, theme, host widget, navigator observer, places, screens, paths, custom actions,
  signing keys, languages and the language in use) and, once the add-on is awake, shows the result in the dashboard
  too; in the app from the store it checks and sends nothing and returns an empty list. Never screen content, message text or anything about the person.
- **Accessible.** Screen readers read a message in order and buttons have names; a message tapped as a whole is
  one button that says its heading once; a countdown says the time left. A button takes touches in at least 44 by
  44 logical pixels however small it is drawn, and a keyboard (or a switch working as one) reaches it, Enter or
  Space taps it. Focus moves into a pop-up and back out, text grows with the phone's text size (the add-on's own
  question and note too, up to twice their size), and nothing moves by itself when animations are switched off, a
  screen reader is on, or keyboard, switch or screen reader focus is inside a carousel. The carousel's indicator is
  light on a dark screen.
- **Carousel slide sizes and spacing.** A carousel's slides are `full`, `peek` (the slide in front at the start,
  the next one showing at the end) or `centered_peek` (the slide in front in the middle, a neighbour showing on
  each side), with carousel-wide `slide_gap` (0 to 32, default 8), `side_inset` (16 to 64, default 32, and 24 for
  `centered_peek`) and `slide_corner_radius` (0 to 24, default 0). A slide is never narrower than half its place,
  and one slide left takes the whole place. With loop on, the slide on the other end peeks in; without it the ends
  are empty. Right to left mirrors the track, and a screen reader reads only the slide in front. Carousel settings
  never stop a carousel: a slide size this version doesn't know is `peek`, a key it doesn't know is ignored, and a
  spacing out of range or not a whole number takes its default. The layout follows the shared layout rules 1.4.0.
- **Size.** This release adds 507.5 KB to an Android app's compressed download and 537.5 KB to an iOS app's, against
  a limit of 538 KB (`tool/check_size.sh`: an app with the add-on minus the same app without, arm64, the Dart code
  and the small native side each compressed as a store download is). On the phone's disk, where nothing is
  compressed, it is 1,167.9 KB on Android and 1,252.2 KB on iOS. The optional referral invite uses the Clikgate SDK's
  referral features, which an app with referrals carries already, and is not in these figures.
