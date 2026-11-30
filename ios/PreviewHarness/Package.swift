// swift-tools-version:5.9
import PackageDescription

// The iOS preview harness: draws in-app message previews for the preview service with the SDK's own renderer
// (the same layout engine, components, places and overlay host an app runs), in-process, in the iOS Simulator.
// `bin/clikgate-ios-preview-harness` is the entry point; see README.md.
let package = Package(
    name: "ClikgatePreviewHarness",
    platforms: [.iOS(.v14)],
    dependencies: [.package(name: "Clikgate", path: "..")],
    targets: [
        .testTarget(
            name: "PreviewHarnessRender",
            dependencies: [.product(name: "Clikgate", package: "Clikgate")],
            path: "Tests/PreviewHarnessRender"
        ),
    ]
)
