#!/usr/bin/env bash
# The size of Clikgate Engage for Flutter as an app gets it, and its limit: at most 547 KB of compressed download.
# The aim is 350 KB: trim toward it where that is cheap, and never by taking a feature out. The limit and the way
# it is measured are the owner's decision: neither changes without the owner.
#
# What is measured: an app that has the Clikgate SDK and the add-on, minus the same app with the Clikgate SDK
# alone (tool/size_app: lib/main_engage.dart and lib/main_base.dart). Both are compiled ahead of time for a
# release build for arm64, with tree shaking, exactly as `flutter build` compiles an app's Dart code (libapp.so
# on Android, App.framework on iOS). Each of the two files is then compressed (gzip -9, the compression a store
# download carries), and the difference of the compressed files is the add-on's Dart code in a download. So
# framework code that only the add-on brings into an app counts as the add-on's, and nothing an app of this kind
# already has does. main_engage.dart uses the add-on the way an app does, through its whole public API, so the
# measure covers everything the add-on reaches. The referral invite is a library of its own that an app with
# referrals asks for (package:clikgate_engage/referral_invite.dart); it uses the Clikgate SDK's referral
# features, which such an app carries already, and is not in the measure.
#
# The Question and Reveal blocks are an add-on of their own too (package:clikgate_engage/blocks.dart), which an
# app that shows them turns on with one call. They are measured apart, with a limit of their own: the app with the
# add-on and one text field (lib/main_field.dart), with that call (lib/main_blocks.dart) and without it, the
# difference compressed the same way. Nearly every app has a text field, and with it the keyboard code the blocks'
# short answer uses; in an app with no text field at all the blocks add about 15 KB more. Nothing of them is in the
# figure above, and they have no native side.
#
# To that the add-on's small native side is added, compressed the same way (one Kotlin class on Android, one
# Swift class on iOS): each was compiled alone and its sizes are written down below, with the checksum of the
# two files they were measured from. When either file changes this check fails until they are measured again:
#   Android: kotlinc against android.jar and Flutter's embedding; the class files, and gzip -9 of them (before
#            an app's own shrinking, so an upper bound).
#   iOS:     swiftc -O for arm64 against the iOS SDK and Flutter.xcframework; __TEXT plus __DATA of the object,
#            and gzip -9 of the code and data in them.
#
# The limit is held against that compressed figure, the whole of it compressed, on each platform measured. The
# same difference without compression (what the app takes on the phone's disk) is printed with it and goes into
# the release notes, and so do the instruction bytes of each of the add-on's libraries, to see where the size is.
#
# Usage: tool/check_size.sh [--ios] [--keep] [--from <folder>]
#   --ios    also measure iOS arm64 (needs macOS with Xcode's command-line tools; the Dart code is the same)
#   --keep   keep the build folder and say where it is
#   --from   compile nothing: report from a build folder kept by an earlier run
# FLUTTER (env) names the flutter binary (default: flutter on PATH, else ~/fvm/versions/3.35.4).
# Each compile takes a few minutes and about 2 GB of memory: on a shared machine run it through a lock.
set -euo pipefail

