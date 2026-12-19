#!/usr/bin/env bash
# Builds Clikgate.xcframework (core) and ClikgateEngage.xcframework (the Engage features; one SPM
# product / one pod since 2.1.0, two modules) — static, library evolution enabled — from the Swift package.
# Then ClikgateMessages.xcframework: the in-app messages add-on, Clikgate Engage (SPM product `ClikgateEngage`,
# `pod 'ClikgateEngage'`). Its binary is named after its module, `ClikgateMessages`, because
# ClikgateEngage.xcframework is already the Engage helpers of the SDK itself; it needs both of those next to it.
# And the optional modules, each from its own product: ClikgatePush.xcframework (needs Clikgate.xcframework),
# ClikgateNotificationService.xcframework (for a Notification Service Extension; needs nothing) and
# ClikgateEngageBlocks.xcframework (the Question and Reveal blocks; needs ClikgateMessages.xcframework, same version).
#
#   ios/scripts/build_xcframework.sh [output-dir]      # default: ios/build/xcframework
#
# Steps: `xcodebuild archive` the package's `Clikgate` scheme (the one product: both modules) for iOS
# devices and the simulator with BUILD_LIBRARY_FOR_DISTRIBUTION=YES; then per module wrap its own
# object file + .swiftinterface into a static <Module>.framework and `xcodebuild -create-xcframework`.
# The core framework carries PrivacyInfo.xcprivacy. Binary (XCFramework) installs link both frameworks;
# SPM and CocoaPods installs get both from the one product / pod.
# Each module and its main type share a name (`Clikgate`, `ClikgateEngage`);
# `-alias-module-names-in-module-interface` keeps the emitted .swiftinterface files buildable
# (swiftlang/swift#56573).
# Outputs: <Module>.xcframework and a zip + SwiftPM checksum of each, <Module>-<version>.xcframework.zip: Clikgate,
# ClikgatePush and ClikgateNotificationService with the SDK's version, ClikgateEngage with its own (the same),
# ClikgateMessages and ClikgateEngageBlocks with the add-on's. The SDK's two are archived exactly as before; every other
# product is archived on its own (its own scheme). check_xcframework.sh builds and runs an app with the result.
# Prints the size of each device binary (arm64 slice) at the end.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-$IOS_DIR/build/xcframework}"
WORK="$OUT/work"
DERIVED="$WORK/DerivedData"
VERSION="$(sed -n 's/.*sdkVersion = "\(.*\)".*/\1/p' "$IOS_DIR/Sources/Clikgate/Public/Clikgate.swift" | head -1)"
ENGAGE_VERSION="$(sed -n 's/.*static var version: String { "\(.*\)" }.*/\1/p' "$IOS_DIR/Sources/ClikgateEngage/ClikgateEngage.swift" | head -1)"
MESSAGES_VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$IOS_DIR/Sources/ClikgateMessages/Bridge/AddOn.swift" | head -1)"
BLOCKS_VERSION="$(sed -n 's/.*static let version = "\(.*\)".*/\1/p' "$IOS_DIR/Sources/ClikgateEngageBlocks/UI/Install.swift" | head -1)"
[ -n "$VERSION" ] && [ -n "$ENGAGE_VERSION" ] && [ -n "$MESSAGES_VERSION" ] && [ -n "$BLOCKS_VERSION" ] || { echo "could not read the core / Engage / add-on / blocks versions" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$WORK"

archive() { # $1 = scheme, $2 = destination, $3 = archive name, $4... = more build settings
  local scheme="$1"; shift
  xcodebuild archive \
    -scheme "$scheme" \
    -destination "$1" \
    -archivePath "$WORK/$2.xcarchive" \
    -derivedDataPath "$DERIVED/$2" \
    -configuration Release \
    SKIP_INSTALL=NO \
    SWIFT_OPTIMIZATION_LEVEL=-Osize \
    DEAD_CODE_STRIPPING=YES \
    BUILD_LIBRARY_FOR_DISTRIBUTION=YES \
    SWIFT_SERIALIZE_DEBUGGING_OPTIONS=NO \
    OTHER_SWIFT_FLAGS="-Xfrontend -alias-module-names-in-module-interface" \
    "${@:3}" \
    -quiet
}

make_framework() { # $1 = module, $2 = archive name, $3 = platform dir (Release-iphoneos / -iphonesimulator), $4 = version, $5 = scheme
  local name="$1" arch="$2" platform="$3" version="$4" scheme="${5:-Clikgate}"
  local fw="$WORK/$arch/$name.framework"
  local obj
  obj="$(find "$WORK/$arch.xcarchive" -name "$name.o" | head -1)"
  [ -n "$obj" ] || { echo "$name.o not found in $arch archive" >&2; exit 1; }
  local module
  module="$(find "$DERIVED/$arch/Build/Intermediates.noindex/ArchiveIntermediates/$scheme/BuildProductsPath/$platform" -maxdepth 1 -name "$name.swiftmodule" -type d | head -1)"
  [ -n "$module" ] || { echo "$name.swiftmodule not found for $platform" >&2; exit 1; }

  mkdir -p "$fw/Modules"
  libtool -static -o "$fw/$name" "$obj"
  # No debug info in what ships: it carries the build machine's source paths (release scan,
  # scripts/scan_release_packages.py). The symbol table stays, so crash reports still symbolicate.
  strip -S "$fw/$name"
  cp -R "$module" "$fw/Modules/"
  # Only the textual interfaces are needed with library evolution; drop compiled modules, and the
  # API digester's .abi.json / source info, which list the build machine's source paths.
  find "$fw/Modules/$name.swiftmodule" \( -name '*.swiftmodule' -o -name '*.abi.json' -o -name '*.swiftsourceinfo' \) -type f -delete
  if [ "$name" = Clikgate ] || [ "$name" = ClikgateMessages ]; then
    cp "$IOS_DIR/Sources/$name/Resources/PrivacyInfo.xcprivacy" "$fw/PrivacyInfo.xcprivacy"
  fi
  local bundle_id="com.clikgate.sdk"
  [ "$name" = Clikgate ] || bundle_id="com.clikgate.engage"
  case "$name" in
    ClikgateMessages) bundle_id="com.clikgate.messages" ;;
    ClikgatePush) bundle_id="com.clikgate.push" ;;
    ClikgateNotificationService) bundle_id="com.clikgate.notificationservice" ;;
    ClikgateEngageBlocks) bundle_id="com.clikgate.engageblocks" ;;
  esac
  cat > "$fw/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>${name}</string>
  <key>CFBundleIdentifier</key><string>${bundle_id}</string>
  <key>CFBundleName</key><string>${name}</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>${version}</string>
  <key>MinimumOSVersion</key><string>13.0</string>
