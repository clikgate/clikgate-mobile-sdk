# Changelog — Clikgate Engage for Android

Clikgate Engage is the add-on for in-app messages: `com.clikgate:clikgate-engage`, next to the Clikgate SDK
(`com.clikgate:clikgate-android`), which it needs and never changes. It has its own versions. The Clikgate SDK's
changes are in [../CHANGELOG.md](../CHANGELOG.md).

## 1.3.0: rich push designs and guidance, two more add-ons

- **Rich push designs**, `com.clikgate:clikgate-engage-rich-push` (same version as Clikgate Engage): pushes your
  team designs in Clikgate (big image with up to three buttons, countdown, progress bar, carousel) drawn on the
  phone from a data push, each design checked against your organisation's signing keys first. Anything that fails
  shows the plain title and text. Pushes that clean up after themselves, both senders (Clikgate and your own
  server), events with ids only. Adds 45.0 KB in a native Android app after R8; the build holds it to 60 KB.
- **Guidance**, `com.clikgate:clikgate-engage-guidance` (same version as Clikgate Engage): tooltips, spotlights
  and coach-mark tours pointed at elements you mark with `clikgateAnchor("name")` (views and Jetpack Compose), or
  that a finder you add names (`ClikgateGuidance.addAnchorFinder`). Nothing is shown when the element isn't on
  screen (`anchor_not_found`). Adds 30.7 KB in a native Android app after R8; the build holds it to 70 KB.
- Clikgate Engage itself is unchanged by both: 1.3.0 is the same code as 1.2.0, released in the same version as
  Clikgate Engage for iOS 1.3.0. `com.clikgate:clikgate-engage-blocks` is 1.3.0 with it, unchanged otherwise.

## 1.2.0: Signed settings, ended messages stay ended

- **Signed settings.** Your organisation's limits, its quiet screens and words and its list of allowed web domains
  can be signed by your own signer, like a message. The app then uses the signed settings whole, and nothing
  unsigned can replace or widen them. When signed settings end, or their key is revoked, and no new ones have
  arrived, the app falls back to the lowest limits (1 message a day, 3 a week, 1 pop-up a session) until they do;
  it never goes back to unsigned limits. An app that has never received signed settings works as before, inside
  the limits below.
- **Ending a message is signed too.** When your team ends or archives a message, your signer signs a withdrawal
  notice for it. The app takes the notice in before it looks at any message and from then on refuses every version
  of that message up to the one that was ended, also when the message is offered again later without the notice.
  A version published afterwards shows as usual. Pausing makes no notice, so a pause can be undone.
