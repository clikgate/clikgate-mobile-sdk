# Changelog: Clikgate Engage for Flutter

Clikgate Engage is the add-on for in-app messages: `clikgate_engage`, next to the Clikgate SDK
(`clikgate_flutter`), which it needs and never changes. It has its own versions. The Clikgate SDK's changes are in
[../flutter/CHANGELOG.md](../flutter/CHANGELOG.md).

## 3.0.0 (unreleased): In-app messages

- **This package is now the add-on for in-app messages, and its versions start at 3.0.0.** `clikgate_engage` 2.0.0
  was an earlier package with referral links and stats, leaderboards, promo codes and share helpers. Those moved
  into `clikgate_flutter` 2.1.0 (`import 'package:clikgate_flutter/engage.dart'`) and are not part of this package
  any more: an app that used 2.0.0 for them takes `clikgate_flutter` 2.1.0 or later, and adds this package only if
  it wants in-app messages.
- **A package of its own.** Add `clikgate_engage: ^3.0.0` next to `clikgate_flutter`. The Clikgate SDK is the same
  with and without it, byte for byte. This release works with Clikgate SDK 2.1.8 and later, below 3.0.0: pub
  keeps an app inside that range, and with a Clikgate SDK outside it the add-on doesn't start and writes one line
  to the log (`Clikgate Engage 3.0.0 needs Clikgate SDK 2.1.8 or later; this app has …`). It never crashes the
  app. It tells Clikgate its version and the Clikgate SDK's, so "Check my setup" can say which app has it and what
  to update.
- **Drawn with Flutter widgets**, in the app's own font and colours, light and dark: inline banners, cards and
  carousels in named places (`ClikgatePlace('home_top')`; an empty place takes no space), and bottom sheets,
  dialogs and full-screen messages over the screen in front (`ClikgateMessagesHost` near the app's root). Everything
  is Dart: no image, crypto, HTTP or storage package, and a few lines of native code for what only the phone knows.
- Nothing runs until your organisation publishes its first message (no network calls, downloads, isolates or
  drawing), and `ClikgateMessages.setEnabled(false)` switches it off.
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
- **Buttons.** A page of the app named by its path goes to the handler given with `onOpenPath`, usually the same
  router call the app uses for `Clikgate.onDeepLink`; `registerPaths` lists the app's paths for the editor, and a
  path this app version doesn't list opens the button's fallback. `registerAction` registers an action of the
  app's own that a button runs by its key.
- **Preview on a phone.** A phone is paired as a preview phone by opening the dashboard's pairing link in the app
  (it asks on the phone before pairing), or with `pair(code)`, in a test build or in the app from the store. A
  preview is signed for that one phone, carries the mark "Preview" and is never counted. `clearCache()` deletes
  the stored images and messages, and the debug log (`isDebugLogEnabled`, debug builds only) says why each message
  did or didn't show, with internal ids only.
- **What the app reports, and "Check my setup".** A few seconds after something changes, and only when it differs
  from what was sent last, the app tells Clikgate its theme, places and the screens they were seen on, screens,
  custom actions, paths, languages, its version, the versions of the add-on and of the Clikgate SDK, and the IDs
  of the signing keys built into it. `ClikgateMessages.checkSetup()` in a test build checks the setup on the phone
  (the Clikgate SDK's version, theme, host widget, navigator observer, places, screens, paths, custom actions,
  signing keys, languages and the language in use) and shows the result in the dashboard too; in the app from the
  store it checks and sends nothing. Never screen content, message text or anything about the person.
- **Accessible.** Screen readers read a message in order and buttons have names, focus moves into a pop-up and back
  out, text grows with the phone's text size, and nothing moves by itself when animations are switched off or a
  screen reader is on.
- **Size.** This release adds 288.9 KB to an Android app's compressed download and 318.5 KB to an iOS app's, against
  a limit of 450 KB (`tool/check_size.sh`). On the phone's disk, where nothing is compressed, it is 654.4 KB on
  Android and 703.9 KB on iOS.
