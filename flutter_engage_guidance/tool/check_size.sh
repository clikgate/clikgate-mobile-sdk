#!/usr/bin/env bash
# The size of clikgate_engage_guidance as an app gets it, and its limits: at most 75 KB on Android and 120 KB on iOS
# of compressed download (product decisions: they are never raised to make a build pass). The
# add-on is Dart only (no native code), drawn with Clikgate Engage for Flutter, which this package doesn't change, so
# Engage doesn't grow because of it.
#
# What is counted: the Dart code, compressed with gzip -9 (as Clikgate Engage for Flutter counts its own): an app with
# Engage and this package (tool/size_app/lib/main_guidance.dart, which uses the whole public API) minus the same app
# without it (main_base.dart, Engage's own size app), both compiled ahead of time for a release build for arm64 with
# tree shaking, exactly as `flutter build` compiles an app's Dart code.
#
# Usage: tool/check_size.sh [--ios] [--keep]
#   --ios    also measure iOS arm64 (needs macOS with Xcode's command-line tools)
#   --keep   keep the build folder and say where it is
# FLUTTER (env) names the flutter binary (default: flutter on PATH, else ~/fvm/versions/3.35.4).
# Each compile takes a few minutes and about 2 GB of memory: on a shared machine run it through a lock.
set -euo pipefail

LIMIT_ANDROID_KB=75
LIMIT_IOS_KB=120

here="$(cd "$(dirname "$0")/.." && pwd)"
FLUTTER="${FLUTTER:-$(command -v flutter || echo "$HOME/fvm/versions/3.35.4/bin/flutter")}"
IOS=0
KEEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --ios) IOS=1; shift ;;
    --keep) KEEP=1; shift ;;
    -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

app="$here/tool/size_app"
work="$(mktemp -d)"
if [ $KEEP = 1 ]; then echo "build folder: $work"; else trap 'rm -rf "$work"' EXIT; fi
packed() { gzip -9 -c "$1" | wc -c | tr -d ' '; }
bytes() { wc -c < "$1" | tr -d ' '; }
kb() { awk "BEGIN { printf \"%.1f\", $1 / 1024 }"; }

(cd "$app" && { "$FLUTTER" pub get --offline >/dev/null 2>&1 || "$FLUTTER" pub get >/dev/null; })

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
report() { # platform base-file full-file limit-kb
  local dart raw
  dart=$(( $(packed "$3") - $(packed "$2") ))
  raw=$(( $(bytes "$3") - $(bytes "$2") ))
  printf "%s arm64: the guidance add-on is %s KB of compressed download (limit %s KB), %s KB not compressed\n" \
    "$1" "$(kb "$dart")" "$4" "$(kb "$raw")"
  if [ "$dart" -gt $(($4 * 1024)) ]; then
    echo "FAIL: $1: $(kb "$dart") KB of compressed download is over the limit of $4 KB"
    fail=1
  fi
}

android base main_base.dart
android guidance main_guidance.dart
report Android "$work/android-base/arm64-v8a/app.so" "$work/android-guidance/arm64-v8a/app.so" "$LIMIT_ANDROID_KB"
if [ $IOS = 1 ]; then
  ios base main_base.dart
  ios guidance main_guidance.dart
  report iOS "$work/ios-base/App" "$work/ios-guidance/App" "$LIMIT_IOS_KB"
fi
version="$(sed -n 's/^version: //p' "$here/pubspec.yaml")"
[ $fail = 0 ] && echo "Size OK: clikgate_engage_guidance $version is within its limits."
exit $fail
