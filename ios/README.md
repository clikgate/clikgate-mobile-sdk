# Clikgate iOS SDK

Deep links, deferred deep links, install attribution, goals, identifyUser, referrals (referee side) and uninstall tracking for
iOS 13+, in Swift, with no third-party dependencies. Build with Xcode 26 or newer.

## Install

**Swift Package Manager:** add `https://github.com/clikgate/clikgate-ios-sdk` and link the `Clikgate` product. It
includes the Engage features for apps without a backend (imports below).

**XCFrameworks:** every module is also a binary on the GitHub releases of
[clikgate-mobile-sdk](https://github.com/clikgate/clikgate-mobile-sdk/releases); the guide lists which needs which.

**CocoaPods:** `pod 'Clikgate', '2.1.7'` (core and Engage) is the last version there: CocoaPods' central repository takes
no new ones. Later versions, in-app messages and the push features below need Swift Package Manager or the XCFrameworks.
Swift Package Manager works next to CocoaPods in the same project. (Flutter and React Native apps have nothing to do:
the plugin and the packages carry the SDK.)

**In-app messages** are a separate add-on, **Clikgate Engage**, installed on top of the SDK (which it leaves exactly
as it is): link the `ClikgateEngage` product of the same package and `import ClikgateMessages`. It needs Clikgate SDK 2.1.8 or later. The Engage helpers below (referral links, stats,
leaderboards, codes, sharing) stay part of the SDK itself. In-app messages are messages your marketing team creates
in Clikgate and your app draws natively, in named places and over your screens. Every message carries your
organisation's own signature, and the app shows only what one of the public keys you build into it signed. Until your
organisation publishes its first message they make one small check per app launch and do nothing else. Setup (your signing keys with `ClikgateMessages.configure(signingKeys:)`, a theme,
`.clikgateMessages()` or `ClikgateMessages.attach()`, places with `ClikgatePlace("home_top")` or
`ClikgatePlaceView(key:)`, screen names): see section 7c of the guide. Changes reach the app without a restart: while
it is in the foreground the add-on asks Clikgate whether anything changed every 180 seconds by default
(`ClikgateMessages.configure(checkInterval:)`, 60 to 900 seconds; values outside are clamped), at least every 600
seconds in Low Data Mode, never in the background and at most 60 times an hour, and only then fetches the messages.

**Pushes Clikgate sends for your flows:** link the `ClikgatePush` product of the same package to the app target and
`import ClikgatePush` for `Clikgate.shared.handlePushOpened(_:)` and `setPushOptOut(_:)`, and the `ClikgateNotificationService` product to a Notification Service Extension for images: see section 8 of
the guide.

### Engage imports (SPM and CocoaPods)

Swift Package Manager and the XCFramework ship the Engage features as their own module, `ClikgateEngage`; the
CocoaPods pod builds them into the `Clikgate` module. This import works with both:

```swift
import Clikgate
#if canImport(ClikgateEngage)
import ClikgateEngage
#endif
```

## Use

```swift
import Clikgate

Clikgate.configure(sdkKey: "cg_sdk_live_…", options: ClikgateOptions(linkDomains: ["go.yourbrand.com"]))

// One method for every goal. On a Payment goal, send your payment provider and its reference:
Clikgate.shared.goal("purchase", reference: "T123456", provider: .paystack) { result in
    // result.status: .counted, .waiting (a Payment goal waits for its confirmation), .received (stored, not
    // ticked as a goal in the dashboard yet) or .refused
}

// Identify signed-in users: Path A with a token from your server, or Path B with the installation ID.
Clikgate.shared.identifyUser(customerId: user.id, identityToken: me.clikgateIdentityToken)
let installationId: String? = try await Clikgate.shared.installationId()   // send it with your sign-in request
Clikgate.shared.identifyUser(customerId: nil)                              // sign-out
```

Path A (the default): your server makes an identity token with the server SDK's `createIdentityToken` (secret
`CLIKGATE_IDENTITY_SECRET`, server only) and returns it in the sign-in and "current user" responses; the app passes
it to `identifyUser`. Path B (no token): the app sends its installation ID with the sign-in request and your server
calls `identifyUser({appId, installationId, customerId, label?})`. The installation ID is `null` when tracking is off
(opt-out, consent denied or not given yet where required, deep-link-only mode). The customer ID is your own user ID,
never an email or phone number. Guide: https://clikgate.com/docs/identify-users

Send the `Clikgate-Installation` header (2.1.6) with the sign-in request and with signed-in requests to your own
server, so it knows which Clikgate app is calling; send it only to your own backend, over HTTPS, never to third
parties. It is `nil` when the installation ID is, or while the app ID isn't known yet, and never throws:

```swift
if let h = await Clikgate.shared.installationHeader() { request.setValue(h.value, forHTTPHeaderField: h.name) }
```

The full guide is at https://clikgate.com/docs/sdks/ios. Licence: Apache 2.0 (`LICENSE`).
