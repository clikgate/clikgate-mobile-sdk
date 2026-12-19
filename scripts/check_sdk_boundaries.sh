#!/usr/bin/env bash
# Core / Engage boundary checks for every SDK. Since 2.1.0
# each SDK is one package with its Engage features in their own module / package / folder
# (Android com.clikgate.engage, iOS ClikgateEngage module, Flutter lib/engage.dart, RN src/engage):
#   1. public-API snapshots of the core and of its Engage features, checked in;
#   2. the core public API has no leaderboard, referral-stats, link-creation, code, share or
#      identity-signal API (forbidden-name check on the core snapshot);
#   3. core code never uses Engage (imports; iOS also: one SPM product / one pod ship both, and the in-app
#      messages add-on, Clikgate Engage, is its own SPM product and pod on top);
#   4. size budgets: core Android < 150 KB, Engage Android < 44 KB, core iOS < 410 KB,
#      Engage iOS < 98 KB, the iOS in-app messages add-on < 721 KB, the iOS flow push module ClikgatePush
#      < 44 KB, the Android in-app messages add-on (Clikgate Engage) at most 300 KB in a native Android app (the figure with its Compose layer in use is
#      printed only, no budget) (methods: android/scripts/check_size.sh and ios/scripts/check_size.sh;
#      Flutter's add-on: item 7);
#   4a. iOS in-app messages: the safety rules of the module's source (ios/scripts/check_messages_safety.sh), the
#      Clikgate SDK unchanged byte for byte, packaging included (ios/scripts/check_core_unchanged.sh), the startup budget on a
#      release build (ios/scripts/check_startup.sh) and the module's platform-neutral tests
#      (ios/scripts/test_messages_host.sh); the tables it checks values filled in on the phone with are made
#      from shared/signing/data.json (ios/scripts/make_value_tables.py --check);
#   5. the generated Provider types match shared/providers.json
#      (scripts/generate_providers.py --check), and the published sources of each package pass the
#      release scan (scripts/scan_release_packages.py: no TODO/FIXME, internal references, internal
#      hosts, staff references or debug code). Built artefacts (AAR, XCFramework) are scanned in
#      .github/workflows/release-scan.yml and before every release;
#   6. the message-signing test vectors in shared/signing are the ones the server SDKs publish
#      (scripts/sync_signing_vectors.py --check; compared when that checkout is next to this one),
#      and the tables Android checks values filled in on the phone with are made from them
#      (android/scripts/make_value_tables.py --check);
#   7. Clikgate Engage for Flutter (flutter_engage/, the add-on for in-app messages, a package of its own):
#      analysis, its safety rules, its tests, the tables made from shared/signing/data.json, the Clikgate SDK
#      neither depending on it nor importing it, the release scan, and its size as an app gets it (456 KB of compressed download).
#
# Usage:
#   scripts/check_sdk_boundaries.sh [--only android|ios|flutter|flutter-engage|rn] [--skip-size] [--update]
#
#   --update     rewrite the API snapshots instead of comparing (then review the diff)
#   --skip-size  skip the size checks (they build release artifacts)
#
# Gradle and the size builds are heavy: on a shared machine set HEAVY=/path/to/lock-wrapper.sh to
# run them through a lock (e.g. HEAVY=$TMPDIR/heavy.sh). iOS checks need macOS + Xcode command-line
# tools; they're skipped elsewhere. Flutter: FLUTTER=<flutter binary> (default: flutter on PATH or
# ~/fvm/versions/3.35.4/bin/flutter). React Native: needs `npm ci` in react-native/ (done here if
# node_modules is missing).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ONLY=""
SIZE=1
UPDATE=0
while [ $# -gt 0 ]; do
  case "$1" in
    --only) ONLY="$2"; shift 2 ;;
    --skip-size) SIZE=0; shift ;;
    --update) UPDATE=1; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
HEAVY="${HEAVY:-}"
heavy() { if [ -n "$HEAVY" ]; then "$HEAVY" "$@"; else "$@"; fi; }
want() { [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]; }
failures=()
step() {
  local name="$1"; shift
  echo
  echo "=== $name"
  if "$@"; then echo "--- ok: $name"; else echo "--- FAILED: $name"; failures+=("$name"); fi
}

