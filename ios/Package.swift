// swift-tools-version:5.9
import PackageDescription

// Two products:
// - `Clikgate` (the default): the core SDK, its Engage features and in-app messages.
// - `ClikgateCore`: the same SDK without in-app messages. Every core and Engage API is identical in both, so an app
//   switches between them by changing only the product it depends on.
//
// Three modules:
// - `Clikgate`: the core SDK. It never depends on the other two.
// - `ClikgateEngage`: the Engage features for apps without their own backend (referral link + stats,
//   leaderboards, promo codes, share helpers). Depends on Clikgate; apps `import ClikgateEngage` to use them.
// - `ClikgateMessages`: in-app messages (places, overlays, the renderer and its safety layer). Depends on Clikgate
//   through the same internal request context Engage uses; nothing in `Clikgate` or `ClikgateEngage` knows it exists.
//   The modules stay separate so each keeps its own size budget (core < 410 KB, Engage < 98 KB, messages < 400 KB)
//   and boundary checks (scripts/check_api.sh, check_size.sh, check_core_unchanged.sh).
let package = Package(
    name: "Clikgate",
    platforms: [.iOS(.v13)],
    products: [
        .library(name: "Clikgate", targets: ["Clikgate", "ClikgateEngage", "ClikgateMessages"]),
        .library(name: "ClikgateCore", targets: ["Clikgate", "ClikgateEngage"]),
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
            dependencies: ["ClikgateMessages", "Clikgate"],
            path: "Tests/ClikgateMessagesTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
    ]
)
