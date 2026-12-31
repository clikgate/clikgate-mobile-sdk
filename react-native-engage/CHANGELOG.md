# Changelog

## 3.2.0

- Native add-ons 1.3.0: `com.clikgate:clikgate-engage:1.3.0` (the same code as 1.2.0) and, in the package's pod,
  Clikgate Engage for iOS 1.3.0 with the way in that the guidance add-on (`@clikgate/react-native-engage-guidance`)
  needs. Nothing changed in the JavaScript API.
- Released with `@clikgate/react-native-engage-blocks`, `@clikgate/react-native-engage-guidance` and
  `@clikgate/react-native-rich-push` 3.2.0, which need exactly this version.

## 3.1.0

- Signed settings: your organisation's limits and quiet words can be signed by your own signer, like a message.
  The app then uses the signed ones and nothing unsigned can raise them; when they end, or their key is revoked,
  and no new ones have arrived, the app falls back to 1 message a day, 3 a week and 1 pop-up a session. On Android
  the signed quiet screens and the signed list of web domains are used too; on iOS those two lists are still
  taken from the unsigned settings in this release.
- Ending a message is signed too: when your team ends or archives a message, your signer signs a withdrawal notice,
  and the app refuses every version of that message up to the one that was ended, also when it is offered again
  later without the notice. Pausing makes no notice, so a pause can be undone.