# ------------------------------------------------------------------ providers, share targets, release scan
providers_check() { python3 "$ROOT/scripts/generate_providers.py" --check; }
share_targets_check() { python3 "$ROOT/scripts/generate_share_targets.py" --check; }
no_identify_check() { python3 "$ROOT/scripts/check_no_identify.py"; }
signing_vectors_check() { python3 "$ROOT/scripts/sync_signing_vectors.py" --check; }
scan() { python3 "$ROOT/scripts/scan_release_packages.py" "$@"; }

# ------------------------------------------------------------------ Android
# A new git worktree has no local.properties (it's ignored): point Gradle at the SDK's default place.
android_sdk() {
  [ -n "${ANDROID_HOME:-}${ANDROID_SDK_ROOT:-}" ] || [ -f "$ROOT/android/local.properties" ] && return 0
  local d
  for d in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    if [ -d "$d" ]; then export ANDROID_HOME="$d"; return 0; fi
  done
}
android_api() {
  cd "$ROOT/android"
  if [ $UPDATE = 1 ]; then
    heavy ./gradlew apiDump -q --console=plain
  else
    # apiCheck: BCV snapshots (clikgate/api/clikgate.api: core + com.clikgate.engage;
    # clikgate-messages/api/clikgate-messages.api: Clikgate Engage, the add-on for in-app messages).
    # CoreBoundaryTest: forbidden names outside com.clikgate.engage in the snapshot.
    # checkNoEngageDependency: no core source (outside com/clikgate/engage) references com.clikgate.engage.
    # checkNoForcedExtras: the add-on adds no Compose, image library, permission or component.
    # checkMessageSafetyRules: no web view, code loading, unguarded view, thread, log or network call of its own.
    # checkBlockSafetyRules: the same for the Question and Reveal blocks (clikgate-engage-blocks).
    heavy ./gradlew apiCheck :clikgate:checkNoEngageDependency \
      :clikgate-messages:checkNoForcedExtras :clikgate-messages:checkMessageSafetyRules \
      :clikgate-engage-blocks:checkBlockSafetyRules \
      :clikgate:testDebugUnitTest --tests com.clikgate.CoreBoundaryTest -q --console=plain
  fi
}
android_value_tables() { python3 "$ROOT/android/scripts/make_value_tables.py" --check; }
android_size() { cd "$ROOT/android" && heavy ./scripts/check_size.sh; }
# The Clikgate SDK's artifact (clikgate-android) is byte for byte the same with and without the add-on.
android_core_unchanged() { cd "$ROOT/android" && heavy ./scripts/check_core_unchanged.sh; }
android_stop() { cd "$ROOT/android" && ./gradlew --stop >/dev/null 2>&1 || true; }

# ------------------------------------------------------------------ iOS
ios_api() { "$ROOT/ios/scripts/check_api.sh" $([ $UPDATE = 1 ] && echo --update); }
ios_size() { heavy "$ROOT/ios/scripts/check_size.sh"; }
ios_messages_safety() { "$ROOT/ios/scripts/check_messages_safety.sh"; }
ios_value_tables() { python3 "$ROOT/ios/scripts/make_value_tables.py" --check; }
ios_core_unchanged() { heavy "$ROOT/ios/scripts/check_core_unchanged.sh"; }
ios_startup() { heavy "$ROOT/ios/scripts/check_startup.sh"; }
ios_messages_tests() { heavy "$ROOT/ios/scripts/test_messages_host.sh"; }

# ------------------------------------------------------------------ Flutter
flutter_api() { "$ROOT/flutter/tool/check_api.sh" $([ $UPDATE = 1 ] && echo --update); }

