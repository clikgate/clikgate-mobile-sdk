#!/usr/bin/env bash
# Size budgets: core Android < 150 KB, Engage Android < 44 KB (40 KB before share.link was added), and the in-app
# message module (the difference between the full SDK and the core SDK) at most 300 KB.
#
# Builds the release AARs (unminified, as published): the core SDK (clikgate-android-core, with the Engage features
# under com.clikgate.engage) and the message module (the full SDK, clikgate-android, is the core plus that module).
# Reports, for the core classes, the Engage classes and the message module separately:
#   jar      the part's classes, zipped (as in the AAR's classes.jar)
#   classes  sum of the uncompressed .class files
#   d8       DEX of the library's own classes, no shrinking (d8 --release --min-api 21)
#   r8       DEX after R8 with the whole public API kept (what an app that calls every public
#            method ships; apps shrink with R8, so this is the app-size contribution). Kotlin
#            @Metadata annotations are not kept: R8 drops them in apps unless kotlin.Metadata is
#            kept explicitly (AGP's default rules don't), and they'd be ~1/3 of the Engage number.
# The budget is enforced on the R8 number. For the message module the resources it ships are added to it. The
# libraries a part is compiled against (the core for Engage and messages, AndroidX) are its classpath, never
# counted: an app already has them or gets them once.
#
# It also prints the startup figures the message module's unit tests measured (StartupTest), when they have run.
#
# Usage: android/scripts/check_size.sh [--no-build]
# Env: ANDROID_HOME / ANDROID_SDK_ROOT (else local.properties sdk.dir, else the SDK's default place on macOS or Linux),
#      BUILD_TOOLS (version dir). The d8/R8 figures depend on the R8 version (Engage moves by ~1.7 KB between
#      build-tools 35 and 36.1), so the default is the build-tools of the Android Gradle Plugin this build uses
#      (AGP_BUILD_TOOLS below; Gradle installs it for the build), not whichever is newest on the machine.
set -euo pipefail
cd "$(dirname "$0")/.."

CORE_BUDGET_KB=150
ENGAGE_BUDGET_KB=44
MESSAGES_BUDGET_KB=300
AGP_BUILD_TOOLS=35.0.0 # AGP 8.9's default; update together with agp in gradle/libs.versions.toml

if [ "${1:-}" != "--no-build" ]; then
  ./gradlew :clikgate:assembleRelease :clikgate-messages:assembleRelease :clikgate-messages:copySizeClasspath -q --console=plain
fi

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK" ] && [ -f local.properties ]; then SDK="$(grep '^sdk.dir=' local.properties | cut -d= -f2-)"; fi
if [ -z "$SDK" ]; then
  for d in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do [ -d "$d" ] && SDK="$d" && break; done
