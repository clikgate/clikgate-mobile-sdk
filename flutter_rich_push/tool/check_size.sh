#!/usr/bin/env bash
# The size of clikgate_rich_push as an app gets it, and its limits: Android at most 98 KB (the core-only add-on
# Flutter apps need, with its network waits and data saver, plus the bridge, with a margin); iOS at most 285 KB (the
# native rich push add-on plus the bridge). The limits are product decisions: they are never raised to make a build pass.
# Clikgate Engage for Flutter and the Clikgate SDK for Flutter don't grow because of this package (it changes neither).
#
# What is counted, per platform:
#   1. the Dart code, compressed with gzip -9 (as Clikgate Engage for Flutter counts its own): an app with the
#      Clikgate SDK and this package (tool/size_app/lib/main_rich_push.dart, which uses the whole public API) minus
#      the same app without it (main_base.dart), both compiled ahead of time for a release build for arm64 with tree
#      shaking, exactly as `flutter build` compiles an app's Dart code;
#   2. the plugin's native side as built, not compressed: Android its classes as a .dex (d8 --release, before the
#      app's own shrinking, so an upper bound), iOS the code and data of the Swift class for arm64 -Osize; both from
#      scripts/check_addon_bridges_android.sh and scripts/check_addon_bridges_ios.sh, written down below with the
#      checksum of the two files: when either changes, this check fails until it is measured again;
#   3. the native add-on the plugin brings, as built, not compressed, as the add-ons' own size checks measure it
#      (android/scripts/check_size.sh, ios/scripts/check_size.sh): Android com.clikgate:clikgate-rich-push-core after
#      R8 in an app with the Clikgate SDK alone; iOS the add-on's app part plus its notification service and content
#      extensions. Written down below with the version it was measured for: another version fails until measured
#      again.
# Native parts are counted as built (the way their ceilings are set), the Dart code compressed. A part that wasn't
# measured is never counted as fitting: the check fails and says which.
#
# Usage: tool/check_size.sh [--ios] [--keep] [--from <folder>]
#   --ios    also measure iOS arm64 (needs macOS with Xcode's command-line tools)
#   --keep   keep the build folder and say where it is
#   --from   compile nothing: report from a build folder kept by an earlier run
# FLUTTER (env) names the flutter binary (default: flutter on PATH, else ~/fvm/versions/3.35.4).
# Each compile takes a few minutes and about 2 GB of memory: on a shared machine run it through a lock.
set -euo pipefail

LIMIT_ANDROID_KB=98
LIMIT_IOS_KB=285
ADDON_VERSION=1.0.0
ADDON_IOS_VERSION=1.0.0
# 2. The plugin's native side, as built (bytes); empty: not measured yet. Measured 2026-12-31: Android .dex 7,372
# (3,770 compressed); iOS 19,233 (6,206 compressed).
GLUE_ANDROID_BYTES=7372
GLUE_IOS_BYTES=19233
GLUE_SOURCES_SHA=10001d50a993f4add07195f198e03be63177a62c41ef5c092fb7da9d2392741e
# 3. The native add-on, as built (bytes); empty: not measured yet. Android: 89.2 KB (91,388 bytes) as
# android/scripts/check_size.sh measures clikgate-rich-push-core 1.0.0 ("Rich push for apps without native Clikgate
# Engage"), with its network waits, data saver and the tap that starts the app (2026-12-31). iOS: 260.6 KB for
# ClikgateRichPush 1.0.0 (app side 72.3, service extension 139.4, content extension 48.8), as its own size check
# printed it (2026-12-31). ADDON_ANDROID_SOURCES_SHA: the core-only add-on's sources when it was measured; the check
# fails when they change, so the figure is measured again rather than going stale.
ADDON_ANDROID_BYTES=91388
ADDON_ANDROID_SOURCES_SHA=e6f18a8b7c933147c80b0769cb77a6180800a12dbd15593a9e3ce48a3df58e32
ADDON_IOS_BYTES=266804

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
    -h|--help) sed -n '2,33p' "$0"; exit 0 ;;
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
report() { # platform base-file full-file limit-kb glue-bytes addon-bytes addon-version
  local dart total
  dart=$(( $(packed "$3") - $(packed "$2") ))
  [ "$dart" -lt 0 ] && dart=0 # the add-on's Dart code is a few hundred bytes: compression can make it come out below 0
  printf "%s arm64, compressed: Dart code %s KB" "$1" "$(kb "$dart")"
  if [ -z "$5" ] || [ -z "$6" ]; then
    printf "; native side %s; native add-on %s\n" "${5:+$(kb "$5") KB}" "${6:+$(kb "$6") KB}"
    echo "FAIL: $1: not measured: $([ -z "$5" ] && echo "the plugin's native side; ")$([ -z "$6" ] && echo "the native add-on $7; ")write the figures into tool/check_size.sh"
    fail=1
    return
  fi
  total=$((dart + $5 + $6))
  printf " + native side %s KB + native add-on %s KB (both as built) = %s KB (limit %s KB)\n" "$(kb "$5")" "$(kb "$6")" "$(kb "$total")" "$4"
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
addon_dir="$here/../android/clikgate-rich-push-core"
if [ -n "$ADDON_ANDROID_SOURCES_SHA" ] && [ -d "$addon_dir" ]; then
  addon_now="$(cd "$addon_dir" && find src/main build.gradle.kts consumer-rules.pro -type f | LC_ALL=C sort | xargs cat | sha)"
  if [ "$addon_now" != "$ADDON_ANDROID_SOURCES_SHA" ]; then
    echo "FAIL: the core-only Android add-on changed since it was measured (now $addon_now): run android/scripts/check_size.sh and set ADDON_ANDROID_BYTES again"
    fail=1
  fi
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
  "$GLUE_ANDROID_BYTES" "$ADDON_ANDROID_BYTES" "$ADDON_VERSION"
if [ $IOS = 1 ]; then
  if [ -z "$FROM" ]; then
    ios base main_base.dart
    ios addon main_rich_push.dart
  fi
  report iOS "$work/ios-base/App" "$work/ios-addon/App" "$LIMIT_IOS_KB" "$GLUE_IOS_BYTES" "$ADDON_IOS_BYTES" "$ADDON_IOS_VERSION"
fi
[ $fail = 0 ] && echo "Size OK: clikgate_rich_push $pubspec_version is within its limits."
exit $fail
