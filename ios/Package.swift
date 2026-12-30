// swift-tools-version:5.9
import PackageDescription

// Nine products:
// - `Clikgate`: the Clikgate SDK, as it always was: the core SDK and its Engage features (referral link and stats,
//   leaderboards, promo codes, share helpers).
// - `ClikgateEngage`: the in-app messages add-on, installed separately on top of the Clikgate SDK. Its module is
//   `ClikgateMessages` (apps `import ClikgateMessages`).
// - `ClikgateNotificationService`: for the app's Notification Service Extension, so pushes Clikgate sends for flows
//   can show their image. Stands alone: it depends on nothing (an extension doesn't need the Clikgate SDK).
// - `ClikgatePush`: for apps Clikgate sends flow pushes for: opened pushes, the app's push opt-out and the notification
//   permission (apps `import ClikgatePush`; the calls are on `Clikgate.shared`).
// - `ClikgateEngageBlocks`: the Question and Reveal blocks of in-app messages, an add-on to `ClikgateEngage` (apps
//   `import ClikgateEngageBlocks` and call `ClikgateEngageBlocks.install()`). It has its own size budget (< 135 KB).
// - `ClikgateRichPush`, `ClikgateRichPushService`, `ClikgateRichPushContent`: the rich push add-on, in its three
//   places: the app (`ClikgateRichPush.install(signingKeys:)`), the app's Notification Service Extension (it checks a
//   design's signature and draws it) and its Notification Content Extension (the expanded view). The two extension
//   modules stand alone, like `ClikgateNotificationService`. One size budget for the three together (< 120 KB;
//   the service extension's module < 50 KB, the content extension's < 70 KB).
// - `ClikgateGuidance`: the guidance add-on to `ClikgateEngage` (tooltips, spotlights and coach marks that point at
//   the parts of a screen the app names). Its own size budget (< 110 KB).
//
// Ten modules:
// - `Clikgate`: the core SDK. It never depends on the others.
// - `ClikgateEngage`: the Engage features. Depends on Clikgate; apps `import ClikgateEngage` to use them. It ships
//   inside the `Clikgate` product, not in the add-on of (almost) the same name.
// - `ClikgateMessages`: in-app messages (places, overlays, the renderer and its safety layer). Depends on Clikgate
//   through the same internal request context Engage uses; nothing in `Clikgate` or `ClikgateEngage` knows it exists.
// - `ClikgateEngageBlocks`: the Question and Reveal blocks. Depends on ClikgateMessages only.
// - `ClikgatePush`: flow pushes. Depends on Clikgate through the same request context; the core only finds it by name
//   at run time, so an app without it is as it was.
// - `ClikgateNotificationService`: the Notification Service Extension helper. Depends on nothing.
// - `ClikgateRichPush`: depends on Clikgate through the same request context, and on `ClikgateRichPushService`
//   (the shared folder, the calls and the checks are written once). `ClikgateRichPushService` and
//   `ClikgateRichPushContent`: depend on nothing.
// - `ClikgateGuidance`: depends on ClikgateMessages and, through the same request context, on Clikgate.
//   The modules stay separate so each keeps its own size budget (core < 410 KB, Engage < 98 KB, the add-on < 723 KB,
//   the blocks < 135 KB, the notification service helper < 24 KB, ClikgatePush < 44 KB) and boundary checks
//   (scripts/check_api.sh, check_size.sh, check_core_unchanged.sh).
let package = Package(
    name: "Clikgate",
    platforms: [.iOS(.v13)],
    products: [
        .library(name: "Clikgate", targets: ["Clikgate", "ClikgateEngage"]),
        .library(name: "ClikgateEngage", targets: ["ClikgateMessages"]),
        .library(name: "ClikgateNotificationService", targets: ["ClikgateNotificationService"]),
        .library(name: "ClikgatePush", targets: ["ClikgatePush"]),
        .library(name: "ClikgateEngageBlocks", targets: ["ClikgateEngageBlocks"]),
        .library(name: "ClikgateRichPush", targets: ["ClikgateRichPush"]),
        .library(name: "ClikgateRichPushService", targets: ["ClikgateRichPushService"]),
        .library(name: "ClikgateRichPushContent", targets: ["ClikgateRichPushContent"]),
        .library(name: "ClikgateGuidance", targets: ["ClikgateGuidance"]),
    ],
    targets: [
        .target(
            name: "Clikgate",
            path: "Sources/Clikgate",
            resources: [.copy("Resources/PrivacyInfo.xcprivacy")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateEngage",
            dependencies: ["Clikgate"],
            path: "Sources/ClikgateEngage",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateMessages",
            dependencies: ["Clikgate", "ClikgateEngage"],
            path: "Sources/ClikgateMessages",
            resources: [.copy("Resources/PrivacyInfo.xcprivacy")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgatePush",
            dependencies: ["Clikgate"],
            path: "Sources/ClikgatePush",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateNotificationService",
            path: "Sources/ClikgateNotificationService",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateEngageBlocks",
            dependencies: ["ClikgateMessages"],
            path: "Sources/ClikgateEngageBlocks",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateRichPush",
            dependencies: ["Clikgate", "ClikgateRichPushService"],
            path: "Sources/ClikgateRichPush",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateRichPushService",
            path: "Sources/ClikgateRichPushService",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateRichPushContent",
            path: "Sources/ClikgateRichPushContent",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateGuidance",
            dependencies: ["ClikgateMessages", "Clikgate"],
            path: "Sources/ClikgateGuidance",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgateRichPushTests",
            dependencies: ["ClikgateRichPush", "ClikgateRichPushService", "ClikgateRichPushContent", "ClikgateMessages", "Clikgate"],
            path: "Tests/ClikgateRichPushTests",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgateGuidanceTests",
            dependencies: ["ClikgateGuidance", "ClikgateMessages", "Clikgate"],
            path: "Tests/ClikgateGuidanceTests",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgateTests",
            dependencies: ["Clikgate"],
            path: "Tests/ClikgateTests",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgateEngageTests",
            dependencies: ["ClikgateEngage", "Clikgate"],
            path: "Tests/ClikgateEngageTests",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgateMessagesTests",
            dependencies: ["ClikgateMessages", "ClikgateEngageBlocks", "Clikgate"],
            path: "Tests/ClikgateMessagesTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgatePushTests",
            dependencies: ["ClikgatePush", "Clikgate"],
            path: "Tests/ClikgatePushTests",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgateNotificationServiceTests",
            dependencies: ["ClikgateNotificationService"],
            path: "Tests/ClikgateNotificationServiceTests",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
    ]
)
