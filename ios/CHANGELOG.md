# Changelog — Clikgate iOS SDK

## 2.4.0: the rich push and guidance add-ons in the Swift package

- **New products in the Swift package**, all optional: `ClikgateRichPush`, `ClikgateRichPushService` and
  `ClikgateRichPushContent` (rich push designs: a big image, a countdown, a progress bar, a carousel, up to three
  buttons; section 8a of `docs/ios.md`) and `ClikgateGuidance` (tooltips, spotlights and coach marks; section 7d).
  See "Rich push add-on 1.0.0" and "Guidance add-on 1.0.0" below.
- **The core SDK is unchanged**: the same code, the same size and the same behaviour as 2.3.0. Only the version it
  reports (`Clikgate.sdkVersion`, the `Clikgate-SDK-Version` header) is 2.4.0. An app that doesn't add the new
  products doesn't need to update.
- The Clikgate pod on CocoaPods stays at 2.1.7.

## Clikgate Engage 1.3.0: room for the guidance add-on

- **A small entry for the guidance add-on.** `ClikgateGuidance` hands its messages to Clikgate Engage, which checks
  and draws them like any other in-app message: the same signature, limits, quiet screens, layout, buttons and
  events.
- Nothing changes for an app that doesn't add the guidance add-on. Its size is unchanged: the entry was paid for by
  bytes given up elsewhere in the module.
- The Question and Reveal blocks are 1.3.0 with it and otherwise unchanged.
- In the Swift package from 2.4.0.

## Guidance add-on 1.0.0

- **New, optional.** The product `ClikgateGuidance`, an add-on to in-app messages: tooltips, spotlights and coach
  marks that point at the views an app names (`view.clikgateAnchor = "deposit_button"`, or
  `.clikgateAnchor("deposit_button")` in SwiftUI). Set-up: section 7d of `docs/ios.md`.
- **Checked and drawn by Clikgate Engage.** A guidance message is an in-app message in every way but where it
  sits: its signature, limits, quiet screens, layout, buttons and events are Engage's own. The add-on decides
  where the bubble goes and when it leaves.
- **An anchor that isn't on the screen shows nothing** and is reported as "anchor not found".
- **Calls.** The list of guidance messages is asked for only after Clikgate Engage had an answer to its own list
  call, never two at once. After a failure the add-on waits a minute, doubling to an hour (`Retry-After` up to a
  quarter of an hour); a key the API refuses waits an hour; a failed call is never tried again by itself. Anchor
  names are sent only by an app with a test key.
- **Closed means closed.** A guidance message that was on the screen doesn't return until the app is started again.
- Place names that start with `cg_g_` are the add-on's own.
- `ClikgateMessages` gained a small entry for the add-on and gave up the same number of bytes elsewhere: its size
  is unchanged.
- Needs Clikgate Engage 1.3.0. In the Swift package from 2.4.0.

## Rich push add-on 1.0.0

- **New, optional.** Three products in the same package: `ClikgateRichPush` (the app), `ClikgateRichPushService`
  (a Notification Service Extension) and `ClikgateRichPushContent` (a Notification Content Extension). They draw
  the rich pushes a team designs in Clikgate: a big image, a countdown, a progress bar, a carousel, up to three
  buttons. An app that doesn't add them is unchanged. Set-up: section 8a of `docs/ios.md` (it needs an App Group).
- **Signed designs only.** A design is drawn after its signature was checked against the organisation's public
  keys built into the app; a push can only say when a countdown ends and how far a progress bar is. Anything that
  fails shows the push as its plain title and text.
- **Buttons, "Remind me later", answers, and clean-up** (the notification is taken down, or set to the design's
  "done" text, once the person did what it asked for).
- **Calls.** The app's side makes one round of calls a minute at most, waits longer after each failed call (a
  minute, doubling to an hour; `Retry-After` up to a quarter of an hour) and follows no redirect. Pictures aren't
  downloaded in Low Data Mode. Nothing is sent after an opt-out.
- **Pictures.** WebP and PNG pictures are checked against the signed design; a format a notification can't attach
  is handed over as PNG. A picture that can't be read shows the push as plain, with the reason reported.
- A kept design older than five minutes is checked with Clikgate before it is drawn again (`If-None-Match`).
- `ClikgateRichPushService.prepare` gives back a `ClikgateRichPushJob`; call its `expire()` from
  `serviceExtensionTimeWillExpire()` in an extension of your own.
- `ClikgateRichPushService` also attaches a flow push's image, so it takes the place of
  `ClikgateNotificationService` in an app that uses both.
- The core SDK is unchanged, in code and in size.
- In the Swift package from 2.4.0.

## 2.3.0: https only, no redirects followed, advertising data in the privacy manifest

- **`apiBaseUrl` must be https.** Any other address is used only in a development build (a simulator, or a build
  signed for development or testing). App Store and TestFlight builds use the default instead, so a TestFlight
  build pointed at an `http://` staging server now talks to `https://sdk.clikgate.com`.
- **No redirect is followed.** The SDK's calls, the Engage helpers' and the push module's carry the SDK key, so
  they go to the API's own address only; an answer that redirects elsewhere is not followed.
- **Waits.** However long an answer asks the SDK to wait (`Retry-After`, `retry_after_ms`), it waits a quarter of an
  hour at most, and a wait that isn't a number is no wait at all. This also ends a crash at launch that a very large
  wait could cause.
- **The password page of a protected link** opens only when its address is https on one of the app's link domains
  or a shared Clikgate domain.
- **Privacy manifest.** `PrivacyInfo.xcprivacy` now lists advertising data (Apple's AdServices attribution token,
  the click IDs an ad network put in the link that opened the app, Google's on-device measurement value; sent once
  with the install when tracking and consent allow it, to measure your own advertising). **If your app's App Store
  privacy label doesn't list advertising data yet, add it** (see `docs/PRIVACY.md`).
- `ClikgatePush`: a push open is reported with the SDK key, the SDK version and the installation only, never the
  identity token. `ClikgateNotificationService`: an image that arrives after the system already showed the push
  isn't kept.
- Size (`-Osize`): core 408.1 KB, held under 410 KB. Nothing removed or renamed.

## Clikgate Engage 1.2.0: Signed settings, ended messages stay ended

- **Ending a message is signed too.** When your team ends or archives a message, your signer signs a withdrawal
  notice for it, and the list of messages carries the notice. From then on the phone refuses every version of that
  message up to the one that was ended, also when it is listed again later without the notice, and also for a
  copy it already holds. A version published afterwards shows like any other. Pausing makes no notice, so a pause
  can be undone.
- **Signed settings.** Your signer also signs your organisation's in-app message settings. From them the phone
  takes the limits (messages a day, messages a week, pop-ups in a session) and whether the built-in quiet words
  apply, with the quiet words you added. While the phone holds signed settings that pass, nothing unsigned can
  raise the limits. When they end, or their key is revoked, and no new ones have arrived, it falls back to 1
  message a day, 3 a week and 1 pop-up a session; it never goes back to unsigned limits. **Not verified on iOS in
  this release:** the list of quiet screens and the list of web domains a message may open, which are taken from
  the unsigned settings as before (unsigned quiet screens can only add quiet screens).
