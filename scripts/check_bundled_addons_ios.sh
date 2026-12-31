#!/usr/bin/env bash
# Compiles the bundled iOS copies of the React Native and Flutter wrappers the way their pods put them together, one
# module per pod, each against the modules of the pods it depends on, for arm64 iOS 13 with the pods' compilation
# conditions:
#
#   ClikgateReactNative             react-native/ios/BundledSDK
#   ClikgateReactNativeEngage       react-native-engage/ios/BundledSDK
#   ClikgateReactNativeEngageGuidance  react-native-engage-guidance/ios/BundledSDK (+ the Objective-C header its
#                                   Objective-C++ glue imports, checked for the calls it makes)
#   ClikgateReactNativeRichPush     react-native-rich-push/ios/BundledSDK + ClikgateRichPushRN.swift
#   clikgate_flutter                flutter/ios/BundledSDK + the plugin's Swift
#   clikgate_rich_push              flutter_rich_push/ios/BundledSDK + the plugin's Swift
#
# So a rewrite in scripts/bundle_ios_sdk.py that points at a module of the wrong name, or an add-on that needs
# something its wrapper's pods don't carry, fails here and not in an app's build. React Native's Objective-C++ halves
# need React Native's generated headers and are built in an example app.
#
# Needs macOS with the Xcode command-line tools and Flutter's engine artefacts (fvm, Flutter 3.35.4). A few minutes.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
flutter_fw="${FLUTTER_FRAMEWORK:-$HOME/fvm/versions/3.35.4/bin/cache/artifacts/engine/ios-release/Flutter.xcframework/ios-arm64}"

module() { # name flags... -- folders/files...
  local name="$1"; shift
  local flags=()
  while [ "$1" != "--" ]; do flags+=("$1"); shift; done; shift
  local files=()
  while IFS= read -r f; do files+=("$f"); done < <(for x in "$@"; do if [ -d "$x" ]; then find "$x" -name '*.swift'; else echo "$x"; fi; done | sort)
  if ! xcrun swiftc -target arm64-apple-ios13.0 -sdk "$sdk" -I "$work" -F "$flutter_fw" -module-name "$name" \
      -parse-as-library -wmo -Osize -swift-version 5 -D CLIKGATE_BUNDLED_SDK \
      -emit-module -emit-module-path "$work/$name.swiftmodule" -emit-objc-header -emit-objc-header-path "$work/$name-Swift.h" \
      -c -o "$work/$name.o" ${flags[@]+"${flags[@]}"} "${files[@]}" 2>"$work/$name.log"; then
    grep -E "error:" "$work/$name.log" | head -30; echo "FAIL: $name doesn't compile"; exit 1
  fi
  printf '%-36s %4s Swift files, object %8s bytes\n' "$name" "${#files[@]}" "$(wc -c < "$work/$name.o" | tr -d ' ')"
}
has() { # header text...
  local h="$work/$1-Swift.h"; shift
  for t in "$@"; do grep -q -- "$t" "$h" || { echo "FAIL: $(basename "$h") lacks '$t'"; exit 1; }; done
}

module ClikgateReactNative -D CLIKGATE_POD_SINGLE_MODULE -- "$root/react-native/ios/BundledSDK"
module ClikgateReactNativeEngage -- "$root/react-native-engage/ios/BundledSDK"
module ClikgateReactNativeEngageGuidance -- "$root/react-native-engage-guidance/ios/BundledSDK"
has ClikgateReactNativeEngageGuidance "SWIFT_CLASS_NAMED(\"ClikgateGuidance\")" "+ (void)install;" "+ (void)addAnchorFinder:"
module ClikgateReactNativeRichPush -- "$root/react-native-rich-push/ios/BundledSDK" "$root/react-native-rich-push/ios/ClikgateRichPushRN.swift"
has ClikgateReactNativeRichPush "installWithSigningKeys:" "listen:" "handle:"
module clikgate_flutter -D CLIKGATE_POD_SINGLE_MODULE -- "$root/flutter/ios/BundledSDK" "$root/flutter/ios/clikgate_flutter/Sources/clikgate_flutter"
module clikgate_rich_push -- "$root/flutter_rich_push/ios/BundledSDK" "$root/flutter_rich_push/ios/clikgate_rich_push/Sources/clikgate_rich_push"
echo "bundled iOS add-ons compile in their wrappers' modules"
