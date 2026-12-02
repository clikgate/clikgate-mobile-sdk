# Changelog: Clikgate Engage for Flutter

Clikgate Engage is the add-on for in-app messages: `clikgate_engage`, next to the Clikgate SDK
(`clikgate_flutter`), which it needs and never changes. It has its own versions. The Clikgate SDK's changes are in
[../flutter/CHANGELOG.md](../flutter/CHANGELOG.md).

## 3.0.0: In-app messages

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
- Nothing runs until your organisation publishes its first message: no network call, no file, no isolate, nothing
  drawn. While it waits, the add-on asks the Clikgate SDK one question and looks at which link opened the app (for
  the pairing QR code). `ClikgateMessages.setEnabled(false)` takes every message down at once and is remembered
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
  ends it. A preview is signed for that one phone, carries the mark "Preview" and is never counted.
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
- **Size.** This release adds 416.6 KB to an Android app's compressed download and 443.2 KB to an iOS app's, against
  a limit of 450 KB (`tool/check_size.sh`: an app with the add-on minus the same app without, arm64, the Dart code
  and the small native side each compressed as a store download is). On the phone's disk, where nothing is
  compressed, it is 911.9 KB on Android and 1,043.1 KB on iOS. The optional referral invite uses the Clikgate SDK's
  referral features, which an app with referrals carries already, and is not in these figures.
