// swift-tools-version: 5.9
// Swift Package Manager support for the plugin's iOS side (Flutter's SPM integration).
// CocoaPods users get the same sources through ../clikgate_engage.podspec.

import PackageDescription

let package = Package(
    name: "clikgate_engage",
    platforms: [
        .iOS("13.0"),
    ],
    products: [
        .library(name: "clikgate-engage", targets: ["clikgate_engage"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "clikgate_engage",
            dependencies: [],
            resources: [.process("PrivacyInfo.xcprivacy")]
        ),
    ]
)
