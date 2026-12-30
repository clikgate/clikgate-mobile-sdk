#!/usr/bin/env bash
# The size of clikgate_rich_push as an app gets it, and its limits: at most 65 KB (Android) and 130 KB (iOS) of
# compressed download. The limits are the owner's decision and never change without the owner. Clikgate Engage for
# Flutter and the Clikgate SDK for Flutter don't grow because of this package (it changes neither).
#
# What is counted, per platform, compressed with gzip -9 (the compression a store download carries):
#   1. the Dart code: an app with the Clikgate SDK and this package (tool/size_app/lib/main_rich_push.dart, which uses
#      the whole public API) minus the same app without it (main_base.dart), both compiled ahead of time for a
#      release build for arm64 with tree shaking, exactly as `flutter build` compiles an app's Dart code;
#   2. the plugin's native side (one Kotlin class on Android, one Swift class on iOS), measured once and written
#      down below with the checksum of the two files: when either changes, this check fails until it is measured
#      again;
#   3. the native rich push add-on the plugin brings, with everything it brings that the app doesn't already have:
#      on Android com.clikgate:clikgate-engage-rich-push after the app's shrinker; on iOS the add-on's app part plus
#      its notification service and content extensions. Taken from the
#      native add-ons' own size checks (android/ and ios/ of this repository), and written down below with the
#      add-on version they were measured for: a different version fails until measured again.
# A part that wasn't measured is never counted as fitting: the check fails and says which.
#
# Usage: tool/check_size.sh [--ios] [--keep] [--from <folder>]
#   --ios    also measure iOS arm64 (needs macOS with Xcode's command-line tools)
#   --keep   keep the build folder and say where it is
#   --from   compile nothing: report from a build folder kept by an earlier run
# FLUTTER (env) names the flutter binary (default: flutter on PATH, else ~/fvm/versions/3.35.4).
# Each compile takes a few minutes and about 2 GB of memory: on a shared machine run it through a lock.
set -euo pipefail

LIMIT_ANDROID_KB=65
LIMIT_IOS_KB=130
# The Android add-on carries the native Engage version; the iOS app part and extensions have their own line
ADDON_VERSION=1.2.0
ADDON_IOS_VERSION=1.0.0
# 2. The plugin's native side, compressed (gzip -9); empty: not measured yet. iOS measured 2026-12-30 with
# scripts/check_addon_bridges_ios.sh (code and data of the Swift class, arm64 -Osize: 14,218 bytes, 4,455 compressed).
# Android: measured once the add-on it calls can be built with it.
GLUE_ANDROID_PACKED_BYTES=
GLUE_IOS_PACKED_BYTES=4455
GLUE_SOURCES_SHA=eb39d48adc1b56f52be3e6b0ca4cb6118db5bb39d8f05a1f399bf28578a99563
# 3. The native add-on at ADDON_VERSION, compressed (gzip -9); empty: not measured yet
ADDON_ANDROID_PACKED_BYTES=
ADDON_IOS_PACKED_BYTES=

here="$(cd "$(dirname "$0")/.." && pwd)"
FLUTTER="${FLUTTER:-$(command -v flutter || echo "$HOME/fvm/versions/3.35.4/bin/flutter")}"
IOS=0
KEEP=0
FROM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ios) IOS=1; shift ;;
    --keep) KEEP=1; shift ;;
    --from) FROM="$2"; shift 2 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

app="$here/tool/size_app"
if [ -n "$FROM" ]; then
  work="$FROM"
  [ -f "$work/ios-addon/App" ] && IOS=1
else
  work="$(mktemp -d)"
  if [ $KEEP = 1 ]; then echo "build folder: $work"; else trap 'rm -rf "$work"' EXIT; fi
fi
bytes() { wc -c < "$1" | tr -d ' '; }
packed() { gzip -9 -c "$1" | wc -c | tr -d ' '; }
kb() { awk "BEGIN { printf \"%.1f\", $1 / 1024 }"; }
sha() { if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }

[ -n "$FROM" ] || (cd "$app" && { "$FLUTTER" pub get --offline >/dev/null 2>&1 || "$FLUTTER" pub get >/dev/null; })

