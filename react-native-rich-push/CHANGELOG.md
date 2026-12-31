# Changelog

## 1.0.0

- First release: rich push designs for React Native and Expo, an optional add-on to `@clikgate/react-native`.
  `installRichPush()` installs the native rich push add-ons and `handleRichPush(data)` hands them a received push;
  both return `false`, and never throw, where the add-ons aren't in the build.