- Both need a signer with the settings and withdrawal purposes (the server SDKs' signing module) and Clikgate API
  1.10.0 or later. Nothing to change in the app.
- **Limits the app holds by itself.** Whatever it is sent, the app accepts at most 50 messages a day, 200 a week
  and 5 pop-ups in a session. A message's own limit only narrows: one higher than your organisation's is not used.
- **The built-in quiet words** (login, pin, otp, password, payment) always apply; your organisation's quiet screens
  and words are added to them. Only signed settings can turn the built-in words off.
- **Taps through another app's window.** A touch that reaches a message through a window another app draws over
  it runs no button; it can still close the message. A touch that began as the message appeared does nothing.
- **Web pages.** A button opens a web page only on a real domain name of the allowed list (never an IP address or a
  single-word host).
- Some debug log lines are shorter.
- **Size.** In a native Android app that already has the Clikgate SDK, Clikgate Engage adds 359.9 KB after R8;
  the build holds a native app to 360 KB at most. The Question and Reveal blocks add 47.0 KB, held to 50 KB.
- Works with Clikgate SDK 2.3.0 and later, below 3.0.0: its dependency names 2.3.0, so Gradle brings an older
  Clikgate SDK up to it. `com.clikgate:clikgate-engage-blocks` is 1.2.0 with it, unchanged otherwise.

## 1.1.0: Questions and rewards

- **Questions and rewards, as an add-on of their own.** Two new blocks, drawn by a second package,
  `com.clikgate:clikgate-engage-blocks` (always the same version as Clikgate Engage). A **Question** asks up to
  three questions, one at a time: one choice, several choices, a rating of stars or faces, or a short answer.
  A **Reveal** hides a reward under a cover until it is tapped (flip, open, shine or burst; one short fade when the
  phone has animations off), and its **code** is copied with a tap. Add the package and call
  `ClikgateEngageBlocks.install()` once when the app starts. Only then does the app tell Clikgate it can draw the
  two blocks, and only then is it sent messages that hold one. An app without the package is never sent one, and
  nothing else about its messages changes; a message with a block that still reaches it is not shown, and reported
  as `block_not_drawn`. New events: `inapp_question_answered` (one a question, sent only at the final Submit),
  `inapp_reveal` (once per person and message) and `inapp_code_copied`. Answers are your customers' own words:
  they are never logged and never stored on the phone after they are sent. Both blocks work with a keyboard and
  with TalkBack. In a native Android app the blocks add 46.3 KB after R8; the build holds them to 50 KB at most.
- **Previews keep your app's values on the phone.** Pictures taken for a preview always cover the values your app fills
  in.
- **Dark mode keeps badges and buttons readable.** In dark mode the text on a badge or a filled button is now decided
  by what it sits on (the primary colour for a button, the accent for a badge): of the app's on-primary colour and the
  neutral dark one (`#0B1220`), the one with the better contrast there. A dark on-primary the app gives is used as
  given, and light mode is unchanged.
- **Size.** In a native Android app that already has the Clikgate SDK, Clikgate Engage adds 356.3 KB after R8; the
  build holds a native app to 360 KB at most. When its Compose layer is used it is 362.5 KB, and in an app made with
  React Native or Flutter 362.1 KB.
- Works with Clikgate SDK 2.1.8 and later, below 3.0.0, as 1.0.0 does.

## 1.0.0: In-app messages

- **Stories.** A place can show a row of up to 8 story circles: a ring in the theme's primary colour until a
  story is opened, grey after; unseen first, then by priority; named for screen readers ("Story: Offers, not
  seen"). A tap opens the story full screen: up to 10 parts, each 3 to 15 seconds, with progress bars, the app's
  name, the story's label and a close button, and next and back buttons when animations are off or a screen
  reader is on. A story with a trigger opens by itself and follows the pop-up limits and quiet screens.
  `setPopUpsAllowed(false)` closes it. New events: `inapp_story_part_view`, `inapp_story_close` (with the part
  it was closed on) and `inapp_story_complete`.
- **Any block can take a tap.** Besides buttons, up to four blocks of a message can open something. A tap this
  version can't read or do leaves only that block without it; the message still shows. Each tap area is at
  least 44 dp and no two overlap. A tap on the whole message is reported with `button_id` `message`.
- **Your app's own variables.** Names are shared with Clikgate; values stay on this device and are never sent to
  Clikgate. `ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name", "…")))` reports the
  names and descriptions; `onMessageValues { needed -> … }` gives the values just before a message is drawn.
  Messages write them `{{first_name}}` or `{{first_name|there}}`, and Clikgate's own values the same way.
- **Tablets.** Messages can be meant for phones or tablets (a screen at least 600 dp on its shorter side). On wide
  screens, dialogs keep to 480 dp, bottom sheets to 640 dp, full-screen messages, stories and inline messages to
  600 dp, centred.
- **Preview on my phone** sends whether the device is a phone or a tablet and which way it is turned, and for a
  story the checks of each part. Pairing can be "Pair and show my values", so previews picture your app's own
  values instead of placeholders.
- **Dark mode keeps buttons readable.** A primary colour given for light mode only also serves dark mode, and now
  the text on it goes with it: dark mode takes the light on-primary colour unless the app gives a dark primary or a
  dark on-primary (the neutral dark on-primary, made for the neutral dark primary, read at 3.6:1 on a brand green).
- **A package of its own.** Add `implementation("com.clikgate:clikgate-engage:1.0.0")` next to
  `com.clikgate:clikgate-android`. The Clikgate SDK is the same with and without it, byte for byte. This release
  works with Clikgate SDK 2.1.8 and later, below 3.0.0: its dependency names 2.1.8, so Gradle brings an older
  Clikgate SDK up to it, and with a Clikgate SDK outside the range it stays off and writes one line to Logcat
  (`Clikgate Engage 1.0.0 needs Clikgate SDK 2.1.8 or later; this app has …`); the rest of the app runs as it
  would without the add-on. It tells
  Clikgate its version and the Clikgate SDK's, so "Check my setup" can say which app has it and what to update.
- **Size.** In a native Android app that already has the Clikgate SDK, Clikgate Engage adds 355.9 KB after R8;
  the build holds a native app to 356 KB at most. When its Compose layer is used it is 362.4 KB, and in an app made
  with React Native or Flutter, where the hooks for those packages are kept as well, 361.9 KB; those two figures
  are measured and have no limit. A build that R8 shrinks doesn't
  carry the lines of the debug log.
- **Updates without an app restart.** While the app is in front, the add-on asks Clikgate whether anything changed
  (an answer under half a kilobyte) and fetches the messages only when it did, after a random wait of up to 30
  seconds: at the app's open, on its return to the front, when the network comes back, and every 180 seconds.
  `ClikgateMessages.checkInterval` sets the interval, from 60 to 900 seconds. A check is skipped after other
  Clikgate traffic within the interval (never twice in a row); Data Saver and 2G check every 10 minutes (or at the
  app's interval, if longer); Clikgate can only lengthen it; never more than 60 checks an hour; nothing in the
  background; failures wait 1, 2, 4, 8, then 15 minutes and show nothing. The fixed refresh of the messages every
  5 minutes (every 30 seconds on a paired phone) is gone.
- **In-app messages**: messages your marketing team creates in
  Clikgate and your app draws with its own views, in its own font and colours, light and dark. Inline banners, cards
  and carousels in named places (`ClikgatePlaceView` with `app:clikgatePlace="home_top"`, or `ClikgatePlace("home_top")`
  in Jetpack Compose; an empty place takes no space), and bottom sheets, dialogs and full-screen messages over the
  screen in front. Setup: `ClikgateMessages.attach(context)`, `setTheme`, `setScreen`, `registerAction`,
  `registerPaths`, `checkSetup`. Languages are read from the app's locale config and per-app language (Android 13+);
  `configure(languages, language)` and `setLanguage(code)` set them on older versions or override them.
- Until your organisation publishes its first message it makes one small check per app launch, with the app in
  front and a signing key for the SDK key's mode (no downloads, no drawing), so the first message shows at once
  instead of up to an hour later; `ClikgateMessages.setEnabled(false)` switches it off, check included. The other
  thing looked up at launch, off the main thread, is whether the phone was paired for previews.
- **Only messages your organisation signed are shown.** Give the app your organisation's public keys once, with
  `ClikgateMessages.setSigningKeys(listOf("cgpk_live_…", "cgpk_backup_…", "cgpk_test_…"))` (Settings › In-app
  messages › Signing). The app checks every message's signature against them (Ed25519 or ECDSA P-256), and that the
  message is for this app, its mode (Live or Test) and its time. It checks every image against its signed checksum,
  never goes back to an older version of a message, and refuses for good a main key that your backup key revoked.
  Clikgate holds no key the app trusts. Without keys, in-app messages stay off. A message that fails a check is
  reported as a skipped render with the reason `signature_invalid`. A message is never shown before its signed
  start or after its signed end, by the phone's own clock. Give each key exactly as it is shown: a text with a
  space or a line break after it isn't a key.
- **Words filled in for one person are used only in a narrow shape** (a campaign's or a partner's name, a
  referrer's first name, a reward amount): a few words of letters of one script, or one number with a currency.
  A value written like a web address, a phone number or a word nobody should be asked for (a PIN, a one-time
  password), however it is spelled, isn't used: the words your organisation signed for that case are shown. A
  campaign's or a partner's name holds at most two digits, or one year, and no word that tells the reader to do
  something or how to reach somebody ("send", "call", "WhatsApp"). The rule is the same on every platform.
- A button that opens a page of your app by path hands it to the listener you gave `Clikgate.onDeepLink`, as a
  tapped Clikgate link would: no new code in the app. A page named by your app's link in its web form
  (`https://app.example.com/wallet/fund`) opens the same way, by the path of that address: the phone asks nobody
  where the address leads, compares its host with no list, resolves no link and starts no browser, so the page is
  the one your organisation signed. A link on your own scheme opens only in your app. Paths and parameters are
  read in one narrow form, the same on the phone and in your organisation's signer; an address that doesn't read
  that way opens nothing and the button's fallback is next. What a Clikgate link opens in the app is always a
  path, and the data it hands the listener is filled in like a custom action's values. Once the app lists its
  paths with `registerPaths` (exact,
  `:name`, `{name}` and a last `*`), a path it doesn't list opens the button's fallback. Web buttons open a browser
  tab inside the app (Custom Tabs) or the browser. A referral invite without a programme shares the default
  programme's link. A tap that opens nothing is reported as failed.
- Custom action handlers run just after the tap, outside the message: a handler that throws or takes long leaves
  the message up and is reported as a failed tap.
- Pop-up messages never cover a quiet screen, also when the screen is named while the message is being prepared,
  and, once the app names its screens, never a screen it didn't name. Name screens in `onCreate` (or before
  `super.onResume()`).
- Screen reader words around messages ("Close", "Slide 2 of 4") in Yoruba, Hausa, Igbo and Nigerian Pidgin, as
  well as English and French. A pop-up is read part by part, never as one control, and a tap just above a
  carousel's indicator counts as a tap on it (a 48 dp tap area, with the carousel no higher).
- A countdown is read with its label and the time left as it is when it is read ("Offer ends in, 2 hours, 13
  minutes left"), with nothing announced every second: in words in English and French, as numbers ("2:13:44") in
  Yoruba, Hausa, Igbo and Nigerian Pidgin. A progress bar is read with its value ("2 of 5"). Buttons can be
  reached with a keyboard or a switch on every Android version.
- A carousel doesn't move by itself while any accessibility service is on (TalkBack, Switch Access, Voice Access)
  or while keyboard or switch focus is inside it, and with animations off a swipe comes to rest at once. Its
  indicator is drawn light on a dark screen. At its first and last slide, a carousel that doesn't loop leaves a
  sideways swipe to the screen around it.
- **Everything a finger taps is at least 48 dp.** A button drawn smaller (a small "Match my app" button is 36 dp
  high) takes a touch within the 48 dp around its middle, also on a message that opens with a tap anywhere, and
  the close control of a pop-up is 48 dp. No box of the design moves for it.
- A pop-up message taller than its room scrolls inside it and never paints over the screen around it.
- **A message leaves the screen when its time is over.** The end it was signed for, the end of its schedule and,
  for a preview, the end of the phone's time as a preview phone are kept by the phone's own clock while the message
  is on screen. It is taken off at that moment with no word from the server, also when the server only answers
  "nothing new" and when the app comes back to the front with no network. A tap on a message whose time is over
  opens nothing, counts for nothing and takes it off. A message whose start comes while the app is open appears
  then. A pop-up whose message was stopped, or whose only signature is of a key that was revoked, is taken off
  when the phone learns of it, with nothing counted as dismissed.
- A message with a limit ("at most 3 times", "stop after a tap") stays where it is while the person is on that
  screen: the limit decides from the next screen on, so nothing disappears while it is being read.
- **A view is counted only for a message somebody could see**: not while something of the app's own is drawn over
  more than half of it (a cover, a sheet, a dimmed screen), and not while another window has the focus (a dialog,
  a lock screen of the app).
- A button on a message that opens with a tap anywhere on it runs its own action; a finger beside the button runs
  the message's. A page of the app and a link on the app's own scheme never leave the app: no other app on the
  phone is offered them.
- Time that passes while the app is away is held against no message: a call or a piece of work that only took long
  by the clock while the app was in the background takes nothing down and reports nothing.
- **Text size, light and dark.** "Match my app" messages follow the phone's text size as the app's own text does
  (up to 2×, the largest size Android offers); Custom designs and Image banners grow up to your organisation's cap
  (1.15× to 1.3×), and each carousel slide follows its own design. A message that is up is drawn again when the
  text size or light and dark mode change, whether the screen is rebuilt or handles the change itself
  (`android:configChanges`), as the same showing: no second view is counted.
- TalkBack: a banner, card or slide that opens with a tap anywhere on it is one button named by its words, which
  TalkBack can open; the buttons on it stay buttons of their own. A carousel with its indicator set to "none"
  still announces "Slide 2 of 4" and offers next and previous.
- Every call for messages and every image download ends at its time limit wherever it is, also while a server is
  still sending its headers, and an answer larger than allowed is given up as it arrives (at once when it says its
  length beforehand).
- Every font weight is drawn with your font's own file of that weight; a weight your font doesn't have uses the
  nearest one it has, by the rule the dashboard's previews follow.
- **The same layout as the dashboard and every other platform (layout rules 1.3.0).** Every box of the shared
  layout suite (35 designs, 235 cases, 2,114 boxes) lands where the dashboard's preview puts it, and the messages
  of a rotating place share the height of the tallest, so the place keeps its height from one message to the next.
  - On screens wider than 480 dp, Custom designs and Image banners are drawn 480 dp wide and centred. "Match my app"
    messages take the full width.
  - A line breaks only at the spaces the rules list: a no-break space keeps its words together. A word too long for
    its line is broken between whole letters, so an accented letter, an emoji with its skin tone and a flag stay
    whole. Every kind of line break in a text is read as a line break, a tab as a space, and other control
    characters are left out. Text is never drawn smaller than at the phone's normal text size.
  - A badge's and a button's words are centred unless the design aligns them itself, and text in a row starts at
    the start unless the design says otherwise.
  - A message larger than any message may be is not shown. It is reported as a skipped render with one of these
    reasons, the same on every platform: `image_size` (a picture with a side of 0), `text_too_long` (a text over
    2,000 letters), `too_many_lines` (a text of more than 200 lines), `frame_too_tall` and `box_out_of_bounds`. A
    layout with a field its block doesn't read is reported as `invalid_layout`, as the dashboard refuses it too.
  - Every right-to-left script the rules list mirrors the message. Every line of a paragraph is set in that
    paragraph's direction, from its first letter that has one, also a line that starts with a word in the other
    direction; a value filled in from outside the signed words stays a piece of its own when it wraps.
  - A countdown that hides at its end goes, with its gap, when it reaches its end while the message is up. The
    message is drawn again as the same showing: no second view, nothing dismissed. A countdown's or a progress
    bar's caption without words in the language shown is left empty. A heading, text, badge or button without
    words is not shown, and is reported with the reason `text_missing`.
- **Preview on my phone, in a test build and in the app from the store.** `ClikgateMessages.pair(code, listener)`
  pairs the phone with the dashboard with either kind of SDK key (`pairFromClipboard` and `showPairingScreen` are
  for debuggable builds). The phone asks the person holding it first, on a small screen of the add-on's own that
  names your app and says what pairing does, and sends the code only on "Pair", whatever handed `pair` the code.
  A code works once; the phone sends a preview ID it makes for itself, is confirmed in the
  dashboard, looks for its first preview by itself, and stays a preview phone for 90 days after its last preview.
  A preview of a draft is signed by your organisation for that one phone (in the app from the store with your
  live key, for 30 minutes): no other phone shows it, and it counts for nothing (no view, no tap, no limit). A
  phone that isn't paired obeys no request to show a message. A paired phone is a preview phone again at the next
  launch, also in the app from the store with nothing published yet, and while the app is in front it waits for
  the dashboard's word whenever "Preview on my phone" or "Show now" is open there.
- **Pairing with the dashboard's QR code needs no code in the app.** The QR code is a Clikgate link on your link
  domain: the Clikgate SDK takes it like any of your links, and the phone asks the person holding it before
  anything is paired ("Pair this phone to preview drafts?", with your app's name and what pairing does). Only
  "Pair" pairs the phone; nothing is sent before that, and no other link causes anything. The screen a code is
  typed on in debuggable builds says the same. `ClikgateMessages.unpair()` ends a phone's time as a preview phone:
  it forgets its preview ID, takes a preview off the screen and tells Clikgate.
- A message with a button for a custom action is tried again as soon as the app registers that action, also
  after the messages were read.
- Test keys: `clearCache()` (in an app with a live key it does nothing) and `isDebugLogEnabled` (debuggable
  builds).
- Images are decoded at the size they are shown, and the memory limits count what the decoder holds while it
  works, which for a large picture drawn small is several times the picture itself: such a picture is decoded
  with one more step of pixels skipped and drawn a little larger. A decode that runs out of memory within those
  limits takes every message down and gives all image memory back to the app.
- Jetpack Compose: `ClikgatePlace`, `ClikgateScreen` and `ClikgateMaterialTheme` in `com.clikgate.messages.compose`,
  for apps that already use Compose 1.6 or later. The SDK is compiled against Compose but never adds it to an app.
- No new permissions, no web views, no third-party image libraries and no new library (carousels use the SDK's own
  small pager, built from the platform's scroller and velocity tracker).
- In-app message calls carry the SDK key, the SDK version and the installation id only: never the customer ID or
  identity token given to `identifyUser`.

- "Preview on my phone": a paired phone sends the dashboard a picture of the previewed message alone, with its
  checks (fits, no text cut off, every image drawn) and the phone's details. Never from a phone that isn't paired.
- `{goal_progress}` is counted on the phone ("2 of 3", in the app's language) from the message's goals and the goals
  reached; it is never taken from the server.
