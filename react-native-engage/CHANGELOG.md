# Changelog

## 1.0.0 (unreleased)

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
