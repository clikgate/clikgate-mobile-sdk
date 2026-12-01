# Changelog

## 3.0.0 (unreleased)

Clikgate Engage for React Native starts at 3.0.0. Versions 2.x under this package name were the referral helpers
(`ClikgateEngage`: referral links and stats, leaderboards, promo codes, share helpers); they have been part of
`@clikgate/react-native` since 2.1.0, and are imported from there.

- First release: in-app messages your team creates in Clikgate, drawn natively by the native Clikgate Engage add-ons
  for Android and iOS. An add-on to `@clikgate/react-native` 2.1.8 or later; React Native 0.76+ with the New
  Architecture, Expo SDK 52+ with a development build or prebuild.
- `ClikgateMessages`: `configure` (public signing keys, languages, custom actions, app pages, theme), `setLanguage`,
  `setScreen`, `setTheme`, `setEnabled`, `registerAction`, `registerPaths`, `pair`, `checkSetup`, `clearCache`,
  `setDebugLogEnabled` and `status()` with a reason code while messages are off.
- Components: `<ClikgatePlace name />` for inline messages, `<ClikgateOverlayHost />` for messages over the app, and
  `<ClikgateScreen name />` to report a screen from inside it.
- Expo config plugin `"plugins": ["@clikgate/react-native-engage"]`: no options, changes no file, warns when the New
  Architecture is off.
- Size in an app (this package's own JavaScript and native glue; the native add-ons are measured by themselves):
  Android arm64 128.4 KB, iOS arm64 112.0 KB; limit 150 KB. Of that the JavaScript is 42.8 KB as Hermes bytecode
  (29.0 KB minified).