</dict>
</plist>
PLIST
}

build_module() { # $1 = module, $2 = version, $3 = archive prefix (default ios: archives ios, ios-simulator), $4 = scheme
  local name="$1" version="$2" prefix="${3:-ios}" scheme="${4:-Clikgate}"
  make_framework "$name" "$prefix" Release-iphoneos "$version" "$scheme"
  make_framework "$name" "$prefix-simulator" Release-iphonesimulator "$version" "$scheme"

  echo "==> $name: creating XCFramework"
  xcodebuild -create-xcframework \
    -framework "$WORK/$prefix/$name.framework" \
    -framework "$WORK/$prefix-simulator/$name.framework" \
    -output "$OUT/$name.xcframework"

  (cd "$OUT" && zip -qry "$name-${version}.xcframework.zip" "$name.xcframework")
  swift package compute-checksum "$OUT/$name-${version}.xcframework.zip" > "$OUT/$name-${version}.xcframework.zip.sha256" 2>/dev/null || true
}

report_size() { # $1 = module
  local bin="$OUT/$1.xcframework/ios-arm64/$1.framework/$1"
  [ -f "$bin" ] || return 0
  echo "$1 device static library (arm64): $(stat -f%z "$bin") bytes"
  local stripped="$WORK/$1.stripped"
  cp "$bin" "$stripped" && strip -S -x "$stripped" 2>/dev/null || true
  echo "$1 device static library without debug symbols: $(stat -f%z "$stripped") bytes"
  echo "$1 text+data linked into an app:"
  size -m "$bin" | awk '/Section __text|Section __const|Section __data|Section __cstring/ {print "  " $0}' | head -8 || true
}

echo "==> Clikgate (core + Engage modules): archiving for iOS devices"
archive Clikgate "generic/platform=iOS" ios
echo "==> Clikgate (core + Engage modules): archiving for iOS Simulator"
archive Clikgate "generic/platform=iOS Simulator" ios-simulator
build_module Clikgate "$VERSION"
build_module ClikgateEngage "$ENGAGE_VERSION"

echo "==> Clikgate Engage add-on (ClikgateMessages module): archiving for iOS devices"
archive ClikgateEngage "generic/platform=iOS" addon
echo "==> Clikgate Engage add-on (ClikgateMessages module): archiving for iOS Simulator"
archive ClikgateEngage "generic/platform=iOS Simulator" addon-simulator
build_module ClikgateMessages "$MESSAGES_VERSION" addon ClikgateEngage

optional() { # $1 = module (its product's scheme has the same name), $2 = version, $3... = more build settings
  local name="$1" version="$2"; shift 2
  echo "==> $name: archiving for iOS devices and the iOS Simulator"
  archive "$name" "generic/platform=iOS" "$name" "$@"
  archive "$name" "generic/platform=iOS Simulator" "$name-simulator" "$@"
  build_module "$name" "$version" "$name" "$name"
}
optional ClikgatePush "$VERSION"
# (It runs in an app extension: only what extensions may use)
optional ClikgateNotificationService "$VERSION" APPLICATION_EXTENSION_API_ONLY=YES
optional ClikgateEngageBlocks "$BLOCKS_VERSION"

ALL="Clikgate ClikgateEngage ClikgateMessages ClikgatePush ClikgateNotificationService ClikgateEngageBlocks"
echo "==> Done, in $OUT: $ALL"
for name in $ALL; do report_size "$name"; done
rm -rf "$WORK/DerivedData"
