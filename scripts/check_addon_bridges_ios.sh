#!/usr/bin/env bash
# Type-checks and measures the Swift side of the Flutter and React Native bridges over the iOS rich push and
# guidance add-ons, without building the add-ons: each bridge is compiled for arm64 (-Osize, as the pods' release
# builds) against a stand-in module that declares the add-on's public API (scripts/addon-standins). It prints each
# bridge's code and data (__TEXT and __DATA sections of the object), as they are and compressed with gzip -9, the
# figures the packages' size checks take. The Objective-C++ half of a React Native bridge needs React Native's
# generated headers and is measured in an example build.
#
# When the add-on's own sources are in this repository (ios/Sources/<module>, or under ADDON_SOURCES=<folder holding
# the add-on module folders>), each public line of its stand-in
# (white space removed, cut at its body's `{`) must appear in them: a bridge calling something the add-on doesn't
# have fails here. Without the sources that step is skipped, and says so.
#
# Needs macOS with the Xcode command-line tools and python3, and Flutter's engine artefacts (fvm, Flutter 3.35.4).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
flutter_fw="${FLUTTER_FRAMEWORK:-$HOME/fvm/versions/3.35.4/bin/cache/artifacts/engine/ios-release/Flutter.xcframework/ios-arm64}"
fail=0

standin() { # module
  xcrun swiftc -Osize -target arm64-apple-ios13.0 -sdk "$sdk" -parse-as-library -module-name "$1" \
    -emit-module -emit-module-path "$work/$1.swiftmodule" -c "$root/scripts/addon-standins/$1.swift" -o "$work/$1.o"
  local sources="${ADDON_SOURCES:-$root/ios/Sources}/$1"
  if [ -d "$sources" ]; then
    python3 - "$root/scripts/addon-standins/$1.swift" "$sources" <<'PY' || fail=1
import pathlib, re, sys
standin, sources = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
code = ''.join(re.sub(r'\s', '', l) for f in sorted(sources.rglob('*.swift'))
               for l in f.read_text().splitlines() if not l.strip().startswith('//'))
missing = [l.strip() for l in standin.read_text().splitlines()
           if re.match(r'\s*(@MainActor\s+)?public\s', l) and not l.strip().startswith('public enum')
           and re.sub(r'\s', '', l.split('{')[0]).replace('@MainActor', '') not in code.replace('@MainActor', '').replace('@discardableResult', '')]
for m in missing:
    print(f'FAIL: {sources.name} has no `{m.split("{")[0].strip()}`')
sys.exit(1 if missing else 0)
PY
  else
    echo "skipped: ios/Sources/$1 is not in this checkout, so the stand-in wasn't compared with the add-on"
  fi
}

bridge() { # label module-name standin-module extra-flags... -- files...
  local label="$1" module="$2" standin_module="$3"; shift 3
  local flags=()
  while [ "$1" != "--" ]; do flags+=("$1"); shift; done; shift
  local out="$work/$module.o"
  if ! xcrun swiftc -Osize -target arm64-apple-ios13.0 -sdk "$sdk" -I "$work" -module-name "$module" \
      -parse-as-library -wmo -c "$@" -o "$out" ${flags[@]+"${flags[@]}"} 2>"$work/$module.log"; then
    cat "$work/$module.log"; echo "FAIL: $label doesn't compile against the stand-in of $standin_module"; fail=1; return
  fi
  read -r raw packed < <(python3 "$root/scripts/macho_code_data.py" "$out")
  printf '%-44s %6s bytes, %5s compressed\n' "$label" "$raw" "$packed"
}

standin ClikgateRichPush
standin ClikgateGuidance
echo "--- Swift side of each bridge, arm64 -Osize: code and data"
bridge "Flutter rich push plugin" clikgate_rich_push ClikgateRichPush -F "$flutter_fw" -- \
  "$root/flutter_rich_push/ios/clikgate_rich_push/Sources/clikgate_rich_push/ClikgateRichPushPlugin.swift"
bridge "React Native rich push (Swift part)" ClikgateReactNativeRichPush ClikgateRichPush -- \
  "$root/react-native-rich-push/ios/ClikgateRichPushRN.swift"
bridge "React Native guidance (Swift part)" ClikgateReactNativeEngageGuidance ClikgateGuidance -- \
  "$root/react-native-engage-guidance/ios/ClikgateEngageGuidanceRN.swift"
exit $fail
