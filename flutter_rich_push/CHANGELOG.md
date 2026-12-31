# Changelog

## 1.0.0

- First release: rich push designs for Flutter, an optional add-on to `clikgate_flutter`. `ClikgateRichPush.install()`
  installs the native rich push add-ons and `ClikgateRichPush.handleMessage(data)` hands them a received push; both
  return `false`, and never throw, where the add-ons aren't in the build.
- iOS: the rich push add-on's app part 1.0.0 is part of the plugin's own pod (no other pod is fetched for it); the
  notification service and content extensions are targets you add to your app (README).