- Both need a signer with the settings and withdrawal purposes (the server SDKs' signing module) and Clikgate API
  1.10.0 or later. Nothing to change in the app.
- **Limits the app holds by itself.** A phone that has never accepted signed settings uses the unsigned limits,
  each at least 1 and at most 50 a day, 200 a week and 5 pop-ups in a session. A message's own limit only narrows.
- **The built-in quiet words** (login, PIN, OTP, password, payment) always apply; only signed settings can turn
  them off.
- **A page in the app, by path.** A button that opens a page of the app hands the path to
  `ClikgateMessages.onOpenPath`. Without a handler, or when the handler doesn't open it, the button's fallback
  opens: the system is no longer asked to open `<your app's scheme>://<path>`. Set `onOpenPath` if your messages
  open pages of the app.
- **Size.** Clikgate Engage adds 740,349 bytes, just under 723 KB, to an app that has the Clikgate SDK (measured on
  its own, `-Osize`); the build holds it under 723 KB (721 KB before). The Question and Reveal blocks add 133.5 KB
  on top of that, held under 135 KB; they are 1.2.0 with it and otherwise unchanged.
- In the Swift package from 2.3.0.

## 2.2.0: Pushes Clikgate sends for your flows

- **The push token follows `push_tokens`.** `/v1/sdk/config`'s `features.push_tokens` says whether the app uses
  device tokens (Clikgate sends its flow pushes, or checks for uninstalls); servers without it are read through
  `uninstall_tracking` as before. While it is off the SDK sends no token and doesn't register for one; when it
  comes back on the token is sent again.
- **New product `ClikgatePush`** (Swift Package Manager), so the core SDK stays the size
  it was: add it to the app target and `import ClikgatePush` for the two calls below. Without it, the token goes alone.
- **Permission and opt-out.** With `ClikgatePush`, the token goes with the notification permission (`notifications`:
  `allowed`, `provisional`, `denied`; read at launch and each time the app is active again, never asked for) and the
  app's own push opt-out, new `Clikgate.shared.setPushOptOut(_:)`. Either changing sends the token again; the token
  alone is recognised as already sent, so upgrading sends nothing new.
- **Opens.** New `Clikgate.shared.handlePushOpened(_:)`, in `ClikgatePush`: pass the `userInfo` of each notification
  opened; for a Clikgate flow push (`cg.t == "fp"`, or `cg_t` through Firebase) it reports the open
  (`POST /v1/sdk/push/opened`, up to 5 attempts, once the install is done and consent allows) and returns true.
- **Images.** New product and pod `ClikgateNotificationService` for the app's Notification Service Extension:
  subclass `ClikgateNotificationService`, or call `attachImage(to:completion:)`. It stands alone (no Clikgate SDK
  needed, nothing sent) and leaves every other push unchanged. The image has a session of its own: never in Low Data
  Mode, at most 5 MB, 10 seconds without a byte or 20 in all, JPEG, PNG, GIF, WebP or HEIC only; the download stops
  when the extension's time runs out (`attachImage` now returns it, to cancel).
- **XCFrameworks of every module.** `ClikgatePush`, `ClikgateNotificationService` and, with the in-app messages,
  `ClikgateEngageBlocks` are now also binaries on the GitHub releases.
- **Limits on the push calls.** An opened push is reported once (delivery IDs `pdl_` + 26 characters; the last 20
  are remembered on the phone), one at a time, at most 30 an hour; up to 5 wait for `configure` and the install. One
  push token at a time is on its way (what changed meanwhile goes when it is back, also when it was set back to what it
  was), an unchanged token, permission or opt-out isn't sent again, one Clikgate refuses for good isn't sent again in the
  launch, and at most 20 go an hour. An open's retries stop when tracking is turned off or the SDK key is refused. Both give up when the server asks for a wait over 5 minutes. A server-asked wait is never shorter than the
  usual one, so `Retry-After: 0` doesn't retry at once. `setPushOptOut` before `configure` is kept. The permission read
  gives up after a second (the last value is kept) and never holds up the launch. There is no Low Data Mode rule for
  these small calls.

## Clikgate Engage 1.1.0: Questions and rewards

In the Swift package from 2.2.0.

- **Questions and rewards, as an add-on of their own.** Two new blocks, drawn by a second add-on,
  `ClikgateEngageBlocks` (Swift Package Manager product and pod; always the same version as Clikgate Engage). A
  **Question** asks up to three questions, one at a time: one choice, several choices, a rating of stars or faces, or
  a short answer. A **Reveal** hides a reward under a cover until it is tapped (flip, open, shine or burst; one short
  fade with Reduce Motion on), and its **code** is copied with a tap. Call `ClikgateEngageBlocks.install()` once when
  the app starts. Only then does the app tell Clikgate it can draw the two blocks (`Clikgate-Layout-Blocks`), and only
  then is it sent messages that hold one. An app without it is never sent one, and nothing else about its messages
  changes; a message with a block that still reaches it is not shown, and reported as `block_not_drawn`. New events:
  `inapp_question_answered` (one a question, sent only at the final Submit), `inapp_reveal` (once per person and
  message) and `inapp_code_copied`. Answers are your customers' own words: they are never logged and never stored on
  the phone. Messages a flow grants a person are counted for that grant (`grant_id`) and shown once. The manifest
  call says `Clikgate-Layout-Schema: 3`.
- **Safer by design.** The manifest is asked for at most 30 times an hour whoever asks (a paired phone's follow its
  preview waits), and a request kept while one was on its way waits for the usual wait when that one failed.
  Installing the blocks add-on from any thread is safe while messages are read, and a damaged kept manifest is
  deleted instead of stopping the app.
- **Previews keep your app's values on the phone.** A preview's picture always covers them with grey boxes.
- **Dark mode keeps badges and buttons readable.** In dark mode the text on a badge or a filled button is now decided
  by what it sits on (the primary colour for a button, the accent for a badge): of the app's on-primary colour and the
  neutral dark one (`#0B1220`), the one with the better contrast there. A dark on-primary the app gives is used as
  given, and light mode is unchanged.
- A check for messages asked for while one is on its way (a phone that has just paired, say) is made once that one
  is back, so a preview published meanwhile is not missed. Your app's variable names are sent once when two reports
  come close together.
- **Size.** Clikgate Engage adds 719.5 KB to an app that has the Clikgate SDK (measured on its own, `-Osize`); the
  build holds it under 721 KB. The Question and Reveal blocks add 132.7 KB on top of that, held under 135 KB.

## Clikgate Engage 1.0.0: In-app messages

In the Swift package since 2.1.8.

- **Stories.** A place can show a row of up to 8 story circles: a ring in the theme's primary colour until a story
  is opened, grey after; unseen first, then by priority; named for VoiceOver ("Story: Offers, not seen"); shown only
  once every picture of the story is stored and checked. A tap opens the story full screen: up to 10 parts, each 3
  to 15 seconds, with progress bars, the app's name, the story's label and a close button, and next and back
  buttons with Reduce Motion or VoiceOver on. A story with a trigger opens by itself and follows the pop-up limits
  and quiet screens; a host that allows no pop-ups closes it. Events: one `inapp_view` per story opened,
  `inapp_story_part_view`, `inapp_story_close` (with the part it was closed on) and `inapp_story_complete`; a tap
  in a story names its part.
- **Your app's own variables.** Names are shared with Clikgate; values stay on this device and are never sent to
  Clikgate. `ClikgateMessages.setLocalVariables(_:)` reports names and descriptions (only when they change);
  `ClikgateMessages.onMessageValues(_:)` (with a reply, or `async`) gives the values just before a message is
  drawn, within 300 ms, else the fallbacks show. Messages write them `{{first_name}}` or `{{first_name|there}}`,
  and Clikgate's own values the same way.
- **Tablets.** Messages can be meant for phones or tablets (a screen at least 600 points on its shorter side).
- **Any block can take a tap** (layout version 2; the manifest call says `Clikgate-Layout-Schema: 2`). A tap on the
  whole message is reported with `button_id` `message`, and VoiceOver reads such a message as one button named
  by its label.
- **Preview on my phone** sends whether the device is a phone or a tablet and which way it is held, and for a
  story the checks of each part. Pairing can be "Pair and show my values", so previews picture your app's own
  values instead of grey boxes.
- **Size.** With stories, the app's own variables, tap areas and wide-screen columns, Clikgate Engage adds 699.7 KB to
  an app that has the Clikgate SDK (measured on its own, `-Osize`); the build holds it under 700 KB.
- **Dark mode keeps buttons readable.** A primary colour given for light mode only also serves dark mode, and now
  the text on it goes with it: dark mode takes the light on-primary colour unless the app gives a dark primary or a
  dark on-primary (the neutral dark on-primary, made for the neutral dark primary, read at 3.6:1 on a brand green).
- **Updates without an app restart:** in the foreground the add-on asks Clikgate whether anything changed (a few
  hundred bytes) on return to the front, on reconnect and every `checkInterval` seconds
  (`ClikgateMessages.configure(checkInterval:)`: 180 by default, 60 to 900, clamped with a debug log line), and
  fetches the messages only when something did, after a random wait of up to 30 seconds. Clikgate can only lengthen
  the interval; Low Data Mode makes it at least 600 seconds; a turn is skipped after other Clikgate traffic within
  the interval, never twice in a row; nothing runs in the background; at most 60 checks an hour; failures wait 60 seconds, doubling up
  to 15 minutes. The fixed 5-minute refresh, and every 30 seconds on a paired phone, are gone: a paired phone waits
  for its previews only while the dashboard has a preview session open. A preview stays in its place while it is
  listed, and a preview pop-up opens only when the dashboard asks for it now.
- The version check asks for the whole answer each time (Clikgate's minimum and time with it), keeps asking for a
  changed list until it has it (its own waits of 60 to 900 seconds, at most 30 such asks an hour, also when the
  random wait was given up), never waits less than Low Data Mode's 600 seconds or Clikgate's minimum after a failure
  (nor, after a check that worked, on a reconnect), takes a minimum only as a whole number of seconds up to an hour, counts time asleep, and judges a
  message's schedule by the phone's clock and Clikgate's, both. An app with no signing key for its key mode makes
  no calls.
- **In-app messages**, in a separate add-on, **Clikgate Engage 1.0.0** (SPM product `ClikgateEngage` of this package,
  `pod 'ClikgateEngage'`; `import ClikgateMessages`), installed on top of the Clikgate SDK, which stays exactly as it
  is (the Engage helpers included). It works with Clikgate SDK 2.1.8 or later, before 3.0 (CocoaPods holds apps to
  that range; with SPM both come from one package version). As a binary it is `ClikgateMessages.xcframework`, next to
  `Clikgate.xcframework` and `ClikgateEngage.xcframework`. Messages your marketing team creates in
  Clikgate and the app draws natively, in its own font and colours, light and dark. Inline banners, cards and
  carousels in named places (`ClikgatePlace("home_top")` in SwiftUI, `ClikgatePlaceView(key:)` in UIKit; an empty
  place takes no space), and bottom sheets, dialogs and full-screen messages over the app (`.clikgateMessages()` or
  `ClikgateMessages.attach()`). Setup: `ClikgateMessages.setTheme(_:)`, screen names (`.clikgateScreen(_:)`,
  `ClikgateMessages.setScreen(_:)`), `onOpenPath`, `registerAction`, `registerPaths`, `checkSetup`. Languages are read
  from the app's localizations; `configure(languages:language:)` and `setLanguage(_:)` override them.
- Nothing runs until the organisation publishes its first message (no downloads or drawing; one small check per
  app launch, in the foreground, wakes the add-on as soon as a first message is published), and
  `ClikgateMessages.setEnabled(false)` or `ClikgateInAppMessagesEnabled = NO` in Info.plist switch it off.
- **Preview on my phone** in a test build and in the app from the App Store, with no code in the app: the
  dashboard's QR code is a Clikgate link, which the SDK takes like any link the app forwards. After the app came
  to the front the add-on asks the SDK which link brought the person, and for a pairing link the phone asks first
  ("Pair this phone to preview drafts?", with the app's name and what pairing does). A link never pairs a phone by
  itself; one link is asked about once. `ClikgateMessages.pair(code:completion:)` takes a code typed or scanned
  on the app's own screen and `pair(link:completion:)` a pairing code that came as a link (`clikgate-pair:<code>`):
  both ask the same question first and pair on yes, never in an app that switched messages off or has no signing
  keys, and a pairing is written to the phone at once. `unpair()` ends a pairing: the phone forgets its
  preview ID, a preview on screen leaves and Clikgate is told. The phone makes its own preview ID for each
  pairing, sends it with its model, and keeps it, so it stays a preview phone when the app is opened again (for
  90 days after it was paired or last shown a preview). A preview is signed by
  the organisation for one phone (test key in a test build; live key and at most 30 minutes in the store's app):
  only that phone shows it, never at or after its end, and it is never counted. "Show now" and starting the limits
  again are for a paired test phone only. A tap on a preview is not kept in the limits of the published message.
  Also `clearCache()` (with a test SDK key only) and `isDebugLogEnabled` (debug builds).
- A button's page is opened by the path of its signed address: `/wallet/fund`, the same page written as an `https`
  address (opened as the path after its host), or a link on the app's own URL scheme. The SDK keeps no list of hosts
  for this, resolves no link and asks nobody where an address leads. When the app listed its paths
  (`registerPaths`), a path that isn't among them opens the button's fallback. A listed path may be a pattern, as
  the dashboard reads it: `/product/:id` or `/product/{id}` (any one segment), `/help/*` (whatever follows).
- Values that fill placeholders are accepted by fixed tables that every Clikgate SDK shares (letters of one script,
  no web address, no word like PIN or password however it is spelled, amounts with a currency), so a value gets
  the same answer on every phone. A first name holds no digit; a campaign's or a partner's name at most two, or
  one year. A full stop only ends one letter or a short form like `Ltd.`, or stands inside a number. A sign
  between two letters is read as the letter it is drawn as (`P!N`). A campaign's or a partner's name holds no
  word that asks the reader to do something and none for a way to reach somebody. Placeholders are filled in one
  pass (the value, else the message's own words in the language shown, else in its default language), and a value
  that came with delivery is drawn as a piece of its own, between U+2068 and U+2069.
- An action registered after the first list of messages was read (`registerAction`) lets the messages that were
  waiting for it show.
- Messages are laid out by the layout rules every Clikgate renderer and the dashboard's preview share, and the
  renderer passes their whole shared conformance suite: text is cleaned the same way (line separators start a line,
  a tab is a space, other control characters are dropped) and breaks only at the written list of break spaces, a
  long word between whole letters with their marks, joined emoji and flags (the invisible direction
  marks a value is drawn between take no width and are never a place to break); the text size runs from 1× (Match my app
  up to 2×, custom designs up to the organisation's cap); a custom design is never drawn wider than 480 points and
  is centred on a wider screen; a sheet is as wide as the screen; labels are centred unless they set their own
  alignment; a pop-up taller than the screen scrolls; countdown digits stay on one line in fixed-width figures,
  drawn smaller when they don't fit; a progress bar fills from the start side. A message over the shared limits
  is not shown: a frame over 4,000 units tall, a block of more than 200 lines or 2,000 characters, a box beyond
  −360 to 4,360 units, a picture without pixels, a heading, text, badge or button without words (a caption
  without words is simply empty), and a layout the API refuses.
- Every paragraph of a text is set from its first letter, whatever the direction of the app, the phone or the
  language: from the right when it is a right-to-left one. A value filled into a text is passed over for that,
  and stays a piece of its own on both lines when a line's end cuts it.
- What is touched is at least 44 points across, with no box moved: a small button, a button on a scaled-down
  design, a button at the edge of its message (also past the edge of its place), a message that is tapped as a
  whole, the close button.
- A web address is read as it is signed, in the narrow written form the organisation's signer checks: `https://`,
  a host in small letters with no port, no user name and no dot after it, a path without empty or dot segments,
  parameters with each name once, a fragment, all in printable ASCII. A placeholder stands only in a parameter's
  value, and is filled in after the address was read.
- A list of more than 200 messages is refused whole, and the last list stays. When the file that holds the
  revoked keys and the newest versions can't be read, nothing the phone kept is shown until a list from the
  network has been checked, and that list is asked for whole. A list names a message once: a second entry with
  the same id is left out.
- A place shows a message that changed (another version or variant of it) where it is, in the same showing. A
  pop-up that is open is never changed under the person: it keeps its version and the new one shows the next time,
  and one that was still being made ready is put up in the version the list has. It closes when the list that
  brought the new version also revoked a key. When what the signing check must remember can't be written, the
  list the phone kept is deleted, so the next launch shows nothing old.
- A pop-up closes by itself when the next list no longer has its message (withdrawn, paused, or signed by a key
  that was revoked), and is not put up when that happens while it is being made ready. A pop-up whose countdown
  hides at its end is drawn again without it, and a pop-up keeps the app's own light or dark when the app sets
  one for itself. The moment of the app's opening waits for a host that has none of its screens up yet, and a
  goal's moment that came while nothing could show comes again with the next list.
- A picture is counted in the memory budget as large as it is in memory at the size it is decoded to, before any
  pixel is decoded: eight bytes a pixel for a file with more than eight bits a channel.
- A carousel doesn't move by itself while an assistive technology has its focus on something in the app. Its dots
  follow light and dark. A countdown is read to screen readers as its caption and the time left in words.
- Every font weight is drawn with the app font's own file of that weight (a variable font is set to it); a weight
  the font doesn't have uses the nearest one it has, by the rule the dashboard's previews follow. Web buttons open
  the system's in-app browser, or the phone's browser when the message says so.
- **Every message carries your organisation's own signature.** `ClikgateMessages.configure(signingKeys:)` gives the
  app your organisation's public keys (`cgpk_live_…`, `cgpk_backup_…`, `cgpk_test_…`; Ed25519 or ECDSA P-256, up
  to eight). A message is shown only when one of them signed it, for this app, this mode and this time, and when
  it isn't older than a version the phone has seen; everything it says, shows and opens (layout, words, image
  checksums, link destinations, schedule) comes from the signed text. A revocation notice signed with the backup
  key retires the live key on the phone for good. A message that fails is left out and reported as
  `signature_invalid`. Without keys no message is asked for or shown. There is no key of Clikgate's to trust: the
  list of messages itself is no longer signed, and no keys are fetched.
- Values that fill placeholders are accepted only in the shape of their placeholder (a name, an amount); otherwise
  the message's own signed words are used, and a message with a placeholder that has neither is not shown. In an
  address, and in a custom action's values, a value is always percent-encoded as one piece.
- `{goal_progress}` is counted on the phone ("2 of 3", in the language shown) from the message's goals and the goals
  the person has reached; it is never taken from the server.
- "Show now", previews and a reset of limits are obeyed only by a test phone paired with the dashboard.
- **Previews report back.** On a test phone paired with the dashboard, a previewed message sends the dashboard a
  picture of the message alone (never the rest of the screen) with three checks (it
  fits, no text is cut off, every image is drawn) and the phone's model, system version, screen width, light or
  dark, text size and language. Each look is sent once; a message changed in the dashboard since is fetched again.
  Never with a live key.
- Screen readers hear the carousel's "Slide 2 of 4" and the close button in French, Hausa, Igbo,
  Yoruba and Nigerian Pidgin as well as English, as on Android.
- A pop-up message isn't shown when the person moved to a quiet screen while it was being prepared; a message for
  people who opened the app from a link then waits for the next screen that isn't quiet.
- A SwiftUI place (`ClikgatePlace`) no longer publishes a change while SwiftUI is making its view, and is given
  the height a carousel takes with its dots, so it doesn't grow a moment after it appears.
- The words of a message opened from a link now take the link's own values (the partner's name, for example).
- A view is counted once each time a message shows, after a full second with at least half of it visible. Drawing
  it again (a rotation, a new width, another language or theme) or swiping back to a carousel slide never counts
  again; a slide swiped past in under a second, a message that is still arriving and a banner under a pop-up
  message don't count.
- Message calls carry the SDK key, the SDK version and the installation ID only, never the identity token given to
  `identifyUser`.
- A message that fails is hidden at once and taken out without disturbing the screen's own layout; a pop-up message
  that is leaving always goes, whatever becomes of its animation.
- A message for people who opened the app from a link shows only in that visit, while the server's time for it
  lasts (counted on the phone from the server's answer). A place that shows several messages as one carousel shows
  each message's image in the language chosen for it.
- No new permissions, no web views in the app's process, no third-party image libraries. The core SDK is unchanged.

## 2.1.8: Default referral programme, "already referred"

- `ClikgateEngage.referrals.myLink(programId:)` never makes the app wait, even the first time:
  `Clikgate.shared.identifyUser` now brings the signed-in customer's referral links with its answer (servers that
  send them) and they are saved on the phone, under each programme ID and, for the default programme, under the key
  `createLink()` without a programme ID uses. A `myLink` call made while that identify is on its way waits for it
  instead of sending a request of its own, and only one identify is ever on its way at a time. A link that still
  isn't saved, and the background refresh (at most once a minute), use the lighter link read without counts. With a
  verified identity, the identify answer replaces the saved links, so links removed on the server go away; an answer
  for an unverified identity only adds links. `createLink` with a saved link answers at once and refreshes it the
  same way (a read, at most once a minute). `myStats` is unchanged.
- `ClikgateEngage.referrals.createLink(programId:displayName:)` takes an optional `programId` (async and completion).
  Without it, the link is for the app's default referral programme, or the organisation's default when the app has
  none of its own, so an app can share referral links with no programme ID in its code. That link is saved on the
  phone under its own key and never mixed with the link of a programme named by ID. `myStats` and `myLink` still need
  a `programId`: the stats read names one programme.
- New error codes `ClikgateError.noDestination` (409: the organisation has no website or app yet, so a link has
  nowhere to send people) and `ClikgateError.planFeatureUnavailable` (403: the organisation's plan doesn't include
  referrals; `feature` is `referrals`). `program_not_found` when there is no default programme.
- `ClikgateReferral` has `winningReferralId` and `isAlreadyReferred`. A new user is credited in one programme only: a
  later link or code from another programme is recorded as `already_referred` (final, never qualifies).
  `referrals.applyCode` returns it as a `ClikgateReferral` with that status (not an error), and `referredBy`, the
  deferred deep link and attribution carry it too, so the app can say "You were already invited by someone else".
  Typing a code twice in the same programme is still the `already_referred` error. Nothing removed or renamed.

## 2.1.7: myStats without waiting, new myLink

- `ClikgateEngage.referrals.myStats` no longer waits for a pending `identifyUser` round trip (or fails with
  `install_pending` before the first install): when a customer ID and identity token are stored it is sent at once
  with the `Clikgate-Customer-User-Id` header (percent-encoded UTF-8) and the server answers from the token. Without
  a token it works as before. If the server answers `installation_unknown` or `not_identified` (an older server, or
  the install still on its way) it is retried once the old way. Other Engage calls are unchanged.
- New `ClikgateEngage.referrals.myLink(programId:)` (async and completion): the user's code and share links
  (`ClikgateReferralLink`), returned at once from the phone after the first time, with no network and no waiting,
  then refreshed in the background at most once a minute. Use it for share buttons; `myStats` has the live counts.
  The first time (nothing saved yet) it reads the stats once and saves the link; `myStats` saves it too. Links are
  kept per signed-in customer. `not_identified` before `identifyUser`, at once.
- SPI for the Flutter and React Native plugins: `requestContext(wait:)` (default `true`, as before). Nothing removed
  or renamed.

## 2.1.6: Installation header, one installation ID per app

- New `Clikgate.shared.installationHeader()` (async, never throws): the `Clikgate-Installation` header for your own
  server, value `<app ID>:<installation ID>`, so the server knows which Clikgate app is calling without mapping
  platforms to app IDs. Send it with the sign-in request and signed-in requests to your own server only, over HTTPS.
  `nil` in the same cases as `installationId()` (tracking off, consent denied or not given yet where required,
  deep-link-only mode), while the app ID isn't known yet, and before `configure`. Waits a few seconds at most for the
  first config, never on the main thread; offline it uses the cached one.
- The Keychain items are now named after the bundle identifier (`com.clikgate.installation-id.<bundle ID>`). Two apps
  of the same team that share a Keychain access group could read the same item before and so get the same
  installation ID; now each app has its own. The item without a bundle identifier written by earlier versions is
  ignored and left in place (apps with an earlier SDK keep using it). Still kept after the app is deleted
  (reinstall detection), AfterFirstUnlock and never synchronised to iCloud; the device marker stays ThisDeviceOnly.
- Nothing removed or renamed.

## 2.1.3: Package contact

- The package contact is now dev@clikgate.com. Code comments tidied. No behaviour change.

## 2.1.2: Free plan link domain is ciz.ng

- The Free plan's shared link domain is now `ciz.ng` (it was `clk.ng`, which Clikgate never put live). Links on
  `ciz.ng` that aren't this app's open in the browser, the same as `ciz.to` and `dev.ciz.to`.
  Nothing else changes.

## 2.1.1 (unreleased): Existing users

- **Existing users.** The first `/install` now says how and when the app arrived on the phone, so
  Clikgate can tell people who had the app before your first release with Clikgate ("existing users, now tracked")
  from new installs. Existing users are never attributed and don't count as installs; their goals, uninstalls,
  identify, referrals as referrers and deep links work as before.
  - Sent: `install_channel` (`app_store`, `testflight`, `xcode`, from the receipt URL and the embedded profile),
    `platform_installed_at` (the creation date of the app's Documents directory, rounded down to the hour) and
    `device_time`. Opted out or attribution consent denied: only `installed_before_start`, never the dates.
  - Restores: a second Keychain item (`AfterFirstUnlockThisDeviceOnly`) is written next to the installation ID. When
    only the restored installation-ID item comes back (iCloud / encrypted restore, Quick Start), `/install` sends
    `keychain_restored_from_other_device: true` and the installation counts as a new phone, not a reinstall.
  - Privacy manifest: `NSPrivacyAccessedAPICategoryFileTimestamp` with reason `C617.1`.
- **Added:** Apple's signed app record (`AppTransaction.shared`, iOS 16+), sent once with `POST /v1/sdk/app-record`
  after the install, only while referrals are on (it's used only to block existing users from being referred). Tried
  at the install and the next launch, then never again; never `AppTransaction.refresh()` (which can ask the person to
  sign in).
- **Added:** `ClikgateOptions(existingUser:)` (a hint; with no readable install date it also skips the pasteboard and
  the AdServices token) and `debugPlatformInstalledAt` (Xcode builds with a test key only).
- **Added:** `ClikgateAttribution.isExistingUser` (`status` stays `.organic`, so no new enum case) and
  `ClikgateError.existingUser` / `isExistingUser` for `applyCode` from an existing user's installation.
- **Added (Engage):** the signed-in customer's referral links are prepared after `identifyUser()` and saved on the
  phone (`links.json`, owner hashed); `createLink` answers with the saved link at once, even offline, and refreshes it.
- **Changed:** a wait in the error body (`retry_after_ms`) wins over `Retry-After`, plus up to 25 % random extra.
- Size (-Osize): core 407.4 KB (< 410 KB), Engage 94.7 KB (< 95 KB).

## 2.1.0 (unreleased): Engage is part of the SDK

- **The Engage add-on is merged into the SDK.** The `Clikgate` Swift package product now contains both modules,
  `Clikgate` and `ClikgateEngage` (`import ClikgateEngage` for referral links and stats, leaderboards, promo codes and
  share helpers); there is no separate `ClikgateEngage` product. The pod is one pod with no subspecs (no
  `Clikgate/Engage`); with CocoaPods Engage stays part of `import Clikgate`. APIs are unchanged.
- **Added:** `/install` sends `pasteboard_outcome` when the clipboard deferred-link flow runs (`token_found`,
  `no_link`, `no_token`, `denied`, `paste_control`), so the dashboard can show the app's iPhone match rate. It
  describes the paste step, never the pasteboard contents; it's kept on the device so a retried `/install`
  sends the same value, and isn't sent with `pasteboardMode` `.off`, the dashboard setting off, or when the
  user opted out or denied consent. No public API change. Guide: https://clikgate.com/docs/deferred-deep-links-iphone
- **Added:** `ClikgateOptions.automaticPushToken` (default `true`). While uninstall tracking is on in the dashboard,
  tracking isn't opted out, the SDK version isn't blocked and consent allows it, the SDK calls
  `UIApplication.registerForRemoteNotifications()` once per launch (also after consent or opt-in becomes allowed), so
  installs whose users never allow notifications are still checked. It never asks for permission and shows nothing.
  The app keeps the one `setPushToken(deviceToken:)` forward line; a manual token always wins. Logs once at debug
  when it registers, and warns on the next launch if no token arrived (missing forward line or Push Notifications
  capability). Side effect: other push tools in the app also get the token. `false` restores the previous behaviour.
- Size: core 389.0 KB (-Osize; 386.3 KB before automaticPushToken, 385.4 KB before pasteboard_outcome; ceiling 410 KB).

## 2.0.0 (unreleased): one method, `goal()`; installation ID

**Breaking: `track()` was removed in favour of `goal()`.** `goal()` is now the only method for anything that happens in the app; names arrive in the dashboard's "Seen from your app and website" and count once they are ticked. This is the first public release: nothing was published before, so no public version ever had `track()`. It also carries every unreleased section below.

- **Requires Xcode 26 or newer to build** (App Store submissions need the iOS 26 SDK). Devices from iOS 13 are still supported.
- **Removed:** `Clikgate.shared.track(_:revenue:properties:completion:)` and `ClikgateMoney`. `goal()` is the only method for what happens in the app. Names arrive in the dashboard's "Seen from your app and website" and count once they are ticked.
- **Removed:** the app-event call and its queue path. App events left in the persisted queue by an earlier development build are dropped on the next flush, without a network call.
- **Removed:** SKAdNetwork / AdAttributionKit conversion-value updates on the device and the `conversion_value_schema` config. The SDK no longer imports StoreKit or AdAttributionKit.
- **Removed:** `ClikgateFirebaseForwardingOptions.mirrorEvents` and `eventNameMap`. Attribution forwarding to Firebase is unchanged.
- **Added:** `ClikgateGoalStatus.received`: stored, not counted (`not_counted_yet`, `goal_archived`). A success: never retried.
- **Added:** `try await Clikgate.shared.installationId()` (and a completion form) for identity Path B. Nil when tracking is off. Guide: https://clikgate.com/docs/identify-users
- **Added:** the reason `unknown_goal` (`.refused`) for a name that isn't set up as a goal while the organisation accepts only set-up goals, and `.refused` / `goal_archived` for an archived goal there. Both are final: dropped from the queue, never retried. Debug builds log "Goal `{name}` isn't set up in Clikgate" with the goal name only. A whole-request `422` answered as `{status: "refused", reason}` is refused with that reason. The SDK never checks names itself. No public API change.
- A blocked SDK version's default calls no longer list `events`; goals go only when the server lists `goals`.
- **Changed:** `identifyUser()` with an identity token that doesn't verify: the server now answers 200 with `verified: false` and a `reason` (`expired`, `bad_signature`, `secret_rotated`, `no_secret_set`, `not_yet_valid`). The SDK keeps the customer ID (unverified) and logs a warning naming the reason in plain words, e.g. "identifyUser: the identity token did not verify (expired); the customer ID is kept but not verified". The new fields are optional: an older server's `422 identity_invalid` is still handled. Referral calls refused with `403 identity_expired` (or `422 identity_invalid`) return that error and log a warning to get a new token. The token, the identity secret and the customer ID are never logged. No public API change (`identifyUser()` returns nothing).
- Size: core 385.3 KB after the identity-token change (382.6 KB before; was 407.6 KB; ceiling 410 KB).

## 1.5.1 (unreleased): one tap is one click, X click ids

Nothing has been published yet: this patch also carries everything under "Unreleased" below.

- **One tap is one click.** When the first launch's link already matched on `/install` (the answer says
  `status: "matched"`), the SDK no longer sends the same URL to `/resolve`, which recorded a second click for the
  same tap. Without a deep link in that answer, the SDK now resolves by the click the install recorded (`click_id`), or delivers the link locally when attribution is off.
- **Opens by people who already have your app.** Confirmed and tested: direct Universal Link opens send the URL as opened,
  opens after the redirect carry its `cg_click_id` unchanged, and every call carries the installation ID, so
  Clikgate can tell existing-user opens apart (they aren't counted as clicks, up to your plan's allowance).
- **X `twclid`** in Clikgate links reaches Clikgate unchanged, like LinkedIn `li_fat_id` (tests added).
- No API change.

## Unreleased: one `goal()` method, Payment goals

### Deep link check for "See it live" (test mode and the debug view)
- When the SDK hands a Clikgate deep link to the app, it now reports the path it handled with `POST /v1/sdk/deeplink-handled` (`deeplink_handled`), so the dashboard's "See it live" check can tick "Deep link opened the right screen". Only with a test SDK key (`cg_sdk_test_…`) or while the dashboard's debug view is open for the app (the server says so on the `/resolve` or `/install` answer); never in normal live use.
- Path only: the query and fragment are removed, and every path segment that looks like an ID (numbers, UUIDs, long hex or base64-like tokens, codes), an email address or a phone number is replaced with `:id` on the device. Your `onDeepLink` result is unchanged.
- A call of its own: never queued with events, never an app event, never counted or metered; one retry, then dropped. Nothing is sent while consent is pending or denied, after opt-out, or for password-protected or blocked links. No API change.
- Size: core 407.0 KB (was 403.9 KB; ceiling 410 KB). The path check works on UTF-8 bytes without allocations: a `String`/`Character` version cost 7.6 KB and went over the ceiling.

### Apple Ads token at send time; LinkedIn and Snap click ids
- The AdServices token (`apple_search_ads`, iOS 14.3+) is now requested when the install is sent, so after the consent grant when consent is required, instead of on the first launch. A new token is requested when 24 hours have passed since it was fetched (long retries). It is kept in memory only and never written to the SDK's storage; a token stored by an earlier build is dropped. It isn't requested when attribution consent is denied.
- With identity-check consent the install also carries the IDFV when Apple Ads is on, so Clikgate can link an Apple Ads redownload to the earlier install.
- LinkedIn `li_fat_id` and Snap `ScCid` in Clikgate links reach Clikgate unchanged in the launch / resolved URL (tests added; no API change).
- Size: core about +0.5 KB (estimate, not measured in this change; was 402.1 KB, ceiling 410 KB).

### Password and country-restricted links on app opens
- A Universal Link no longer skips the link's gates: `/resolve` answers `password_required` (the SDK opens the password page in Safari with `UIApplication.open`, at most once per URL per 30 s, and delivers nothing) or `blocked` (`onDeepLink` gets a result with the new `ClikgateDeepLinkResult.blockMessage` and no path, click or link; show the text, don't route). A/B tests: the server picks the version; its path arrives as usual. A gated answer never hands over a destination, deferred or direct.
- An `/install` answer whose `status` is `password_required` or `blocked` never delivers its deep link; the launch URL is resolved as before and gets the gate's answer.
- Size: core 402.1 KB (was 409.7 KB): the JSON readers are no longer inlined at every call site (no behaviour change).

### identifyUser() replaces identify(); goals take a label
- **Breaking:** `identify()` is removed. `Clikgate.shared.identifyUser(label:customerId:identityToken:)` takes an optional `label` (what your team sees instead of the click ID; 1-80 characters, `""` clears it; Growth and up), `customerId` (leave it out to keep the stored one; null clears it) and `identityToken`. With nothing to send it does nothing.
- `goal()` takes `label` too. `isFirst` is unchanged.
- Private mode: the customer ID and token are dropped on the device as before; labels are sent only when the organisation allows labels in private mode (config `allow_labels`), else dropped with one debug warning. A `label_ignored: "plan"` answer logs one debug warning.
- Size: core stays under its 410 KB ceiling (409.7 KB) after trimming (shorter log messages, a smaller provisioning-profile and device-model reader, no Mirror). Removed with it: the deprecated `ClikgateMoney(amountMinor:currency:)` (use `ofMinor`) and the Objective-C names of `isFeatureEnabled`, `setTrackingEnabled` and `sdkVersion`; `identify` had an Objective-C name, `identifyUser` has none.

### Share a link, a version per app (Engage)
- `ClikgateEngage.share.link(...)` and `share.referralLink(...)`: the share menu (or one app) with a Clikgate link; each app gets its own version of the link (a short ending so Clikgate knows where you shared it), other apps the plain link, and the share is recorded with `POST /v1/share-events` (no personal data). `ShareApp` names the apps. Referral links keep the code; `shareUrls` takes the API's `share_urls`. `UIActivityItemSource` per activity type; the completion handler records the app. `ClikgateReferralLink` gains a public initializer. Engage size budget 80 → 95 KB; core unchanged (409.4 KB).

Breaking against the unreleased 1.5.0 API. No version is published yet, so this ships in the next release
(1.5.0 if it is still unpublished then; otherwise a new minor version, 1.6.0).

- **Breaking:** `Clikgate.shared.payment(...)` is removed (it was never released). A website or app reports a
  payment with `goal()` on a goal whose kind is *Payment*; the kind is set in the dashboard, never in the call.
- `goal(_:value:currency:reference:provider:isFirst:completion:)` takes `provider: ClikgateProvider?` and its
  completion now receives a `ClikgateGoalResult` (`status: ClikgateGoalStatus` `.counted` / `.waiting` /
  `.refused`, `reason`, `goalKind: ClikgateGoalKind?`, `valueIgnored`) once Clikgate answers, instead of a
  `ClikgateError?`. Invalid input is refused at once with reason `invalid_argument`; `not_configured`,
  `opted_out`, `consent_denied`, `feature_disabled` and `sdk_version_blocked` are the other local reasons. A
  final `4xx` is refused with the error code as the reason. Example:
  `Clikgate.shared.goal("purchase", reference: "T123456", provider: .paystack)`.
- The wrapper variant is `goal(_:decimalString:currency:reference:providerKey:isFirst:completion:)`; a malformed
  provider key is refused (`invalid_argument`).
- `ClikgateProvider`: the payment providers Clikgate knew at release (`.paystack`, `.flutterwave`, `.mtnMomo`, …),
  generated from the committed provider list, plus `ClikgateProvider.fromString(_:)` for providers
  added later (the server checks them).
- With a test SDK key (`cg_sdk_test_…`) the SDK logs one line when a Payment goal is waiting for its
  confirmation ("purchase is a Payment goal: waiting for confirmation"), ending "; its value was ignored" when a
  value was sent.
- A second call with the same key and reference while the first is still queued completes at once with
  `.waiting`, reason `already_queued` (the first call gets the server's answer).
- To stay within the 410 KB size budget, the debug log of a retried request no longer prints the wait to a
  tenth of a second, and two long warnings are shorter.
- Payment goals go to `POST /v1/sdk/goals` with `provider` and `reference`; `/v1/sdk/payments` and the
  `payments` version-policy call are gone. Queueing, retries and idempotency are unchanged.
- Published sources no longer carry internal notes or references; the consent policy source file was renamed to `ConsentPolicy.swift`.

## 1.5.0 (unreleased): consistency fixes

- Core size budget raised from 400 KB to 410 KB; core `-Osize` is 400.8 KB.

### Deep links on every plan
- **Deep-link-only mode** (Free, Starter, or an app with attribution switched off: `/config` says
  `app_attribution: false`, `deep_linking: true`): `goal()` and `track()` log one "attribution is switched off" warning per
  launch and do nothing: nothing is queued or sent, and no error is returned. Direct and deferred deep links work
  as before.
- `/events` and `/goals` answering `200 {"accepted": false, "reason": "feature_disabled", "feature": "app_attribution"}`
  (the config was still cached as "on"): the batch is dropped, never retried, `app_attribution` reads as off until the
  next config fetch (which is refreshed straight away), and the rest of the queue is dropped without a call.
- `/install` in deep-link-only mode always has organic attribution; at the monthly deferred deep link cap
  `deep_link` is `null`. That is the normal "no deferred link" result: the app opens its home screen, nothing errors
  or retries.
- `isFeatureEnabled("deep_linking")`: on before the first config fetch and on older servers (catalogue default).
- Contract: fixtures `config_response_deep_link_only`, `events_response_feature_disabled`,
  `goals_response_feature_disabled`, `install_response_deep_link_only`, `install_response_deferred_cap`.
  Tests: `DeepLinkOnlyTests`.

### Added
- `ClikgateMoney.ofMinor(_:currency:)`: the money helper name used on every platform.
  `ClikgateMoney(amountMinor:currency:)` stays as a deprecated alias.

### Changed
- **Install consent:** `/install` no longer sends `consent.tracking_allowed`. The opted-out first
  install sends every consent purpose `denied` instead of `tracking_allowed: false`; the app's own consent
  values go through `/consent` once tracking is back on.

### Checked, already in place
- `Clikgate.shared.goal(...)` is the iOS goal call.
- Goals use `/v1/sdk/goals` with one random `Idempotency-Key` per request, reused by its retries.
- `pasteboardMode` defaults to `.off`; no trophy, challenge or progress API in core or Engage.

### Tests
`ReferralAndOptOutTests` (opted-out install consent), `ConsentAndVersionPolicyTests` / `LifecycleTests` (no
`tracking_allowed`), `GoalsTests` (key reused across retries, a new key per call), `EventQueueTests`
(`ofMinor`).

## 1.4.0 (unreleased): shared-domain browser fallback

### Added
- **Shared platform domains** `ciz.to`, `ciz.ng`, `dev.ciz.to` (one constant, `SharedDomains` in
  `Internal/Rules.swift`, tested against `shared/fixtures/shared_link_domains.json`). When `/resolve` answers
  `matched: false` for an `http(s)` link on one of them (another organisation's link that opened the app), the
  SDK presents it in an **`SFSafariViewController`** over the key window's top view controller. Never
  `UIApplication.open(_:)` (Safari would hand the Universal Link straight back to the app). `onDeepLink`
  isn't called.
- `Clikgate.browserHandoffNotification` (`Notification.Name("ClikgateBrowserHandoff")`), posted on the main
  thread after the browser was shown; `object` is the link's `URL`. Not buffered: observe it early.
- `ClikgateOptions.platformDomainBrowserFallback` (default `true`; `false` = the 1.3.0 behaviour).
- Links `SafariServices` (system framework; added to the podspec's frameworks).

### Unchanged
Custom domains, matched links, consent buffering / blocked versions, silent re-resolves after a consent grant.
A first-launch launch URL was already re-resolved after `/install` when unmatched, so the fallback applies there.

### Size
Core `-Osize` 394.7 KB → 398.3 KB (budget 400 KB); Engage unchanged at 75.6 KB.

### Tests
`SharedDomainFallbackTests` (8): list = fixture; shared + unmatched → browser + notification, no deep link;
custom + unmatched unchanged; shared + matched delivered as before; option off; browser failure = no
notification; first-launch shared launch URL; public facade end to end.

## 1.3.0 (unreleased): goals and private mode

### Added
- **Goals**: `Clikgate.shared.goal(_:value: Decimal?, currency:reference:isFirst:completion:)` and, for
  the wrappers, `goal(_:decimalString:currency:reference:isFirst:completion:)`. Local validation as on Android
  (`invalid_argument` with `param`), errors to `completion` and the log (never the reference or the value). The
  value stays a `Decimal` and goes on the wire as a normalised decimal string. A missing reference becomes a
  UUIDv4. Goals share `events.json` (limits, consent buffering, opt-out, background flush) and go to
  `POST /v1/sdk/goals` in runs separate from events, in queue order; duplicate `(key, reference)` in the queue is
  ignored; per-item rejections, 422 and 404 (server without the route) drop, other failures retry. `click_id` =
  the latest matched deep link's click, else the attributed install's.
- **Private mode**: `private_mode` from `/config` (absent = off). When on, `identify` is dropped on the
  device (a pending one is discarded with the stored user id), `/events` items go without `properties`,
  `revenue_minor` and `currency`, and one warning per launch is logged in Debug builds (`#if DEBUG`). Goals are
  unaffected.
- Version policy: `goals` call name; a blocked SDK drops queued goals.

### Size
Core `-Osize` 384.4 KB → 394.7 KB (budget 400 KB); Engage unchanged at 75.6 KB. Kept small on purpose: the goal
item is stored as the wire JSON, goals reuse the single `/events` request site in `flush()`, and value
normalisation uses Foundation regular expressions (the first draft was 412 KB).

### Tests
`GoalsTests` (12, Mac Catalyst): decimal round trips, validation, facade errors and the contract item, wrapper
strings, install click id, events/goals ordering, idempotency + retries + persistence, rejected / 422 / 404
drops, consent buffering then grant and deny, config without `private_mode` = off, private mode dropping
identify and event properties/revenue (including a pending identify and events queued on an earlier launch).
129 tests in total (core + Engage).

## 1.2.0 (unreleased): trust and growth

### Privacy
iOS never uses probabilistic matching. Everything the SDK collected only for probabilistic
matching or as a device fingerprint is **removed**:
- **Screen size and scale** (`screen` `{w, h, scale}` from `UIScreen.nativeBounds` / `nativeScale`) is no
  longer read or sent on `/install`.
- **Jailbreak heuristics** (`is_rooted`, added in 1.1.0) are removed: the 11 jailbreak file-path probes
  (Cydia, Sileo, Zebra, MobileSubstrate, `/usr/libexec/cydia`, `/usr/sbin/sshd`, `/bin/bash`, `/etc/apt`,
  `/private/var/lib/apt/`, `/var/jb`, `/var/binpack`) and the write test outside the sandbox
  (`/private/clikgate-jb-probe.txt`). Identity checks now rely on App Attest and DeviceCheck instead.
- **The clipboard is off by default**: `ClikgateOptions.pasteboardMode` defaults to `.off` (was `.automatic`).
  Opt in with `.automatic` or `.pasteControlOnly`; the dashboard switch `pasteboard_matching` must also be on.
- Kept: `is_emulator` (compile-time Simulator flag), OS version, device model, locale, time zone (analytics),
  and the installation id. The only device identifier sent is the IDFV, and only for identity checks with
  consent (below).
- `PrivacyInfo.xcprivacy` unchanged: IDFV and the DeviceCheck token fall under the declared Device ID type; no
  required-reason API is used.

### Added
- **Consent**: `setConsent(analytics:attribution:adUserData:adPersonalization:)` (nil = unchanged),
  `getConsent()` → `ClikgateConsent` (purposes, `region`, `isRequired`), `setConsentRegion(_:)`;
  `ClikgateConsentState`. The `consent` object goes on every request body, the region hint on `/config`
  (`region_hint`). When consent is required (server mode, EEA/UK/CH by default) and `attribution` is unknown,
  the SDK buffers on the device (≤ 7 days, ≤ 1,000 events), sends nothing identifying (`/config` without the
  installation id), delivers links locally and resolves them silently after grant; grant flushes, deny drops
  (plus one anonymous `/install-ping` when the organisation enabled anonymous counts, or a `/consent` record
  after the install). New `/consent` record on every change. New error codes `consent_required`,
  `sdk_version_blocked`. All consent calls work before `configure`.
- **Google click ids**: `gclid` / `gbraid` / `wbraid` from Clikgate links on `/install`
  (`google_click_ids`), `/resolve` and the next `/open`.
- **Version policy**: `version_status` / `min_supported_version` / `latest_version` from `/config`;
  deprecated → one warning per launch; blocked → one error per launch, only the allowed calls, a minimal
  `/install`, filtered / stripped events, links delivered locally.
- **Identity checks**: Apple DeviceCheck token (`device_check_token`, on `/install` and every `/attest`)
  and IDFV (`idfv`), with identity-check consent and when `identity_checks` or App Attest is on. App Attest
  also needs that consent now.
- **Firebase forwarding**: `enableFirebaseForwarding(_:)` with `ClikgateFirebaseForwardingOptions`;
  Firebase Analytics detected at runtime (`NSClassFromString("FIRAnalytics")`, no dependency):
  `clikgate_attribution` once per install, `cg_first_source` / `cg_first_campaign`, optional event mirroring,
  `app_instance_id` on `/install` and on `/open` when it changes. Needs the server switch and `analytics`
  consent.
- **`attributionMetadata()`**: `cg_click_id` / `cg_link_id` for Paystack / Flutterwave metadata.
- **Google on-device conversion measurement**: `enableGoogleOnDeviceMeasurement()`; when the app links
  `GoogleAdsOnDeviceConversion`, the installation's aggregate conversion info goes with the first install
  (`google_on_device_measurement.odm_info`). Not sent when `adUserData` is denied.
- `ClikgateAttribution.source`, `medium`, `campaign`, `channel` (optional server fields).
- `ClikgateEngage` moves to 1.2.0 with the core (shared version; no Engage changes).

### Changed
- `ClikgateOptions.pasteboardMode` default `.automatic` → `.off` (see Privacy).
- Size (`-Osize`, all public API): core 296.8 KB → 384.3 KB (budget 400 KB); Engage 75.6 KB (unchanged).

## 1.1.0 (unreleased): fraud signals

### Added
- `/install` sends `is_rooted` (optional): jailbreak file-path checks (Cydia, Sileo, Zebra,
  MobileSubstrate, `sshd`, `bash`, `apt`, rootless `/var/jb`) and a write test outside the sandbox. No URL-scheme
  probing (nothing to add to `LSApplicationQueriesSchemes`), no required-reason API, no privacy-manifest
  change. Omitted on the Simulator, Mac Catalyst and iOS apps on Mac, and when tracking is disabled.
- `is_emulator` (Simulator, already sent) and `is_rooted` are hints for fraud scoring, not proof; they never
  block or fail the install.
- `ClikgateEngage` moves to 1.1.0 with the core (shared version; no Engage changes).

## Unreleased: Engage add-on split

### Connected domains (backend Part 3)
- `config.link_domains` (connected domains): optional in `/v1/sdk/config`; added to
  `ClikgateOptions.linkDomains` case-insensitively and cached with the config. Malformed values are
  ignored. A warning names each server domain missing from `linkDomains` (add `applinks:<domain>` to
  Associated Domains too).

### Breaking (core `Clikgate`)
- Removed from the core SDK:
  `referrals.createLink`, `referrals.myStats`, `referrals.shareToWhatsApp`, `referrals.shareSheet`,
  `Clikgate.shared.leaderboards` (`top`, `me`, `aroundMe`, `setOptOut`), `Clikgate.shared.codes.redeem`, and
  the models `ClikgateReferralLink`, `ClikgateReferralStats`, `ClikgateLeaderboard*`, `ClikgateMyRank`,
  `ClikgateRedemption`. The error-code constants used only by those calls (`shareUnavailable`,
  `leaderboardNotFound`, `periodNotFound`, `invalidSegment`, `codeExpired`, `codeDisabled`,
  `redemptionLimitReached`, `referrerNotFound`, `referralLinkLimit`, `clientLinkCreationDisabled`) moved to
  the Engage add-on (as `ClikgateError` extensions, so `ClikgateError.leaderboardNotFound` still compiles
  with Engage imported).
- Kept: `referrals.applyCode`, `referrals.referredBy`, `isFeatureEnabled`, and everything else.

### Added
- **`ClikgateEngage`** (SPM product / `Clikgate/Engage` pod subspec; the pod's default subspec is
  `Clikgate/Core`): `ClikgateEngage.referrals.createLink/myStats`, `ClikgateEngage.share.system/whatsApp`,
  `ClikgateEngage.leaderboards.top/me/aroundMe/setOptOut/hostedPageUrl`, `ClikgateEngage.codes.redeem`,
  `ClikgateEngage.clearCache()`; async and completion-handler variants. Rules: feature switch
  checked first (`feature_disabled` without network), `not_identified` before `identify`, 60 s in-memory read
  cache, at most one retry and only for network errors.
- `leaderboards.hostedPageUrl` (new): the signed hosted-page URL (`/me?embed=1` → `embed_url`).
  `ClikgateMyRank.embedUrl`.
- Core: internal `@_spi(ClikgateEngage)` request context (`ClikgateRequestContext`,
  `Clikgate.shared.requestContext()`, `reportServerError(code:feature:)`) used by Engage.
- `ios/scripts/check_api.sh` (public-API snapshots in `ios/api/`, core/Engage boundary and dependency
  check) and `ios/scripts/check_size.sh` (core < 400 KB, Engage < 80 KB).

### Changed
- Engage leaderboard / referral calls retry only network errors, once (they used to retry 5xx / 429 as
  well, up to 2 attempts).
- Engage models are no longer `Equatable` (code size); leaderboard period / rank timestamps expose
  `startsAtRaw`, `endsAtRaw`, `periodEndsAtRaw` publicly (they were wrapper SPI).

### Distribution and sample
- `scripts/build_xcframework.sh` also builds `ClikgateEngage.xcframework` (Engage code only; link it together
  with `Clikgate.xcframework`). The `ios-v*` release checks the Engage version against the tag too and attaches
  both XCFramework zips.
- Sample: product screen for `/products/…` deep links, referred-by banner at launch, identity-token field.

## 1.0.0
- First version: deep links, deferred deep links, attribution, events, identify, referrals, push tokens,
  opt-out, App Attest, SKAN / AdAttributionKit, Apple Search Ads, v3 feature switches, leaderboards, codes,
  WhatsApp share.
