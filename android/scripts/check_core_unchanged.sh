#!/usr/bin/env bash
# The core SDK (com.clikgate:clikgate-android-core) is the same with or without in-app messages.
#
# The full SDK (com.clikgate:clikgate-android) is the core SDK plus the in-app message module, which depends on
# the core and never the other way round. This check proves the core artifact is byte-for-byte unaffected:
#
#   1. builds the core AAR in the normal build (message module included);
#   2. builds it again from scratch with the message module left out of the build (-Pclikgate.coreOnly=true);
#   3. compares the two AARs entry by entry (every file in the AAR and every class in its classes.jar);
#   4. with --base <git ref>: also builds the core AAR from that commit's sources (same version name) and compares
#      it too, to show that a change did not touch the core at all.
#
# Usage: android/scripts/check_core_unchanged.sh [--base <git ref>]
# Env: ANDROID_HOME / ANDROID_SDK_ROOT (else local.properties, else the SDK's default place), GRADLE_FLAGS (extra
#      Gradle flags, e.g. "--no-daemon").
set -euo pipefail
cd "$(dirname "$0")/.."

BASE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base) BASE="$2"; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ -z "${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}" ] && [ ! -f local.properties ]; then
  for d in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    if [ -d "$d" ]; then export ANDROID_HOME="$d"; break; fi
  done
fi
# shellcheck disable=SC2206
FLAGS=(${GRADLE_FLAGS:-})
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
AAR=clikgate/build/outputs/aar/clikgate-release.aar
VERSION="$(grep '^VERSION_NAME=' gradle.properties | cut -d= -f2)"

sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

# Writes "<sha256>  <entry>" for every file of an AAR, and of the classes.jar inside it, sorted by name.
listing() { # aar out-file
  local dir="$WORK/x.$RANDOM"
  mkdir -p "$dir/aar" "$dir/classes"
  unzip -q -o "$1" -d "$dir/aar"
  unzip -q -o "$dir/aar/classes.jar" -d "$dir/classes"
  {
    (cd "$dir/aar" && find . -type f | sort | while read -r f; do echo "$(sha "$f")  aar:${f#./}"; done)
    (cd "$dir/classes" && find . -type f | sort | while read -r f; do echo "$(sha "$f")  classes.jar:${f#./}"; done)
  } > "$2"
}

compare() { # label listing-a listing-b
  if diff -q "$2" "$3" >/dev/null; then
    echo "--- same: $1 ($(wc -l < "$2" | tr -d ' ') files)"
  else
    echo "--- DIFFERENT: $1"
    diff "$2" "$3" | head -40
    return 1
  fi
}

echo "=== 1. core AAR in the normal build (with the message module)"
./gradlew ${FLAGS[@]+"${FLAGS[@]}"} :clikgate:assembleRelease -q --console=plain
cp "$AAR" "$WORK/with.aar"
listing "$WORK/with.aar" "$WORK/with.txt"

echo "=== 2. core AAR built from scratch without the message module"
./gradlew ${FLAGS[@]+"${FLAGS[@]}"} -Pclikgate.coreOnly=true :clikgate:assembleRelease --rerun-tasks -q --console=plain
cp "$AAR" "$WORK/without.aar"
listing "$WORK/without.aar" "$WORK/without.txt"

fail=0
compare "the core AAR with and without the message module in the build" "$WORK/with.txt" "$WORK/without.txt" || fail=1
if [ "$(sha "$WORK/with.aar")" = "$(sha "$WORK/without.aar")" ]; then
  echo "--- same: the two AAR files themselves ($(sha "$WORK/with.aar"))"
else
  echo "--- note: the AAR files differ as archives although every entry is the same"
fi

if [ -n "$BASE" ]; then
  echo "=== 3. core AAR built from $BASE (version name $VERSION)"
  ROOT="$(git rev-parse --show-toplevel)"
  mkdir -p "$WORK/base"
  git -C "$ROOT" archive "$BASE" android shared | tar -x -C "$WORK/base"
  (
    cd "$WORK/base/android"
    ./gradlew ${FLAGS[@]+"${FLAGS[@]}"} -PVERSION_NAME="$VERSION" :clikgate:assembleRelease -q --console=plain
  )
  listing "$WORK/base/android/$AAR" "$WORK/base.txt"
  compare "the core AAR of this tree and of $BASE" "$WORK/with.txt" "$WORK/base.txt" || fail=1
fi

if [ $fail -eq 0 ]; then
  echo "The core SDK artifact is byte-for-byte unaffected by the message module."
else
  echo "FAIL: the core SDK artifact changed."
fi
exit $fail
