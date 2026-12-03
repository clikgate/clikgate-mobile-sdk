#!/usr/bin/env bash
# The Clikgate SDK (com.clikgate:clikgate-android) is the same with or without in-app messages.
#
# In-app messages are a separate add-on, Clikgate Engage (com.clikgate:clikgate-engage), which needs the Clikgate
# SDK; the Clikgate SDK neither needs nor knows the add-on. This check proves the Clikgate SDK's artifact is
# byte-for-byte unaffected:
#
#   1. builds the SDK's AAR and what it publishes (its POM and Gradle module file) in the normal build, with the
#      add-on in it; the SDK must publish as com.clikgate:clikgate-android and must not depend on the add-on;
#   2. builds the AAR again from scratch with the add-on left out of the build (-Pclikgate.coreOnly=true);
#   3. compares the two AARs entry by entry (every file in the AAR and every class in its classes.jar);
#   4. with --base <git ref>: also builds the AAR, the POM and the module file from that commit's sources (same
#      version name) and compares them too, to show that a change did not touch the Clikgate SDK at all: not its
#      code, not its name, not what it depends on.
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
    -h|--help) sed -n '2,18p' "$0"; exit 0 ;;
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
POM=clikgate/build/publications/maven/pom-default.xml
MODULE=clikgate/build/publications/maven/module.json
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

# The module file names the size and checksums of the files it lists, which the comparison of the AARs already
# covers: only what it says about the artifact (its name, its variants, what it depends on) is compared.
published() { # pom module out-file
  {
    echo "== pom"
    cat "$1"
    echo "== module"
    grep -v '"size"\|"sha512"\|"sha256"\|"sha1"\|"md5"' "$2"
  } > "$3"
}

fail=0
echo "=== 1. Clikgate SDK: the AAR and what it publishes, in the normal build (with the add-on)"
./gradlew ${FLAGS[@]+"${FLAGS[@]}"} :clikgate:assembleRelease :clikgate:generatePomFileForMavenPublication \
  :clikgate:generateMetadataFileForMavenPublication -q --console=plain
cp "$AAR" "$WORK/with.aar"
listing "$WORK/with.aar" "$WORK/with.txt"
published "$POM" "$MODULE" "$WORK/with.published"
if grep -q '<groupId>com.clikgate</groupId>' "$POM" && grep -q '<artifactId>clikgate-android</artifactId>' "$POM" \
  && grep -q "<version>$VERSION</version>" "$POM"; then
  echo "--- published as com.clikgate:clikgate-android:$VERSION"
else
  echo "--- DIFFERENT: the Clikgate SDK is not published as com.clikgate:clikgate-android:$VERSION"
  fail=1
fi
if grep -q 'clikgate-engage\|clikgate-messages' "$POM" "$MODULE"; then
  echo "--- DIFFERENT: the Clikgate SDK depends on the add-on"
  fail=1
else
  echo "--- the Clikgate SDK doesn't depend on the add-on"
fi

echo "=== 2. Clikgate SDK AAR built from scratch without the add-on"
./gradlew ${FLAGS[@]+"${FLAGS[@]}"} -Pclikgate.coreOnly=true :clikgate:assembleRelease --rerun-tasks -q --console=plain
cp "$AAR" "$WORK/without.aar"
listing "$WORK/without.aar" "$WORK/without.txt"

compare "the Clikgate SDK AAR with and without the add-on in the build" "$WORK/with.txt" "$WORK/without.txt" || fail=1
if [ "$(sha "$WORK/with.aar")" = "$(sha "$WORK/without.aar")" ]; then
  echo "--- same: the two AAR files themselves ($(sha "$WORK/with.aar"))"
else
  echo "--- note: the AAR files differ as archives although every entry is the same"
fi

if [ -n "$BASE" ]; then
  echo "=== 3. Clikgate SDK built from $BASE (version name $VERSION)"
  ROOT="$(git rev-parse --show-toplevel)"
  mkdir -p "$WORK/base"
  git -C "$ROOT" archive "$BASE" android shared | tar -x -C "$WORK/base"
  (
    cd "$WORK/base/android"
    ./gradlew ${FLAGS[@]+"${FLAGS[@]}"} -PVERSION_NAME="$VERSION" :clikgate:assembleRelease \
      :clikgate:generatePomFileForMavenPublication :clikgate:generateMetadataFileForMavenPublication -q --console=plain
  )
  listing "$WORK/base/android/$AAR" "$WORK/base.txt"
  published "$WORK/base/android/$POM" "$WORK/base/android/$MODULE" "$WORK/base.published"
  compare "the Clikgate SDK AAR of this tree and of $BASE" "$WORK/with.txt" "$WORK/base.txt" || fail=1
  if diff -q "$WORK/with.published" "$WORK/base.published" >/dev/null; then
    echo "--- same: what the Clikgate SDK publishes (its POM and module file) in this tree and in $BASE"
  else
    echo "--- DIFFERENT: what the Clikgate SDK publishes in this tree and in $BASE"
    diff "$WORK/base.published" "$WORK/with.published" | head -40
    fail=1
  fi
fi

if [ $fail -eq 0 ]; then
  echo "The Clikgate SDK's artifact is byte-for-byte unaffected by the add-on."
else
  echo "FAIL: the Clikgate SDK's artifact changed."
fi
exit $fail