# 538: what is measured (iOS 537.5 KB, Android 507.5 KB) with stories reached from the public API (the player, the
# circles, the header and progress bars, story parts read from the manifest, their previews and events), taps on any
# block and their tap areas, wide-window layout, the app's own variables (filled in by the app, names reported, the
# cover in preview pictures) and the device condition. Before stories, taps and values: iOS
# 457.5 KB, Android 433.2 KB (limit 458)
#
# 2026-12-23: 538 -> 547. Measured that day with Flutter 3.35.4: version 3.0.0 is iOS 537.5 KB and Android 507.5 KB,
# as above; version 3.0.1 is iOS 541.4 KB and Android 513.2 KB, so its fixes had already taken it 3.4 KB past 538 on
# iOS, and the check had only been run for Android (538 held there). With settings and ended messages that the app's
# own keys sign, and the tighter caps on the phone, it is iOS 546.3 KB and Android 516.2 KB. 547 is that rounded up to
# a whole KB, the smallest raise that fits (0.7 KB of room on iOS). Swapping one widget for a smaller one was tried
# and gave 0.4 KB on iOS for 2.9 KB more on Android, so nothing was taken out. Run the check with --ios before every
# release: iOS is the larger of the two.
LIMIT_KB=547
AIM_KB=350
# The blocks add-on: what it measured when it was made, rounded up to the next 5 KB, on each platform
# (Android 53.0 KB, iOS 56.5 KB)
BLOCKS_LIMIT_KB_ANDROID=55
BLOCKS_LIMIT_KB_IOS=60
# iOS, measured 2026-12-03: Swift 6.2.4 -O for arm64 (__TEXT 26,999 + __DATA 6,024). The Swift file hasn't
# changed since.
# Android, measured 2026-12-23: Kotlin 2.1.21 against android-36 and Flutter 3.35.4's embedding (2 classes), after
# the plugin learnt to name a browser app itself when it opens a web page (before: 16,289 bytes, 7,104
# compressed; the same compiler gives 16,289 and 7,107 for the file as it was).
# Each as it is, and compressed (gzip -9)
NATIVE_ANDROID_BYTES=19063
NATIVE_ANDROID_PACKED_BYTES=8277
NATIVE_IOS_BYTES=33023
NATIVE_IOS_PACKED_BYTES=9614
NATIVE_SOURCES_SHA=26957e21e5d2728c59dc9d1badf7ac33a11e9b5a25808be99f2c69456258fe9b

here="$(cd "$(dirname "$0")/.." && pwd)"
FLUTTER="${FLUTTER:-$(command -v flutter || echo "$HOME/fvm/versions/3.35.4/bin/flutter")}"
DART="$(dirname "$FLUTTER")/cache/dart-sdk/bin/dart"
[ -x "$DART" ] || DART="$(dirname "$FLUTTER")/dart"
IOS=0
KEEP=0
FROM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --ios) IOS=1; shift ;;
    --keep) KEEP=1; shift ;;
    --from) FROM="$2"; shift 2 ;;
    -h|--help) sed -n '2,41p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

app="$here/tool/size_app"
if [ -n "$FROM" ]; then
  work="$FROM"
  [ -f "$work/ios-engage/App" ] && IOS=1
else
  work="$(mktemp -d)"
  if [ $KEEP = 1 ]; then echo "build folder: $work"; else trap 'rm -rf "$work"' EXIT; fi
fi
bytes() { wc -c < "$1" | tr -d ' '; }
packed() { gzip -9 -c "$1" | wc -c | tr -d ' '; }
kb() { awk "BEGIN { printf \"%.1f\", $1 / 1024 }"; }
sha() { if command -v sha256sum >/dev/null; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }

[ -n "$FROM" ] || (cd "$app" && { "$FLUTTER" pub get --offline >/dev/null 2>&1 || "$FLUTTER" pub get >/dev/null; })

# Compiles lib/$2 of the size app for Android arm64 and leaves the snapshot at $work/android-$1/arm64-v8a/app.so
android() {
  (cd "$app" && "$FLUTTER" assemble --no-version-check --output="$work/android-$1" \
    -dTargetPlatform=android-arm64 -dBuildMode=release -dTargetFile="lib/$2" -dTreeShakeIcons=true \
    -dExtraGenSnapshotOptions=--print-instructions-sizes-to="$work/$1.sizes.json" \
    android_aot_bundle_release_android-arm64) > "$work/android-$1.log" 2>&1 || { cat "$work/android-$1.log"; return 1; }
}

# The same for iOS arm64: $work/ios-$1/App
ios() {
  rm -rf "$app/.dart_tool/flutter_build"
  (cd "$app" && "$FLUTTER" assemble --no-version-check --output="$work/ios-$1.out" \
    -dTargetPlatform=ios -dIosArchs=arm64 -dSdkRoot="$(xcrun --sdk iphoneos --show-sdk-path)" -dBuildMode=release \
    -dTargetFile="lib/$2" -dTreeShakeIcons=true aot_assembly_release) > "$work/ios-$1.log" 2>&1 || { cat "$work/ios-$1.log"; return 1; }
  mkdir -p "$work/ios-$1"
  cp "$(find "$app/.dart_tool/flutter_build" -path '*App.framework/App' | head -1)" "$work/ios-$1/App"
}

