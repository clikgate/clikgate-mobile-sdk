#!/usr/bin/env bash
# Size budgets: the Clikgate SDK's core classes < 150 KB and its Engage features (com.clikgate.engage) < 44 KB (40 KB
# before share.link was added), both exactly as before; and Clikgate Engage, the separate add-on for in-app messages
# (com.clikgate:clikgate-engage), at most 360 KB of its own: what it adds to an app that already has the Clikgate SDK.
#
# Builds the release AARs (unminified, as published): the Clikgate SDK (clikgate-android, with its Engage features
# under com.clikgate.engage) and the add-on (clikgate-engage, code in com.clikgate.messages).
# Reports, for the SDK's core classes, its Engage features and the add-on separately:
#   jar      the part's classes, zipped (as in the AAR's classes.jar)
#   classes  sum of the uncompressed .class files
#   d8       DEX of the library's own classes, no shrinking (d8 --release --min-api 21)
#   r8       DEX after R8 with the whole public API kept (what an app that calls every public
#            method ships; apps shrink with R8, so this is the app-size contribution). Kotlin
#            @Metadata annotations are not kept: R8 drops them in apps unless kotlin.Metadata is
#            kept explicitly (AGP's default rules don't), and they'd be ~1/3 of the Engage number.
# The budget is enforced on the R8 number. For the SDK's two parts, the libraries a part is compiled against are
# its classpath and are not counted.
#
# The add-on is measured by itself, as an app gets it: an app that has the Clikgate SDK and the add-on, minus the
# same app with the Clikgate SDK alone. Both are shrunk by R8 together with every library they bring in (the public
# API kept, nothing else in the app), so library code that only the add-on reaches counts as the add-on's, and
# nothing of the Clikgate SDK does. The resources the add-on ships are added. The add-on's own classes alone are
# printed too, for orientation; that figure leaves out what the add-on uses of its libraries, so it is not the
# budget figure.
#
# The budget is for a native Android app: the public API an app's own code calls. ClikgateMessagesHost is not part
# of that. It holds the hooks for Clikgate's packages for other frameworks (React Native, Flutter), behind
# @ClikgateInternalApi; a native app never calls them, and its R8 removes them. So the budget figure is measured
# without them kept, and a second figure says what an app made with React Native or Flutter carries, with the
# hooks kept as well. That second figure is printed and written down, and no budget is held against it. The same
# goes for the figure with the Compose layer in use (apps that already have Compose): printed, not held to a budget.
# Both figures are written to clikgate-messages/build/reports/clikgate-messages-size.txt.
#
# The Question and Reveal blocks are a second, optional add-on (com.clikgate:clikgate-engage-blocks, code in
# com.clikgate.messages.blocks). It is measured the same way, by itself: an app with the Clikgate SDK, Clikgate
# Engage and the blocks, minus the same app without the blocks, plus the resources the blocks ship. What the blocks
# alone reach inside Clikgate Engage counts as theirs, and Clikgate Engage's own figure is the app without them. The
# check also fails if a class of the blocks is found in Clikgate Engage's own archive.
#
# Rich push designs (com.clikgate:clikgate-engage-rich-push, code in com.clikgate.messages.richpush) and in-app
# guidance (com.clikgate:clikgate-engage-guidance, code in com.clikgate.messages.guidance) are two more optional
# add-ons, measured the same way, each by itself. The activity and receiver rich push declares in its manifest are
# kept as an app's build keeps them. Guidance is measured without its Compose modifier (apps that have Compose; that
# figure is printed, not held to a budget). The check fails if a class of either is found in Clikgate Engage's own
# archive. Rich push for apps without native Clikgate Engage (com.clikgate:clikgate-rich-push-core, code in
# com.clikgate.richpush) needs only the Clikgate SDK: measured against the app with the Clikgate SDK alone and printed
# (no budget is held against it here).
#
# It also prints the startup figures the add-on's unit tests measured (StartupTest), when they have run.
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
# 301 KB before tappable blocks, values filled in by the app and the groundwork for stories went in (3.3 KB,
# measured 304.1 KB). 305 KB until stories, their circles and header, app variables, tap areas and wide-screen
# columns could be reached from the public API (measured 355.9 KB). 356 KB until the limit was set at 360 KB, with
# room for the next features (measured 356.3 KB with the groundwork for optional blocks).
MESSAGES_BUDGET_KB=360
# The Question and Reveal blocks, by themselves (measured 46.3 KB)
BLOCKS_BUDGET_KB=50
# Rich push designs, by themselves
RICH_PUSH_BUDGET_KB=60
# In-app guidance (tooltips, spotlights, coach marks and anchors), by itself
GUIDANCE_BUDGET_KB=70
# The hooks for hosts in other frameworks, which a native Android app never calls (see above)
HOOKS_CLASS=com.clikgate.messages.ClikgateMessagesHost
AGP_BUILD_TOOLS=35.0.0 # AGP 8.9's default; update together with agp in gradle/libs.versions.toml

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK" ] && [ -f local.properties ]; then SDK="$(grep '^sdk.dir=' local.properties | cut -d= -f2-)"; fi
if [ -z "$SDK" ]; then
  for d in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do [ -d "$d" ] && SDK="$d" && break; done
