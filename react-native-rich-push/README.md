# @clikgate/react-native-rich-push

Rich push designs for React Native and Expo: big images with buttons, countdowns, progress bars and carousels that
your marketing team designs in Clikgate. An optional add-on to
[`@clikgate/react-native-engage`](https://www.npmjs.com/package/@clikgate/react-native-engage), in the same version.

The designs are drawn by the native rich push add-ons for Android (`com.clikgate:clikgate-engage-rich-push`) and iOS (the
add-on's app part, carried by this package's pod, plus its notification service and content extensions). This
package brings them into your app and hands them your pushes; it draws nothing itself. Phones without the add-on get
the plain version of the same push.

## Requirements

- `@clikgate/react-native-engage` set up as its guide says, in **the same version** as this package.
- React Native 0.76 or later with the New Architecture. Expo: a development build or `npx expo prebuild`.
- Your app already receives push (for example with `@react-native-firebase/messaging`).
- iOS: the notification service and content extensions of the rich push add-on, added as extension targets of your
  app.

## Install

```sh
npm install @clikgate/react-native-rich-push
cd ios && pod install
```

## Use

Call `installRichPush()` once after `ClikgateMessages.configure`, with the same public signing keys, and hand every data message to `handleRichPush()`, in the
foreground and in the background:

```ts
import messaging from '@react-native-firebase/messaging';
import { handleRichPush, installRichPush } from '@clikgate/react-native-rich-push';

installRichPush(['cgpk_live_…']);

messaging().onMessage(async (message) => {
  if (handleRichPush(message.data)) return; // a Clikgate rich push: the add-on draws it
  // your own pushes
});

messaging().setBackgroundMessageHandler(async (message) => {
  handleRichPush(message.data);
});
```

On iOS, pass the App Group your app shares with its notification extensions as the second argument, or put it in
your Info.plist as `ClikgateAppGroup`. A design is drawn only when one of your keys verifies its signature. A tap
that opens a page of your app arrives through `Clikgate.onDeepLink`, also when it started the app, and a web page
opens in the browser.

`handleRichPush()` returns `true` for a Clikgate rich push and `false` for anything else, so your own pushes are
handled as before. It needs no `installRichPush()` first. Neither call throws: without the native add-ons in the build
(the web, Expo Go, an app not rebuilt since the package was added) both return `false`.

On iOS, a tap on a rich push's button reaches your app's notification centre delegate: pass the response on to the
native add-on there, as the iOS add-on's guide shows.

If your notification service extension already has its own `didReceive`, keep the job that
`ClikgateRichPushService.prepare` gives back and end it when the system says the time is up, so the push is still
shown as its plain text:

```swift
var job: ClikgateRichPushJob?
override func didReceive(_ request: UNNotificationRequest,
                         withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
    job = ClikgateRichPushService.prepare(request) { contentHandler($0) }
}
override func serviceExtensionTimeWillExpire() { job?.expire() }
```

## Licence

Apache 2.0