fi
[ -n "$SDK" ] || { echo "Android SDK not found (set ANDROID_HOME)"; exit 2; }
BT="$SDK/build-tools/${BUILD_TOOLS:-$AGP_BUILD_TOOLS}"
[ -d "$BT" ] || { echo "build-tools ${BUILD_TOOLS:-$AGP_BUILD_TOOLS} not installed in $SDK (run the build once, or set BUILD_TOOLS)"; exit 2; }
echo "Measuring with $(basename "$BT")/lib/d8.jar"
D8JAR="$BT/lib/d8.jar"
ANDROID_JAR="$(ls -d "$SDK"/platforms/android-* | sort -V | tail -1)/android.jar"
[ -f "$D8JAR" ] || { echo "d8.jar not found in $BT"; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

kb() { awk "BEGIN { printf \"%.1f\", $1 / 1024 }"; }

measure() { # name classes-jar keep-package classpath-jars(colon-separated) consumer-rules
  local name="$1" src="$2" pkg="$3" cp="${4:-}"
  local dir="$WORK/$name"
  mkdir -p "$dir/x" "$dir/d8" "$dir/r8"
  cp "$src" "$dir/classes.jar"
  local jar=$(stat -f%z "$dir/classes.jar" 2>/dev/null || stat -c%s "$dir/classes.jar")
  (cd "$dir/x" && unzip -q -o ../classes.jar)
  local classes=$(find "$dir/x" -name '*.class' -exec cat {} + | wc -c | tr -d ' ')
  local cparg=() entry
  if [ -n "$cp" ]; then
    local IFS=:
    for entry in $cp; do cparg+=(--classpath "$entry"); done
    unset IFS
  fi
  java -cp "$D8JAR" com.android.tools.r8.D8 --release --min-api 21 --lib "$ANDROID_JAR" ${cparg[@]+"${cparg[@]}"} \
    --output "$dir/d8" "$dir/classes.jar" > "$dir/d8.log" 2>&1 || { echo "d8 failed for $name:"; tail -20 "$dir/d8.log"; exit 2; }
  local d8=$(stat -f%z "$dir/d8/classes.dex" 2>/dev/null || stat -c%s "$dir/d8/classes.dex")
  cat > "$dir/keep.pro" <<PRO
-keep public class $pkg.* { public protected *; }
-keepattributes Signature,InnerClasses,EnclosingMethod
-dontwarn **
-ignorewarnings
PRO
  java -cp "$D8JAR" com.android.tools.r8.R8 --release --min-api 21 --dex --lib "$ANDROID_JAR" ${cparg[@]+"${cparg[@]}"} \
    --pg-conf "$dir/keep.pro" --pg-conf "$5" --output "$dir/r8" "$dir/classes.jar" > "$dir/r8.log" 2>&1 \
    || { echo "R8 failed for $name:"; grep -v '^Info\|^Proguard\|^  \|^}' "$dir/r8.log" | tail -20; exit 2; }
  local r8=$(stat -f%z "$dir/r8/classes.dex" 2>/dev/null || stat -c%s "$dir/r8/classes.dex")
  printf "%-8s jar %7s KB | classes %7s KB | d8 %7s KB | r8 (public API kept) %7s KB\n" \
    "$name" "$(kb "$jar")" "$(kb "$classes")" "$(kb "$d8")" "$(kb "$r8")"
  echo "$r8" > "$WORK/$name.r8"
}

AAR=clikgate/build/outputs/aar/clikgate-release.aar
# Split the one classes.jar: core = everything outside com/clikgate/engage, Engage = that package.
mkdir -p "$WORK/all" "$WORK/split"
unzip -q -o "$AAR" classes.jar -d "$WORK/split"
(cd "$WORK/all" && unzip -q -o ../split/classes.jar)
(cd "$WORK/all" && find . -type f ! -path './com/clikgate/engage/*' | sed 's#^\./##' | zip -q -@ "$WORK/split/core.jar")
(cd "$WORK/all" && find ./com/clikgate/engage -type f | sed 's#^\./##' | zip -q -@ "$WORK/split/engage.jar")
printf -- '-dontwarn **\n' > "$WORK/engage-rules.pro"
measure core "$WORK/split/core.jar" com.clikgate "" clikgate/consumer-rules.pro
measure engage "$WORK/split/engage.jar" com.clikgate.engage "$WORK/split/core.jar" "$WORK/engage-rules.pro"

# The message module: its own classes, with the whole core SDK and the AndroidX jars it is compiled against as the
# classpath. Its size is what the full SDK adds to an app that already has the core SDK.
MESSAGES_AAR=clikgate-messages/build/outputs/aar/clikgate-messages-release.aar
[ -f "$MESSAGES_AAR" ] || { echo "$MESSAGES_AAR not found (build :clikgate-messages:assembleRelease)"; exit 2; }
mkdir -p "$WORK/messages-aar"
unzip -q -o "$MESSAGES_AAR" -d "$WORK/messages-aar"
# (the classpath jars include the core SDK's own classes.jar: the module depends on the project)
MESSAGES_CP=""
for jar in clikgate-messages/build/size-classpath/*.jar; do
  [ -f "$jar" ] && MESSAGES_CP="${MESSAGES_CP:+$MESSAGES_CP:}$jar"
done
[ -n "$MESSAGES_CP" ] || { echo "clikgate-messages/build/size-classpath is empty (run :clikgate-messages:copySizeClasspath)"; exit 2; }
measure messages "$WORK/messages-aar/classes.jar" com.clikgate.messages "$MESSAGES_CP" clikgate-messages/consumer-rules.pro
messages_res=0
if [ -d "$WORK/messages-aar/res" ]; then
  messages_res=$(find "$WORK/messages-aar/res" -type f -exec cat {} + | wc -c | tr -d ' ')
fi
messages_total=$(( $(cat "$WORK/messages.r8") + messages_res ))
# For orientation only: the same classes with nothing removed (every class and member of the module kept, names
# shortened). The real figure above can't pass this one, however much of the module an app ends up using.
printf -- '-keep,allowobfuscation class com.clikgate.messages.internal.** { *; }\n' > "$WORK/messages-all.pro"
cat clikgate-messages/consumer-rules.pro >> "$WORK/messages-all.pro"
measure messages-all "$WORK/messages-aar/classes.jar" com.clikgate.messages "$MESSAGES_CP" "$WORK/messages-all.pro" > /dev/null
printf "messages, nothing removed (upper bound, not the budget figure): %s KB\n" "$(kb "$(cat "$WORK/messages-all.r8")")"
# The Compose layer (com.clikgate.messages.compose) is used only by apps that already have Compose. Measured as its own
# configuration: the whole public API of the module plus the Compose layer kept (Compose itself isn't counted).
printf -- '-keep public class com.clikgate.messages.compose.* { public protected *; }\n' > "$WORK/messages-compose.pro"
cat clikgate-messages/consumer-rules.pro >> "$WORK/messages-compose.pro"
measure messages-compose "$WORK/messages-aar/classes.jar" com.clikgate.messages "$MESSAGES_CP" "$WORK/messages-compose.pro" > /dev/null
compose_total=$(( $(cat "$WORK/messages-compose.r8") + messages_res ))
printf "messages with the Compose layer in use: %s KB (apps that have Compose; budget %s KB)\n" "$(kb "$compose_total")" "$MESSAGES_BUDGET_KB"
printf "messages R8 dex %s KB + resources %s KB = %s KB (the full SDK minus the core SDK; budget %s KB)\n" \
  "$(kb "$(cat "$WORK/messages.r8")")" "$(kb "$messages_res")" "$(kb "$messages_total")" "$MESSAGES_BUDGET_KB"

STARTUP=clikgate-messages/build/reports/clikgate-messages-startup.txt
if [ -f "$STARTUP" ]; then
  echo "Startup of the message module (unit tests on this machine's JVM; budget 20 ms on the main thread):"
  sed 's/^/  /' "$STARTUP"
fi

fail=0
core_kb=$(( $(cat "$WORK/core.r8") / 1024 ))
engage_kb=$(( $(cat "$WORK/engage.r8") / 1024 ))
[ "$core_kb" -lt "$CORE_BUDGET_KB" ] || { echo "FAIL: core R8 dex ${core_kb} KB >= ${CORE_BUDGET_KB} KB"; fail=1; }
[ "$engage_kb" -lt "$ENGAGE_BUDGET_KB" ] || { echo "FAIL: engage R8 dex ${engage_kb} KB >= ${ENGAGE_BUDGET_KB} KB"; fail=1; }
[ "$messages_total" -le $(( MESSAGES_BUDGET_KB * 1024 )) ] || { echo "FAIL: message module $(kb "$messages_total") KB > ${MESSAGES_BUDGET_KB} KB"; fail=1; }
[ "$compose_total" -le $(( MESSAGES_BUDGET_KB * 1024 )) ] || { echo "FAIL: message module with its Compose layer $(kb "$compose_total") KB > ${MESSAGES_BUDGET_KB} KB"; fail=1; }
[ $fail -eq 0 ] && echo "Size budgets OK (core < ${CORE_BUDGET_KB} KB, engage < ${ENGAGE_BUDGET_KB} KB, messages <= ${MESSAGES_BUDGET_KB} KB; R8 dex with public API kept)"
exit $fail
