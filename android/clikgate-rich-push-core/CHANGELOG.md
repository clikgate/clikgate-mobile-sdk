# Changelog — Clikgate rich push for Android apps without native Clikgate Engage

`com.clikgate:clikgate-rich-push-core` draws the rich push designs your team makes in Clikgate in apps that don't
have native Clikgate Engage, such as Flutter apps (the Flutter package brings it in). It needs only the Clikgate SDK
(`com.clikgate:clikgate-android`) and has its own versions. Native Android apps use
`com.clikgate:clikgate-engage-rich-push` instead.

## 1.0.0 (not released yet)

- Rich push designs drawn from a data push: a big image with up to three buttons, a countdown, a progress bar or a
  carousel of two to five pictures. `ClikgateRichPush.install(context, signingKeys)` once, then
  `ClikgateRichPush.handle(context, message.data)` from `onMessageReceived`.
- Each design is checked against your organisation's public signing keys before it is drawn; anything that fails
  shows the push's plain title and text, and Clikgate is told why with a reason code.
- Pushes that clean up after themselves (taken off or replaced by the signed "done" version), checked again when the
  app opens. Works with pushes Clikgate sends for your flows and pushes your own server sends.
- Buttons open a page of your app, your own link or a web page, or hand an in-app message or your own action to the
  handler you set with `setOnAction`. Events carry ids only.
- A button tap that starts the app is kept in memory for a minute and handed to the `setOnAction` handler once the
  app sets it as it starts; after that it is dropped.
- Pushes that arrive while the app's engine isn't running are still drawn and reported: the installation and SDK
  key the Clikgate SDK last used are kept in the app's private storage (no identity token, no user id, nothing
  logged) and used only until the SDK is set up again; opting out or withdrawing consent removes them.
- Adds no permissions: on Android 13 and later the app declares `POST_NOTIFICATIONS` and asks for it, as for any
  push.
- Battery savers: plain version first when the design isn't cached, replaced in place without a second sound; all
  work within 8 seconds; designs fetched ahead when the app opens on Wi-Fi or when the data saver allows.
- Size: 89.2 KB after R8 in an app with the Clikgate SDK and without Clikgate Engage (it carries its own copy of
  Engage's signature and action checks, kept identical to Engage's by a test).
