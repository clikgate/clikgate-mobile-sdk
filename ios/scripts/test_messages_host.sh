#!/usr/bin/env bash
# Runs the platform-neutral tests of the in-app message module on this Mac: no simulator, no Xcode project.
#
#   ios/scripts/test_messages_host.sh                      # all of them
#   ios/scripts/test_messages_host.sh --filter LayoutTests # swift test arguments pass through
#
# The message module keeps everything that isn't drawing free of UIKit: the guard, time limits, the activation
# gate, the action check, the image store, image decoding, the layout engine and the carousel's timing rules.
# Those folders (Safety, Assets, Image, Engine), the Engine folder of the Question and Reveal add-on and their tests
# (Tests/ClikgateMessagesTests/Logic) build for macOS too, so they are tested here in seconds. The drawing code (UI, Bridge, Public) and its tests need the simulator:
# `xcodebuild test -scheme Clikgate-Package` runs both sets.
#
# How: a throwaway package under ios/.build/messages-host links to those folders (nothing is copied, so the build
# is incremental) and `swift test` runs it.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$IOS_DIR/.build/messages-host"
SOURCES="$WORK/Sources/ClikgateMessages"
BLOCKS="$WORK/Sources/ClikgateEngageBlocks"
TESTS="$WORK/Tests/ClikgateMessagesTests"
mkdir -p "$SOURCES" "$BLOCKS" "$TESTS"
ln -sfn "$IOS_DIR/Sources/ClikgateEngageBlocks/Engine" "$BLOCKS/Engine"

for dir in Safety Assets Image Engine; do
  ln -sfn "$IOS_DIR/Sources/ClikgateMessages/$dir" "$SOURCES/$dir"
done
for dir in Logic Support Fixtures; do
  ln -sfn "$IOS_DIR/Tests/ClikgateMessagesTests/$dir" "$TESTS/$dir"
done

cat > "$WORK/Package.swift" <<'MANIFEST'
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClikgateMessagesHost",
    platforms: [.macOS(.v12)],
    targets: [
        .target(
            name: "ClikgateMessages",
            path: "Sources/ClikgateMessages",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .target(
            name: "ClikgateEngageBlocks",
            dependencies: ["ClikgateMessages"],
            path: "Sources/ClikgateEngageBlocks",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "ClikgateMessagesTests",
            dependencies: ["ClikgateMessages", "ClikgateEngageBlocks"],
            path: "Tests/ClikgateMessagesTests",
            resources: [.copy("Fixtures")],
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
    ]
)
MANIFEST

cd "$WORK"
exec swift test "$@"
