# Changelog — Clikgate rich push for Android apps without native Clikgate Engage

`com.clikgate:clikgate-rich-push-core` draws the rich push designs your team makes in Clikgate in apps that don't
have native Clikgate Engage, such as Flutter apps (the Flutter package brings it in). It needs only the Clikgate SDK
(`com.clikgate:clikgate-android`) and has its own versions. Native Android apps use
`com.clikgate:clikgate-engage-rich-push` instead.

## 1.0.0

- First release. Draws rich pushes (big image with up to three buttons, countdown, progress bar, or a carousel of two
  to five pictures) in apps without native Clikgate Engage, such as Flutter apps. Call
  `ClikgateRichPush.install(context, signingKeys)` once, then `ClikgateRichPush.handle(context, message.data)` from
  `onMessageReceived`.
- Check each design against your organisation's public signing keys. Anything that fails shows the plain title and
  text, and Clikgate gets a reason code.
- Clean up pushes once they're done, and check again when the app opens. Works with pushes from your flows and from
  your own server.
- Buttons open an app page, a link or a web page, or pass an in-app message or custom action to your `setOnAction`
  handler. A tap that starts the app is held for a minute until the handler is set. Events carry IDs only.
- Draw pushes that arrive while the app isn't running. For this the installation and SDK key are kept in the app's
  private storage (no identity token or user ID, nothing logged) and removed on opt-out or consent withdrawal.
- Adds no permissions. On Android 13 and later your app declares and asks for `POST_NOTIFICATIONS`, as for any push.
- Show the plain version first when a design isn't cached, then replace it without a second sound. All work finishes
  within 8 seconds, and designs are fetched ahead on Wi-Fi or when data saver allows.
- Adds about 89 KB after R8.
