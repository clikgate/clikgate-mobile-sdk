# Changelog

## 3.2.0

- First release: rich push designs for React Native and Expo. Needs `@clikgate/react-native-engage` 3.2.0 exactly.
- Call `installRichPush()` once and pass received pushes to `handleRichPush(data)`. Both return `false` instead of
  throwing when the native add-ons aren't in the build.
- iOS: the add-on ships in the package's own pod. Add the notification service and content extensions to your app (see
  the README).
- Android: uses `com.clikgate:clikgate-engage-rich-push` 1.3.0.
