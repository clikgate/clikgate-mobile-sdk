# Changelog

## 1.0.0

- First release: rich push designs for Flutter, an optional add-on to `clikgate_flutter`. `ClikgateRichPush.install()`
  installs the native rich push add-ons and `ClikgateRichPush.handleMessage(data)` hands them a received push; both
  return `false`, and never throw, where the add-ons aren't in the build.
