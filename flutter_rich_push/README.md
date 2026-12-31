# clikgate_rich_push

Rich push designs for Flutter: big images with buttons, countdowns, progress bars and carousels that your marketing
team designs in Clikgate. An optional add-on to [`clikgate_flutter`](https://pub.dev/packages/clikgate_flutter).

The designs are drawn by the native rich push add-ons for Android (`com.clikgate:clikgate-rich-push-core`, which needs only the Clikgate SDK) and iOS (the
add-on's app part, carried by this plugin's pod, plus its notification service and content extensions). This package
brings them into your app and hands them your pushes; it draws nothing itself. Phones without the add-on get the
plain version of the same push.

## Use

```dart
import 'package:clikgate_rich_push/clikgate_rich_push.dart';
import 'package:firebase_messaging/firebase_messaging.dart';

@pragma('vm:entry-point')
Future<void> onBackgroundMessage(RemoteMessage message) async {
  await ClikgateRichPush.handleMessage(message.data);
}

Future<void> main() async {
  // ... Clikgate.configure(...)
  await ClikgateRichPush.install(signingKeys: const ['cgpk_live_…']);
  ClikgateRichPush.onAction((action) {
    // action.type is 'message' (target: an in-app message or story), 'custom' (target: your action's key) or,
    // on iOS, 'deep_link' (target: a page of your app, by its path)
  });
  FirebaseMessaging.onBackgroundMessage(onBackgroundMessage);
  FirebaseMessaging.onMessage.listen((message) async {
    if (await ClikgateRichPush.handleMessage(message.data)) return; // a Clikgate rich push
    // your own pushes
  });
}
```

Pass your organisation's public signing keys (the same you give Clikgate Engage): a design is drawn only when one of
them verifies its signature. On iOS, pass `appGroup:` (the App Group shared with your notification extensions) or
put it in your Info.plist as `ClikgateAppGroup`. A tap that opens a page of your app arrives through
`Clikgate.onDeepLink` on Android and through `onAction` (type `deep_link`) on iOS; a web page opens in the browser.
A tap that started the app reaches your handler once you set it.

`handleMessage()` returns `true` for a Clikgate rich push and `false` for anything else, so your own pushes are
handled as before. It needs no `install()` first. Neither call throws: without the native add-ons in the build both
return `false`.

On iOS, add the rich push add-on's notification service and content extensions to your app as extension targets
(below). Taps on a rich push's buttons reach the add-on through the plugin.

## iOS notification extensions

The designs are drawn by two extensions of your app, which you add once in Xcode (open `ios/Runner.xcworkspace`), as
the [iOS add-on's guide](https://github.com/clikgate/clikgate-mobile-sdk/blob/main/docs/ios.md#8a-rich-pushes) shows:

1. **App Group.** Add the App Groups capability to the app and to both extensions with the same group (for example
   `group.com.example.app.clikgate`), and put its name in each of the three Info.plist files as `ClikgateAppGroup`.
2. **Notification Service Extension** (File › New › Target › Notification Service Extension). Add the Swift package
   `https://github.com/clikgate/clikgate-ios-sdk` (2.4.0 or later) with its `ClikgateRichPushService` product to
   that target only, and make its class a subclass:

   ```swift
   import ClikgateRichPushService
   class NotificationService: ClikgateRichPushService {}
   ```

3. **Notification Content Extension** (File › New › Target › Notification Content Extension). Add the same
   package's `ClikgateRichPushContent` product to that target only, delete the storyboard Xcode made, make the class
   a subclass, and set the extension's Info.plist as the guide shows (its principal class and the categories
   `cg_rp_big_image`, `cg_rp_countdown`, `cg_rp_progress`, `cg_rp_carousel`):

   ```swift
   import ClikgateRichPushContent
   class NotificationViewController: ClikgateRichPushViewController {}
   ```

The two products depend on nothing, so the extensions stay small and don't need the Clikgate SDK; the app's own part
of the add-on comes with this package's pod. Without the content extension a rich push still shows its picture, its
countdown as text and its buttons. Enable the Remote notifications background mode for the app: the clean-up of a
rich push arrives as a background push.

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
