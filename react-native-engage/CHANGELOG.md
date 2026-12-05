# Changelog

## 3.0.0 (unreleased)

Clikgate Engage for React Native starts at 3.0.0. Versions 2.x under this package name were the referral helpers
(`ClikgateEngage`: referral links and stats, leaderboards, promo codes, share helpers); they have been part of
`@clikgate/react-native` since 2.1.0, and are imported from there.

- First release: in-app messages your team creates in Clikgate, drawn natively by the native Clikgate Engage add-ons
  for Android and iOS. An add-on to `@clikgate/react-native` 2.1.8 or later; React Native 0.76+ with the New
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
- Expo config plugin `"plugins": ["@clikgate/react-native-engage"]`: no options, changes no file, warns when the New
  Architecture is off.
- Size in an app (this package's own JavaScript and native glue; the native add-ons are measured by themselves):
  Android arm64 132.8 KB, iOS arm64 125.6 KB; limit 150 KB. Of that the JavaScript is 51.1 KB as Hermes bytecode
  (34.4 KB minified).