fail=0
report() { # platform base-file full-file native-bytes native-bytes-compressed
  local base full dart total packed_dart packed_total
  base=$(bytes "$2"); full=$(bytes "$3")
  dart=$((full - base)); total=$((dart + $4))
  packed_dart=$(( $(packed "$3") - $(packed "$2") )); packed_total=$((packed_dart + $5))
  printf "%s arm64, compressed as a download carries it: Dart code %s KB + native side %s KB = %s KB (limit %s KB, aim %s KB)\n" \
    "$1" "$(kb "$packed_dart")" "$(kb "$5")" "$(kb "$packed_total")" "$LIMIT_KB" "$AIM_KB"
  printf "%s arm64, not compressed (on the phone's disk): the app alone %s KB, with Clikgate Engage %s KB: Dart code %s KB + native side %s KB = %s KB\n" \
    "$1" "$(kb "$base")" "$(kb "$full")" "$(kb "$dart")" "$(kb "$4")" "$(kb "$total")"
  if [ "$packed_total" -gt $((LIMIT_KB * 1024)) ]; then
    echo "FAIL: $1: $(kb "$packed_total") KB of compressed download is over the limit of $LIMIT_KB KB"
    fail=1
  fi
}

report_blocks() { # platform engage-file blocks-file
  local dart packed_dart BLOCKS_LIMIT_KB=$BLOCKS_LIMIT_KB_ANDROID
  [ "$1" = iOS ] && BLOCKS_LIMIT_KB=$BLOCKS_LIMIT_KB_IOS
  dart=$(( $(bytes "$3") - $(bytes "$2") ))
  packed_dart=$(( $(packed "$3") - $(packed "$2") ))
  printf "%s arm64, the Question and Reveal blocks: %s KB of compressed download (limit %s KB), %s KB not compressed\n" \
    "$1" "$(kb "$packed_dart")" "$BLOCKS_LIMIT_KB" "$(kb "$dart")"
  if [ "$packed_dart" -gt $((BLOCKS_LIMIT_KB * 1024)) ]; then
    echo "FAIL: $1: the blocks add-on is $(kb "$packed_dart") KB of compressed download, over its limit of $BLOCKS_LIMIT_KB KB"
    fail=1
  fi
}

now="$(cat "$here/android/src/main/kotlin/com/clikgate/clikgate_engage/ClikgateEngagePlugin.kt" \
  "$here/ios/clikgate_engage/Sources/clikgate_engage/ClikgateEngagePlugin.swift" | sha)"
if [ "$now" != "$NATIVE_SOURCES_SHA" ]; then
  echo "FAIL: the native side changed since it was measured (now $now): measure it again and write the sizes and this checksum into tool/check_size.sh"
  fail=1
fi

if [ -z "$FROM" ]; then
  android base main_base.dart
  android engage main_engage.dart
  android field main_field.dart
  android blocks main_blocks.dart
fi
report Android "$work/android-base/arm64-v8a/app.so" "$work/android-engage/arm64-v8a/app.so" "$NATIVE_ANDROID_BYTES" "$NATIVE_ANDROID_PACKED_BYTES"
report_blocks Android "$work/android-field/arm64-v8a/app.so" "$work/android-blocks/arm64-v8a/app.so"
if [ $IOS = 1 ]; then
  if [ -z "$FROM" ]; then
    ios base main_base.dart
    ios engage main_engage.dart
    ios field main_field.dart
    ios blocks main_blocks.dart
  fi
  report iOS "$work/ios-base/App" "$work/ios-engage/App" "$NATIVE_IOS_BYTES" "$NATIVE_IOS_PACKED_BYTES"
  report_blocks iOS "$work/ios-field/App" "$work/ios-blocks/App"
fi
echo "--- the add-on's libraries (instruction bytes, Android arm64)"
(cd "$here" && "$DART" tool/size/report.dart "$work/engage.sizes.json")
[ $fail = 0 ] && echo "Size OK: Clikgate Engage for Flutter is within $LIMIT_KB KB of compressed download, its blocks within $BLOCKS_LIMIT_KB_ANDROID KB on Android and $BLOCKS_LIMIT_KB_IOS KB on iOS."
exit $fail
