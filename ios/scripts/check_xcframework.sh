#!/usr/bin/env bash
# The XCFrameworks work as an app uses them: built with nothing but the files build_xcframework.sh made.
#
#   ios/scripts/check_xcframework.sh [dir]             # default: ios/build/xcframework
#   SIMULATOR_ID=<udid> ios/scripts/check_xcframework.sh [dir]     # and runs the app on that booted simulator
#
# Compiled and linked for a device (iOS 13) and the simulator, with dead code stripped as in a release build:
#   1. an app with Clikgate only;
#   2. an app with Clikgate and ClikgatePush;
#   3. an app with everything an app target may link, the Question and Reveal blocks included;
#   4. an app with ClikgatePush that calls nothing of it, linked with -ObjC as the guide says;
#   5. a Notification Service Extension with ClikgateNotificationService only, extension-safe APIs only.
# Run on the simulator, 2 to 4 also check what only shows at run time: the core finds the push module by name, and the
# blocks are accepted by the in-app messages they were built with.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(cd "${1:-$IOS_DIR/build/xcframework}" && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/clikgate-consumer.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/core" "$WORK/push" "$WORK/all" "$WORK/quiet" "$WORK/extension"
cat > "$WORK/core/main.swift" <<'SWIFT'
import Clikgate

precondition(Clikgate.shared.isFeatureEnabled("referrals"))
print("Clikgate \(Clikgate.sdkVersion)")
SWIFT
cat > "$WORK/push/main.swift" <<'SWIFT'
import Clikgate
import ClikgatePush
import Foundation

Clikgate.shared.setPushOptOut(true)
precondition(!Clikgate.shared.handlePushOpened(["aps": ["alert": "another push"]]))
// As the core looks it up
let found: AnyObject? = NSClassFromString("ClikgatePushExtras")
let extras = found?.perform(NSSelectorFromString("extras"))?.takeUnretainedValue() as? NSDictionary
precondition(extras?["opt_out"] as? Bool == true, "the push module isn't found by its name")
print("ClikgatePush: found, opt-out kept")
SWIFT
cat > "$WORK/quiet/main.swift" <<'SWIFT'
import Clikgate
import ClikgatePush
import Foundation

precondition(Clikgate.shared.isFeatureEnabled("referrals"))
precondition(NSClassFromString("ClikgatePushExtras") != nil, "the push module isn't linked")
print("ClikgatePush: linked with -ObjC, without a call")
SWIFT
cat > "$WORK/all/main.swift" <<'SWIFT'
import Clikgate
import ClikgateEngage
import ClikgateEngageBlocks
import ClikgateMessages
import ClikgatePush

_ = ClikgateEngage.self
_ = ClikgateMessages.self
Clikgate.shared.setPushOptOut(false)
precondition(ClikgateEngageBlocks.install(), "the blocks don't fit the in-app messages they came with")
print("ClikgateEngageBlocks \(ClikgateEngageBlocks.version): installed")
SWIFT
cat > "$WORK/extension/NotificationService.swift" <<'SWIFT'
import ClikgateNotificationService
import UserNotifications

final class NotificationService: ClikgateNotificationService {}

final class OwnService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        ClikgateNotificationService.attachImage(to: request) { contentHandler($0) }
    }
}
SWIFT

build() { # $1 = folder in WORK, $2 = device | simulator, $3... = modules; more flags in FLAGS
  local what="$1" where="$2"; shift 2
  local sdk=iphoneos target=arm64-apple-ios13.0 slice=ios-arm64
  [ "$where" = device ] || { sdk=iphonesimulator; target=arm64-apple-ios13.0-simulator; slice=ios-arm64_x86_64-simulator; }
  local search=() module
  for module in "$@"; do
    [ -d "$OUT/$module.xcframework/$slice/$module.framework" ] || { echo "error: $module.xcframework has no $slice" >&2; exit 1; }
    search+=(-F "$OUT/$module.xcframework/$slice")
  done
  xcrun swiftc -sdk "$(xcrun -sdk $sdk --show-sdk-path)" -target "$target" -O -module-cache-path "$WORK/cache" \
    -module-name Consumer "${search[@]}" ${FLAGS:-} -Xlinker -dead_strip -o "$WORK/$what-$where" "$WORK/$what"/*.swift
  echo "$what, $where: built with $*"
}

run() { # $1 = folder in WORK
  [ -n "${SIMULATOR_ID:-}" ] || return 0
  xcrun simctl spawn "$SIMULATOR_ID" "$WORK/$1-simulator"
}

for where in device simulator; do
  build core $where Clikgate
  build push $where Clikgate ClikgatePush
  build all $where Clikgate ClikgateEngage ClikgateMessages ClikgateEngageBlocks ClikgatePush
  # (Xcode names each framework added to the target on the linker's command line; -ObjC covers only those, not one the
  # linker finds through an import)
  FLAGS="-Xlinker -ObjC -framework ClikgatePush" build quiet $where Clikgate ClikgatePush
  FLAGS="-emit-library -application-extension" build extension $where ClikgateNotificationService
done
run core
run push
run all
run quiet
echo "The XCFrameworks build into an app and an extension${SIMULATOR_ID:+, and run}."