- Both need a signer with the settings and withdrawal purposes (the server SDKs' signing module) and Clikgate API
  1.10.0 or later. Nothing to change in the app.
- Whatever it is sent, the app accepts at most 50 messages a day, 200 a week and 5 pop-ups in a session, and a
  message's own limit only narrows. The built-in quiet words (login, pin, otp, password, payment) always apply; only
  signed settings can turn them off.
- Android: a touch that reaches a message through a window another app draws over it runs no button (it can still
  close the message), and a button opens a web page only on a real domain name of the allowed list.
- Native add-ons 1.2.0 (`com.clikgate:clikgate-engage:1.2.0`, and the iOS add-on the package's pod carries). Needs
  `@clikgate/react-native` 2.3.0 or later, below 3.0.0. Nothing removed or renamed in the JavaScript API.
- Size in an app (this package's own JavaScript and native glue; the native add-ons are measured by themselves):
  Android arm64 144.3 KB, iOS arm64 144.8 KB; limit 150 KB. Of that the JavaScript is 56.3 KB as Hermes bytecode
  (38.5 KB minified).

## 3.0.0

Clikgate Engage for React Native starts at 3.0.0. Versions 2.x under this package name were the referral helpers
(`ClikgateEngage`: referral links and stats, leaderboards, promo codes, share helpers); they have been part of
`@clikgate/react-native` since 2.1.0, and are imported from there.

- iOS: the package's pod carries the native Clikgate Engage add-on itself, on the Clikgate iOS SDK that
  `@clikgate/react-native`'s pod carries. No other pod is fetched for it.
- First release: in-app messages your team creates in Clikgate, drawn natively by the native Clikgate Engage add-ons
  for Android and iOS. An add-on to `@clikgate/react-native` 2.2.0 or later; React Native 0.76+ with the New
  Architecture, Expo SDK 52+ with a development build or prebuild.
- `ClikgateMessages`: `configure` (public signing keys, languages, custom actions, app pages, theme), `setLanguage`,
  `setScreen`, `setTheme`, `setEnabled`, `isEnabled`, `registerAction`, `registerPaths`, `pair`, `unpair`,
  `checkSetup`, `clearCache` (Test mode only), `setDebugLogEnabled`, `status()` with a reason code while messages
  are off, and `version` (also exported as `VERSION`).
- Components: `<ClikgatePlace name />` for inline messages (with `screen`, a view is counted only while the app is
  on that screen), `<ClikgateOverlayHost />` for messages over the app (no pop-up shows without it), and
  `<ClikgateScreen name />` to report a screen from inside it.
- A button's page of the app reaches `Clikgate.onDeepLink` on Android and iOS. A page tapped before your app has
  any `onDeepLink` listener is kept by the Clikgate SDK and given to the first listener you add, and the button's
  fallback doesn't open. Registered paths are the editor's suggestions and the list the phone checks.
- Pairing a phone for previews with the dashboard's QR code needs no code in your app: the QR code is a Clikgate
  link, and the phone asks the person holding it before it pairs. `pair(code)` pairs with a code, `unpair()` ends
  a phone's time as a preview phone.
- The public signing keys of the first `configure` that brings any hold for as long as the app runs.
- Dark mode keeps buttons readable: a primary colour given for light mode only also serves dark mode, and now
  the text on it goes with it: dark mode takes the light on-primary colour unless the app gives a dark primary or a
  dark on-primary (the neutral dark on-primary, made for the neutral dark primary, read at 3.6:1 on a brand green).
- Updates without an app restart: the phone checks whether anything changed when the app opens, returns to the
  foreground or gets its network back, and every `checkIntervalSeconds` while it is in the foreground (a
  `configure` option: default 180, allowed 60 to 900; the native add-ons clamp a value outside that range, with one
  line in the debug log). Never in the background; skipped when the SDK talked to Clikgate within the interval; at
  least 600 seconds under Data Saver (Android), Low Data Mode (iOS) or 2G; Clikgate can only make it less frequent;
  at most 60 checks an hour. Messages are fetched only when something changed.
- Your font on Android is found among the font files a React Native app keeps in `assets/fonts`, by the family's
  name and a weight, or by the files you name in the theme's `fontFiles`; a font resource in `res/font` works too.
- Carousel slide sizes and spacing: besides `full` and `peek`, slides can be `centered_peek` (the slide in front in
  the middle, a neighbour showing on each side), with carousel-wide `slide_gap`, `side_inset` and
  `slide_corner_radius`. Your team sets them in the dashboard and the native add-ons draw them: no code in your app.
- **Stories.** A place can show a row of up to 8 story circles, sliding sideways: a ring in the theme's primary
  colour until a story is opened, grey after; not seen first, then by priority; named for screen readers ("Story:
  Offers, not seen"); shown only once every picture of every part is stored and checked; the place collapses when
  there is none. A tap opens the story over the app: up to 10 parts, each 3 to 15 seconds, with a bar per part, the
  app's name, the story's label and a close button; tap, hold, pull down and swipe sideways; next and back buttons
  when animations are off or a screen reader is on. A story with a trigger opens by itself and follows the pop-up
  limits and quiet screens. A story opens only while `<ClikgateOverlayHost />` is mounted: without it the circles
  show, but a tap opens nothing. No code beyond a place (`<ClikgatePlace name="home_stories" />`) and the overlay
  host. The native add-ons send the story events (`inapp_story_part_view`, `inapp_story_close`,
  `inapp_story_complete`).
- **Any block can take a tap.** Besides buttons, an image, an icon, a line of text, a card or box, or the whole
  message can open something, up to four in a message, each named for screen readers, with a tap area of at least 44
  points and a press effect. A custom action or a page of your app arrives exactly as a button's does (your
  registered handler, `Clikgate.onDeepLink`). A tap this phone can't do leaves only that block without it; the
  message still shows.
- **Your app's own variables.** Names are shared with Clikgate; values stay on this device and are never sent to
  Clikgate. `Engage.setLocalVariables([{ name: 'first_name', description: '…' }])` names them (the native add-ons
  report the names and descriptions when they change, and with the app's report);
  `Engage.onMessageValues(async (needed) => ({ … }))` gives the values just before a message is drawn (300 ms at
  most, text only, 60 characters at most, never stored, logged or sent). A name left out, a value that isn't text,
  an error or a late answer shows the fallback, and the message still shows on time. Messages write them
  `{{first_name}}` or `{{first_name|there}}`. `Engage` is `ClikgateMessages` under a shorter name; new types
  `ClikgateLocalVariable`, `ClikgateMessageValues` and `ClikgateMessageValuesAnswer`. An app that names no variables
  makes no new call.
- **Tablets and wide windows.** Messages can be meant for phones or tablets (a whole screen at least 600 points or dp
  on its shorter side). On a wide window dialogs keep to 480, bottom sheets to 640, full-screen messages, stories,
  banners and cards to a centred column of 600, following the window's size, not the device's. A place takes the
  width your layout gives it: give it the full width.
- **Preview on my phone** sends whether the device is a phone or a tablet and which way it is held, and for a story
  the checks of each part. Pairing can be "Pair and show my values", so pictures taken on that phone show your app's
  own values instead of covering them.
- Expo config plugin `"plugins": ["@clikgate/react-native-engage"]`: no options, changes no file, warns when the New
  Architecture is off.
