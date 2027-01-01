# Changelog

## 1.0.0

- First release: rich push designs for Flutter, an optional add-on to `clikgate_flutter`. Call
  `ClikgateRichPush.install()` once and pass received pushes to `ClikgateRichPush.handleMessage(data)`. Both return
  `false` instead of throwing when the native add-ons aren't in the build.
- iOS: the add-on ships in the plugin's own pod. Add the notification service and content extensions to your app (see
  the README).