fi
[ -n "$SDK" ] || { echo "Android SDK not found (set ANDROID_HOME)"; exit 2; }
# The build is told where the SDK was found, so it also runs on a machine with neither ANDROID_HOME nor a
# local.properties
export ANDROID_HOME="$SDK"

if [ "${1:-}" != "--no-build" ]; then
  ./gradlew :clikgate:assembleRelease :clikgate-messages:assembleRelease :clikgate-messages:copySizeClasspath \
    :clikgate-messages:copyCoreSizeClasspath :clikgate-engage-blocks:assembleRelease \
    :clikgate-rich-push:assembleRelease :clikgate-rich-push-core:assembleRelease :clikgate-guidance:assembleRelease -q --console=plain
fi

BT="$SDK/build-tools/${BUILD_TOOLS:-$AGP_BUILD_TOOLS}"
[ -d "$BT" ] || { echo "build-tools ${BUILD_TOOLS:-$AGP_BUILD_TOOLS} not installed in $SDK (run the build once, or set BUILD_TOOLS)"; exit 2; }
echo "Measuring with $(basename "$BT")/lib/d8.jar"
D8JAR="$BT/lib/d8.jar"
ANDROID_JAR="$(ls -d "$SDK"/platforms/android-* | sort -V | tail -1)/android.jar"
[ -f "$D8JAR" ] || { echo "d8.jar not found in $BT"; exit 2; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

kb() { awk "BEGIN { printf \"%.1f\", $1 / 1024 }"; }

measure() { # name classes-jar keep-package classpath-jars(colon-separated) consumer-rules [classes to keep, default: keep-package.*]
  local name="$1" src="$2" pkg="$3" cp="${4:-}" kept="${6:-$3.*}"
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
-keep public class $kept { public protected *; }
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

# The add-on's own classes alone, with the Clikgate SDK and the libraries as the classpath (for orientation).
MESSAGES_AAR=clikgate-messages/build/outputs/aar/clikgate-messages-release.aar
[ -f "$MESSAGES_AAR" ] || { echo "$MESSAGES_AAR not found (build :clikgate-messages:assembleRelease)"; exit 2; }
mkdir -p "$WORK/messages-aar"
unzip -q -o "$MESSAGES_AAR" -d "$WORK/messages-aar"
# (the classpath jars include the Clikgate SDK's own classes.jar: the add-on depends on the project)
MESSAGES_CP=""
FULL_JARS=()
for jar in clikgate-messages/build/size-classpath/*.jar; do
  [ -f "$jar" ] && MESSAGES_CP="${MESSAGES_CP:+$MESSAGES_CP:}$jar" && FULL_JARS+=("$jar")
done
[ -n "$MESSAGES_CP" ] || { echo "clikgate-messages/build/size-classpath is empty (run :clikgate-messages:copySizeClasspath)"; exit 2; }
CORE_JARS=()
for jar in clikgate-messages/build/size-classpath-core/*.jar; do
  [ -f "$jar" ] && CORE_JARS+=("$jar")
done
[ ${#CORE_JARS[@]} -gt 0 ] || { echo "clikgate-messages/build/size-classpath-core is empty (run :clikgate-messages:copyCoreSizeClasspath)"; exit 2; }
measure add-on "$WORK/messages-aar/classes.jar" com.clikgate.messages "$MESSAGES_CP" clikgate-messages/consumer-rules.pro \
  "!$HOOKS_CLASS,com.clikgate.messages.*"
messages_res=0
if [ -d "$WORK/messages-aar/res" ]; then
  messages_res=$(find "$WORK/messages-aar/res" -type f -exec cat {} + | wc -c | tr -d ' ')
fi
# For orientation only: the same classes with nothing removed (every class and member of the module kept, names
# shortened).
printf -- '-keep,allowobfuscation class com.clikgate.messages.internal.** { *; }\n' > "$WORK/messages-all.pro"
cat clikgate-messages/consumer-rules.pro >> "$WORK/messages-all.pro"
measure add-on-all "$WORK/messages-aar/classes.jar" com.clikgate.messages "$MESSAGES_CP" "$WORK/messages-all.pro" > /dev/null
printf "the add-on alone, nothing removed (upper bound of its own classes): %s KB\n" "$(kb "$(cat "$WORK/add-on-all.r8")")"

# The budget figure. One app is shrunk whole: the given jars are all program code, the public API is kept (for
# the add-on: what a native app calls; then once more with the hooks for other frameworks kept as well).
app() { # name rules jar...
  local name="$1" rules="$2"
  shift 2
  local dir="$WORK/$name"
  mkdir -p "$dir/out"
  java -Xmx1500m -cp "$D8JAR" com.android.tools.r8.R8 --release --min-api 21 --dex --lib "$ANDROID_JAR" \
    --pg-conf "$rules" --output "$dir/out" "$@" > "$dir/r8.log" 2>&1 \
    || { echo "R8 failed for $name:"; grep -v '^Info\|^Proguard\|^  \|^}' "$dir/r8.log" | tail -20; exit 2; }
  local total=0 f
  for f in "$dir/out"/*.dex; do
    total=$(( total + $(stat -f%z "$f" 2>/dev/null || stat -c%s "$f") ))
  done
  echo "$total" > "$WORK/$name.app"
}
{
  printf -- '-keep public class com.clikgate.* { public protected *; }\n'
  printf -- '-keep public class com.clikgate.engage.* { public protected *; }\n'
  printf -- '-keepattributes Signature,InnerClasses,EnclosingMethod\n-dontwarn **\n-ignorewarnings\n'
  cat clikgate/consumer-rules.pro
} > "$WORK/app-core.pro"
{
  cat "$WORK/app-core.pro"
  printf -- '\n-keep public class !%s,com.clikgate.messages.* { public protected *; }\n' "$HOOKS_CLASS"
  cat clikgate-messages/consumer-rules.pro
} > "$WORK/app-full.pro"
{
  cat "$WORK/app-full.pro"
  printf -- '\n-keep public class com.clikgate.messages.compose.* { public protected *; }\n'
} > "$WORK/app-full-compose.pro"
{
  cat "$WORK/app-full.pro"
  printf -- '\n-keep public class %s { public protected *; }\n' "$HOOKS_CLASS"
} > "$WORK/app-full-hooks.pro"
app app-core "$WORK/app-core.pro" "${CORE_JARS[@]}"
app app-full "$WORK/app-full.pro" "${FULL_JARS[@]}" "$WORK/messages-aar/classes.jar"
# An app made with React Native or Flutter: the same app with the hooks for those hosts kept as well
app app-full-hooks "$WORK/app-full-hooks.pro" "${FULL_JARS[@]}" "$WORK/messages-aar/classes.jar"
# The Compose layer (com.clikgate.messages.compose) is used only by apps that already have Compose: the same app with
# that layer kept as well (Compose itself is the app's own, and not counted).
app app-full-compose "$WORK/app-full-compose.pro" "${FULL_JARS[@]}" "$WORK/messages-aar/classes.jar"
# The Question and Reveal blocks: the app with Clikgate Engage, and the blocks added to it
BLOCKS_AAR=clikgate-engage-blocks/build/outputs/aar/clikgate-engage-blocks-release.aar
[ -f "$BLOCKS_AAR" ] || { echo "$BLOCKS_AAR not found (build :clikgate-engage-blocks:assembleRelease)"; exit 2; }
mkdir -p "$WORK/blocks-aar"
unzip -q -o "$BLOCKS_AAR" -d "$WORK/blocks-aar"
{
  cat "$WORK/app-full.pro"
  printf -- '\n-keep public class com.clikgate.messages.blocks.* { public protected *; }\n'
  cat clikgate-engage-blocks/consumer-rules.pro
} > "$WORK/app-blocks.pro"
app app-blocks "$WORK/app-blocks.pro" "${FULL_JARS[@]}" "$WORK/messages-aar/classes.jar" "$WORK/blocks-aar/classes.jar"
blocks_res=0
if [ -d "$WORK/blocks-aar/res" ]; then
  blocks_res=$(find "$WORK/blocks-aar/res" -type f -exec cat {} + | wc -c | tr -d ' ')
fi
blocks_total=$(( $(cat "$WORK/app-blocks.app") - $(cat "$WORK/app-full.app") + blocks_res ))
blocks_inside=$(unzip -l "$WORK/messages-aar/classes.jar" | grep -c 'com/clikgate/messages/blocks/' || true)
# The other add-ons, each the same way: the app with Clikgate Engage, and the add-on added to it
addon() { # name module package extra-keep-rules [base: app-full (default) or app-core] -> sets addon_total, addon_res, addon_inside
  local name="$1" module="$2" pkg="$3" extra="$4" base="${5:-app-full}"
  local aar="$module/build/outputs/aar/$module-release.aar"
  [ -f "$aar" ] || { echo "$aar not found (build :$module:assembleRelease)"; exit 2; }
  mkdir -p "$WORK/$name-aar"
  unzip -q -o "$aar" -d "$WORK/$name-aar"
  {
    cat "$WORK/$base.pro"
    printf -- '\n-keep public class %s.* { public protected *; }\n' "$pkg"
    printf -- '%b' "$extra"
    cat "$module/consumer-rules.pro"
  } > "$WORK/app-$name.pro"
  if [ "$base" = app-core ]; then
    app "app-$name" "$WORK/app-$name.pro" "${CORE_JARS[@]}" "$WORK/$name-aar/classes.jar"
  else
    app "app-$name" "$WORK/app-$name.pro" "${FULL_JARS[@]}" "$WORK/messages-aar/classes.jar" "$WORK/$name-aar/classes.jar"
  fi
  addon_res=0
  if [ -d "$WORK/$name-aar/res" ]; then
    addon_res=$(find "$WORK/$name-aar/res" -type f -exec cat {} + | wc -c | tr -d ' ')
  fi
  addon_total=$(( $(cat "$WORK/app-$name.app") - $(cat "$WORK/$base.app") + addon_res ))
  addon_inside=$(unzip -l "$WORK/messages-aar/classes.jar" | grep -c "$(echo "$pkg" | tr . /)/" || true)
}
addon rich-push clikgate-rich-push com.clikgate.messages.richpush \
  '\n-keep class com.clikgate.messages.richpush.internal.RichPushTap { <init>(); }\n-keep class com.clikgate.messages.richpush.internal.RichPushReceiver { <init>(); }\n'
rich_push_total=$addon_total; rich_push_res=$addon_res; rich_push_inside=$addon_inside
addon guidance clikgate-guidance com.clikgate.messages.guidance ''
guidance_total=$addon_total; guidance_res=$addon_res; guidance_inside=$addon_inside
addon guidance-compose clikgate-guidance com.clikgate.messages.guidance \
  '\n-keep public class com.clikgate.messages.guidance.compose.* { public protected *; }\n'
guidance_compose_total=$addon_total
# Rich push for apps without native Clikgate Engage (Flutter): against the app with the Clikgate SDK alone
addon rich-push-core clikgate-rich-push-core com.clikgate.richpush \
  '\n-keep class com.clikgate.richpush.internal.RichPushTap { <init>(); }\n-keep class com.clikgate.richpush.internal.RichPushReceiver { <init>(); }\n' app-core
rich_push_core_total=$addon_total; rich_push_core_res=$addon_res
core_app=$(cat "$WORK/app-core.app")
messages_total=$(( $(cat "$WORK/app-full.app") - core_app + messages_res ))
compose_total=$(( $(cat "$WORK/app-full-compose.app") - core_app + messages_res ))
hooks_total=$(( $(cat "$WORK/app-full-hooks.app") - core_app + messages_res ))
libraries=$(( messages_total - messages_res - $(cat "$WORK/add-on.r8") ))
printf "an app with the Clikgate SDK and its libraries: %s KB; with Clikgate Engage added: %s KB\n" "$(kb "$core_app")" "$(kb "$(cat "$WORK/app-full.app")")"
printf "Clikgate Engage by itself in a native Android app: %s KB = its own classes %s KB + what it uses of its libraries %s KB + resources %s KB (the app with the add-on minus the same app with the Clikgate SDK alone; budget %s KB)\n" \
  "$(kb "$messages_total")" "$(kb "$(cat "$WORK/add-on.r8")")" "$(kb "$libraries")" "$(kb "$messages_res")" "$MESSAGES_BUDGET_KB"
printf "Clikgate Engage by itself in a native Android app with its Compose layer in use: %s KB (apps that have Compose; printed, no budget is held against this figure)\n" "$(kb "$compose_total")"
printf "Clikgate Engage by itself in an app made with React Native or Flutter: %s KB (the hooks for hosts in other frameworks kept as well: %s KB more; no budget is held against this figure)\n" \
  "$(kb "$hooks_total")" "$(kb "$(( hooks_total - messages_total ))")"
printf "The Question and Reveal blocks by themselves in a native Android app: %s KB, of it resources %s KB (the app with Clikgate Engage and the blocks minus the same app without the blocks; budget %s KB)\n" \
  "$(kb "$blocks_total")" "$(kb "$blocks_res")" "$BLOCKS_BUDGET_KB"
printf "Rich push designs by themselves in a native Android app: %s KB, of it resources %s KB (budget %s KB)\n" \
  "$(kb "$rich_push_total")" "$(kb "$rich_push_res")" "$RICH_PUSH_BUDGET_KB"
printf "In-app guidance by itself in a native Android app: %s KB, of it resources %s KB (budget %s KB); with its Compose modifier in use: %s KB (printed, no budget is held against this figure)\n" \
  "$(kb "$guidance_total")" "$(kb "$guidance_res")" "$GUIDANCE_BUDGET_KB" "$(kb "$guidance_compose_total")"
printf "Rich push for apps without native Clikgate Engage (Flutter), by itself (the app with the Clikgate SDK and it minus the same app without it): %s KB, of it resources %s KB (printed; no budget is held against this figure here)\n" \
  "$(kb "$rich_push_core_total")" "$(kb "$rich_push_core_res")"
mkdir -p clikgate-messages/build/reports
{
  printf "rich push designs, by themselves: %s KB (budget %s KB)\n" "$(kb "$rich_push_total")" "$RICH_PUSH_BUDGET_KB"
  printf "in-app guidance, by itself: %s KB (budget %s KB); with its Compose modifier: %s KB\n" "$(kb "$guidance_total")" "$GUIDANCE_BUDGET_KB" "$(kb "$guidance_compose_total")"
  printf "the Question and Reveal blocks, by themselves: %s KB (budget %s KB)\n" "$(kb "$blocks_total")" "$BLOCKS_BUDGET_KB"
  printf "native Android app: %s KB\n" "$(kb "$messages_total")"
  printf "native Android app with the Compose layer in use: %s KB\n" "$(kb "$compose_total")"
  printf "app made with React Native or Flutter (hooks kept): %s KB\n" "$(kb "$hooks_total")"
  printf "budget (native Android app, without the Compose layer; the other figures are printed only): %s KB\n" "$MESSAGES_BUDGET_KB"
} > clikgate-messages/build/reports/clikgate-messages-size.txt

STARTUP=clikgate-messages/build/reports/clikgate-messages-startup.txt
if [ -f "$STARTUP" ]; then
  echo "Startup of Clikgate Engage (unit tests on this machine's JVM; budget 20 ms on the main thread):"
  sed 's/^/  /' "$STARTUP"
fi

fail=0
core_kb=$(( $(cat "$WORK/core.r8") / 1024 ))
engage_kb=$(( $(cat "$WORK/engage.r8") / 1024 ))
[ "$core_kb" -lt "$CORE_BUDGET_KB" ] || { echo "FAIL: core R8 dex ${core_kb} KB >= ${CORE_BUDGET_KB} KB"; fail=1; }
[ "$engage_kb" -lt "$ENGAGE_BUDGET_KB" ] || { echo "FAIL: engage R8 dex ${engage_kb} KB >= ${ENGAGE_BUDGET_KB} KB"; fail=1; }
[ "$messages_total" -le $(( MESSAGES_BUDGET_KB * 1024 )) ] || { echo "FAIL: Clikgate Engage by itself in a native Android app $(kb "$messages_total") KB > ${MESSAGES_BUDGET_KB} KB"; fail=1; }
[ "$blocks_total" -le $(( BLOCKS_BUDGET_KB * 1024 )) ] || { echo "FAIL: the Question and Reveal blocks by themselves $(kb "$blocks_total") KB > ${BLOCKS_BUDGET_KB} KB"; fail=1; }
[ "$blocks_inside" -eq 0 ] || { echo "FAIL: Clikgate Engage's own archive holds $blocks_inside classes of the Question and Reveal blocks"; fail=1; }
[ "$rich_push_total" -le $(( RICH_PUSH_BUDGET_KB * 1024 )) ] || { echo "FAIL: rich push designs by themselves $(kb "$rich_push_total") KB > ${RICH_PUSH_BUDGET_KB} KB"; fail=1; }
[ "$rich_push_inside" -eq 0 ] || { echo "FAIL: Clikgate Engage's own archive holds $rich_push_inside classes of rich push designs"; fail=1; }
[ "$guidance_total" -le $(( GUIDANCE_BUDGET_KB * 1024 )) ] || { echo "FAIL: in-app guidance by itself $(kb "$guidance_total") KB > ${GUIDANCE_BUDGET_KB} KB"; fail=1; }
[ "$guidance_inside" -eq 0 ] || { echo "FAIL: Clikgate Engage's own archive holds $guidance_inside classes of in-app guidance"; fail=1; }
[ $fail -eq 0 ] && echo "Size budgets OK (Clikgate SDK: core < ${CORE_BUDGET_KB} KB, its Engage features < ${ENGAGE_BUDGET_KB} KB; Clikgate Engage, the add-on, by itself in a native Android app with its libraries <= ${MESSAGES_BUDGET_KB} KB; the Question and Reveal blocks by themselves <= ${BLOCKS_BUDGET_KB} KB; rich push designs <= ${RICH_PUSH_BUDGET_KB} KB; in-app guidance <= ${GUIDANCE_BUDGET_KB} KB; R8 dex with the public API an app calls kept)"
exit $fail