android() {
  (cd "$app" && "$FLUTTER" assemble --no-version-check --output="$work/android-$1" \
    -dTargetPlatform=android-arm64 -dBuildMode=release -dTargetFile="lib/$2" -dTreeShakeIcons=true \
    android_aot_bundle_release_android-arm64) > "$work/android-$1.log" 2>&1 || { cat "$work/android-$1.log"; return 1; }
}

ios() {
  rm -rf "$app/.dart_tool/flutter_build"
  (cd "$app" && "$FLUTTER" assemble --no-version-check --output="$work/ios-$1.out" \
    -dTargetPlatform=ios -dIosArchs=arm64 -dSdkRoot="$(xcrun --sdk iphoneos --show-sdk-path)" -dBuildMode=release \
    -dTargetFile="lib/$2" -dTreeShakeIcons=true aot_assembly_release) > "$work/ios-$1.log" 2>&1 || { cat "$work/ios-$1.log"; return 1; }
  mkdir -p "$work/ios-$1"
  cp "$(find "$app/.dart_tool/flutter_build" -path '*App.framework/App' | head -1)" "$work/ios-$1/App"
}

fail=0
report() { # platform base-file full-file limit-kb glue-packed addon-packed addon-version
  local dart total
  dart=$(( $(packed "$3") - $(packed "$2") ))
  printf "%s arm64, compressed: Dart code %s KB" "$1" "$(kb "$dart")"
  if [ -z "$5" ] || [ -z "$6" ]; then
    printf "; native side %s; native add-on %s\n" "${5:+$(kb "$5") KB}" "${6:+$(kb "$6") KB}"
    echo "FAIL: $1: not measured: $([ -z "$5" ] && echo "the plugin's native side; ")$([ -z "$6" ] && echo "the native add-on $7; ")write the figures into tool/check_size.sh"
    fail=1
    return
  fi
  total=$((dart + $5 + $6))
  printf " + native side %s KB + native add-on %s KB = %s KB (limit %s KB)\n" "$(kb "$5")" "$(kb "$6")" "$(kb "$total")" "$4"
  if [ "$total" -gt $(($4 * 1024)) ]; then
    echo "FAIL: $1: $(kb "$total") KB of compressed download is over the limit of $4 KB"
    fail=1
  fi
}

now="$(cat "$here/android/src/main/kotlin/com/clikgate/clikgate_rich_push/ClikgateRichPushPlugin.kt" \
  "$here/ios/clikgate_rich_push/Sources/clikgate_rich_push/ClikgateRichPushPlugin.swift" | sha)"
if [ -n "$GLUE_SOURCES_SHA" ] && [ "$now" != "$GLUE_SOURCES_SHA" ]; then
  echo "FAIL: the plugin's native side changed since it was measured (now $now): measure it again"
  fail=1
fi
pubspec_version="$(sed -n 's/^version: //p' "$here/pubspec.yaml")"
gradle_version="$(sed -n 's/.*clikgate.richPushVersion") ?: "\([^"]*\)".*/\1/p' "$here/android/build.gradle")"
if [ "$gradle_version" != "$ADDON_VERSION" ]; then
  echo "FAIL: the plugin brings the native add-on $gradle_version, measured for $ADDON_VERSION: measure it again"
  fail=1
fi

if [ -z "$FROM" ]; then
  android base main_base.dart
  android addon main_rich_push.dart
fi
report Android "$work/android-base/arm64-v8a/app.so" "$work/android-addon/arm64-v8a/app.so" "$LIMIT_ANDROID_KB" \
  "$GLUE_ANDROID_PACKED_BYTES" "$ADDON_ANDROID_PACKED_BYTES" "$ADDON_VERSION"
if [ $IOS = 1 ]; then
  if [ -z "$FROM" ]; then
    ios base main_base.dart
    ios addon main_rich_push.dart
  fi
  report iOS "$work/ios-base/App" "$work/ios-addon/App" "$LIMIT_IOS_KB" "$GLUE_IOS_PACKED_BYTES" "$ADDON_IOS_PACKED_BYTES" "$ADDON_IOS_VERSION"
fi
[ $fail = 0 ] && echo "Size OK: clikgate_rich_push $pubspec_version is within its limits."
exit $fail
