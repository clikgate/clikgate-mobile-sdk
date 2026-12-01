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
  dialogs and full-screen messages over the screen in front (`ClikgateMessagesHost` near the app's root,
  `ClikgateMessages.observer` for Back). Everything is Dart: no image, crypto, HTTP or storage package, and a few
  lines of native code for what only the phone knows.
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
