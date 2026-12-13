#!/usr/bin/env bash
# Runs the iOS glue's values hub (ios/ClikgateValuesRN.swift, exactly as shipped) on the Mac, with the Clikgate
# Engage add-on and JavaScript played by scripts/ios-values-check/: a question goes out with a number and the
# names, the answer comes back by name and as text only, late and second answers are dropped, a run of the
# JavaScript that ends answers its open questions with nothing, and four thousand questions asked from many
# threads each get their own answer exactly once.
#
# The hub imports only the add-on and Foundation, so no simulator and no Xcode project is needed: three files
# compiled with swiftc for the Mac, a few seconds. (Its type-check for iOS, with complete concurrency checking,
# is scripts/check_ios_glue.sh.) Needs macOS with the Xcode command-line tools; elsewhere it
# says that it was skipped and exits 0. It writes only to a new temporary directory.
#
# Usage: react-native-engage/scripts/check_ios_values.sh
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PKG="$(cd "$HERE/.." && pwd)"

if [ "$(uname -s)" != "Darwin" ] || ! command -v xcrun >/dev/null 2>&1 || ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "check_ios_values: skipped (needs macOS with the Xcode command-line tools)."
  exit 0
fi

WORK="$(mktemp -d -t clikgate-ios-values)"
xcrun swiftc -parse-as-library -swift-version 5 -module-name ClikgateMessages \
  -emit-module -emit-module-path "$WORK/ClikgateMessages.swiftmodule" \
  -emit-object -o "$WORK/addon.o" "$HERE/ios-values-check/AddOnStandIn.swift"
xcrun swiftc -swift-version 5 -I "$WORK" -module-name ValuesCheck \
  -o "$WORK/check" "$PKG/ios/ClikgateValuesRN.swift" "$HERE/ios-values-check/main.swift" "$WORK/addon.o"
"$WORK/check"
