#!/usr/bin/env bash
# Startup budget of the in-app message module: at most 20 ms of the app's start, measured on a release build.
#
#   ios/scripts/check_startup.sh
#
# What an app's main thread spends on the module at its start is: bringing the module into being, the developer's
# switch, and the first questions to the gate. Everything else runs on the module's background queue. This script
# compiles those parts (the module's platform-neutral folders plus scripts/startup_probe/main.swift) optimised, as
# they ship, and runs the probe in five fresh processes; each run measures the first, cold use. The slowest of the
# five must be inside the limit, and a module that isn't activated must not touch the disk at all.
#
# The drawing half (the runtime, a place on the first screen, the overlay host) is measured against the same limit
# by Tests/ClikgateMessagesTests/UI/StartupTests.swift.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$IOS_DIR/.build/messages-startup"
SOURCES="$WORK/Sources/StartupProbe"
mkdir -p "$SOURCES"
for dir in Safety Assets Image Engine; do
  ln -sfn "$IOS_DIR/Sources/ClikgateMessages/$dir" "$SOURCES/$dir"
done
ln -sfn "$IOS_DIR/scripts/startup_probe/main.swift" "$SOURCES/main.swift"

cat > "$WORK/Package.swift" <<'MANIFEST'
// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ClikgateMessagesStartup",
    platforms: [.macOS(.v12)],
    targets: [
        .executableTarget(name: "StartupProbe", path: "Sources/StartupProbe", swiftSettings: [.unsafeFlags(["-Osize"])]),
    ]
)
MANIFEST

cd "$WORK"
swift build -c release 2>&1 | grep -E "error|warning: unre|Compiling|Build complete" | tail -3
BIN="$(swift build -c release --show-bin-path)/StartupProbe"
fail=0
worst=0
for run in 1 2 3 4 5; do
  out="$("$BIN")" || fail=1
  [ "$run" = 1 ] && echo "$out"
  this="$(echo "$out" | awk -F': ' '/main thread/ { split($2, a, " "); if (a[1] > m) m = a[1] } END { print m + 0 }')"
  worst="$(awk -v a="$worst" -v b="$this" 'BEGIN { print (a > b) ? a : b }')"
done
echo "slowest case over five cold starts: ${worst} ms (limit 20 ms)"
[ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "iOS in-app messages startup (release build, slowest of five cold starts): ${worst} ms of 20 ms" >> "$GITHUB_STEP_SUMMARY"
[ $fail = 0 ] || { echo "error: the in-app message module takes too long at the app's start" >&2; exit 1; }