# ------------------------------------------------------------------ Clikgate Engage for Flutter
flutter_bin() { echo "${FLUTTER:-$(command -v flutter || echo "$HOME/fvm/versions/3.35.4/bin/flutter")}"; }
flutter_engage_checks() {
  local flutter dart
  flutter="$(flutter_bin)"
  dart="$(dirname "$flutter")/dart"
  (cd "$ROOT/flutter_engage" && "$flutter" pub get >/dev/null && "$flutter" analyze \
    && "$dart" run tool/check_safety_rules.dart && "$dart" run tool/gen_value_tables.dart --check \
    && heavy "$flutter" test --reporter=compact) \
    && "$ROOT/flutter_engage/tool/check_core_unchanged.sh"
}
flutter_engage_size() { heavy "$ROOT/flutter_engage/tool/check_size.sh"; }

# ------------------------------------------------------------------ React Native
rn_api() {
  local upd=0
  [ $UPDATE = 1 ] && upd=1
  (cd "$ROOT/react-native" && { [ -d node_modules ] || npm ci --no-audit --no-fund; } \
    && UPDATE_API_SNAPSHOT=$upd npx jest publicApi --ci)
}

[ $UPDATE = 1 ] || step "providers: generated Provider types match shared/providers.json" providers_check
[ $UPDATE = 1 ] || step "share targets: generated ShareApp and share tables match shared/share_targets.json" share_targets_check
[ $UPDATE = 1 ] || step "docs: no identify() left (identifyUser() replaced it)" no_identify_check
[ $UPDATE = 1 ] || step "signing vectors: shared/signing matches the server SDKs' vectors" signing_vectors_check
if want android; then
  android_sdk
  [ $UPDATE = 1 ] || step "android: the tables for values filled in on the phone match shared/signing/data.json" android_value_tables
  step "android: API snapshots + no Engage in core + dependency check" android_api
  [ $SIZE = 1 ] && [ $UPDATE = 0 ] && step "android: size budgets" android_size
  [ $SIZE = 1 ] && [ $UPDATE = 0 ] && step "android: the Clikgate SDK's artifact unchanged by Clikgate Engage" android_core_unchanged
  android_stop
fi
if want ios; then
  if [ "$(uname)" = Darwin ] && command -v xcrun >/dev/null; then
    step "ios: API snapshots + no Engage in core + dependency check" ios_api
    [ $UPDATE = 0 ] && step "ios: in-app messages safety rules" ios_messages_safety
    [ $UPDATE = 0 ] && step "ios: in-app messages value tables are made from shared/signing/data.json" ios_value_tables
    [ $SIZE = 1 ] && [ $UPDATE = 0 ] && step "ios: size budgets" ios_size
    [ $SIZE = 1 ] && [ $UPDATE = 0 ] && step "ios: the Clikgate SDK is unchanged by the in-app messages add-on" ios_core_unchanged
    [ $SIZE = 1 ] && [ $UPDATE = 0 ] && step "ios: in-app messages startup budget (release build)" ios_startup
    [ $UPDATE = 0 ] && step "ios: in-app messages platform-neutral tests" ios_messages_tests
    [ $UPDATE = 0 ] && step "ios: release scan (CocoaPods source zip and SPM mirror files)" scan --pod "$ROOT/ios" --spm
  else
    echo "=== ios: skipped (needs macOS + Xcode)"
  fi
fi
if want flutter; then
  step "flutter: API snapshots + no Engage in core + dependency check" flutter_api
  [ $UPDATE = 0 ] && step "flutter: release scan (pub packages)" scan --pub "$ROOT/flutter"
fi
if want flutter-engage; then
  [ $UPDATE = 1 ] || step "flutter engage: analysis, safety rules, tests, value tables, the Clikgate SDK untouched" flutter_engage_checks
  [ $SIZE = 1 ] && [ $UPDATE = 0 ] && step "flutter engage: size as an app gets it" flutter_engage_size
  [ $UPDATE = 0 ] && step "flutter engage: release scan (pub package)" scan --pub "$ROOT/flutter_engage"
fi
if want rn; then
  step "react-native: API snapshots + no Engage in core + dependency check" rn_api
  [ $UPDATE = 0 ] && step "react-native: release scan (npm pack)" scan --npm "$ROOT/react-native"
fi

echo
if [ ${#failures[@]} -gt 0 ]; then
  printf 'Boundary checks FAILED:\n'; printf '  - %s\n' "${failures[@]}"
  exit 1
fi
echo "All SDK boundary checks passed."
