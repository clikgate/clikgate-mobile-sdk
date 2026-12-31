# Changelog

## 3.2.0

- First release: rich push designs for React Native and Expo, an optional add-on to
  `@clikgate/react-native-engage` 3.2.0, which it needs exactly (its version follows Clikgate Engage for React Native).
  `installRichPush()` installs the native rich push add-ons and `handleRichPush(data)` hands them a received push;
  both return `false`, and never throw, where the add-ons aren't in the build.
- iOS: the rich push add-on's app part 1.0.0 is part of the package's own pod (no other pod is fetched for it); the
  notification service and content extensions are targets you add to your app (README).
- Android: the native add-on `com.clikgate:clikgate-engage-rich-push` 1.3.0, on `com.clikgate:clikgate-engage` 1.3.0.
