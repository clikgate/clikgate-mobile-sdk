#!/usr/bin/env bash
# Compiles and measures the Kotlin side of the Flutter rich push bridge without building the native add-on: the
# plugin is compiled against a stand-in of the add-on's public API (scripts/addon-standins/android) and Flutter's
# embedding, and its classes alone are turned into a .dex with d8 --release (before an app's own shrinking, so an
# upper bound). It prints the .dex as it is and compressed with gzip -9, the figures flutter_rich_push's size check
# takes. When the add-on's API listing is in this repository (android/clikgate-rich-push-core/api, or under
# ADDON_ANDROID=<its android folder>), each method the stand-in declares must be in it.
#
# Needs a JDK, the Android SDK (ANDROID_HOME, default ~/Library/Android/sdk) and the Gradle cache of a Flutter Android
# build (the Kotlin compiler and Flutter's embedding jar).
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
cache="$HOME/.gradle/caches/modules-2/files-2.1"
jar() { find "$cache/$1" -name "$2" ! -name '*sources*' 2>/dev/null | sort | tail -1; }
kotlin=2.1.20
cp="$(jar org.jetbrains.kotlin/kotlin-compiler-embeddable "kotlin-compiler-embeddable-$kotlin.jar"):$(jar org.jetbrains.kotlin/kotlin-stdlib "kotlin-stdlib-$kotlin.jar"):$(jar org.jetbrains.kotlin/kotlin-script-runtime "kotlin-script-runtime-$kotlin.jar"):$(jar org.jetbrains.kotlin/kotlin-daemon-embeddable "kotlin-daemon-embeddable-$kotlin.jar"):$(jar org.jetbrains.intellij.deps/trove4j 'trove4j-*.jar'):$(jar org.jetbrains.kotlinx/kotlinx-coroutines-core-jvm 'kotlinx-coroutines-core-jvm-*.jar'):$(jar org.jetbrains/annotations 'annotations-13.0.jar')"
stdlib="$(jar org.jetbrains.kotlin/kotlin-stdlib "kotlin-stdlib-$kotlin.jar")"
android_jar="$(ls -d "$sdk"/platforms/android-36/android.jar)"
embedding="$(jar io.flutter 'flutter_embedding_release-*.jar')"
d8="$(ls -d "$sdk"/build-tools/*/d8 | sort | tail -1)"
kotlinc() { java -cp "$cp" org.jetbrains.kotlin.cli.jvm.K2JVMCompiler -no-stdlib -no-reflect -jvm-target 11 "$@"; }

fail=0
kotlinc -classpath "$android_jar:$stdlib" -d "$work/standin" "$root/scripts/addon-standins/android/ClikgateRichPush.kt"
kotlinc -classpath "$android_jar:$stdlib:$embedding:$work/standin" -d "$work/glue" \
  "$root/flutter_rich_push/android/src/main/kotlin/com/clikgate/clikgate_rich_push/ClikgateRichPushPlugin.kt"
mkdir -p "$work/dex"
"$d8" --release --min-api 21 --lib "$android_jar" --classpath "$stdlib" --classpath "$embedding" \
  --classpath "$work/standin" --output "$work/dex" $(find "$work/glue" -name '*.class')
dex="$work/dex/classes.dex"
printf '%-44s %6s bytes, %5s compressed\n' "Flutter rich push plugin (.dex)" "$(wc -c < "$dex" | tr -d ' ')" "$(gzip -9 -c "$dex" | wc -c | tr -d ' ')"

api="${ADDON_ANDROID:-$root/android}/clikgate-rich-push-core/api/clikgate-rich-push-core.api"
if [ -f "$api" ]; then
  for method in "install (Landroid/content/Context;Ljava/util/List;)Z" "handle (Landroid/content/Context;Ljava/util/Map;)Z" \
      "setOnAction (Lkotlin/jvm/functions/Function3;)V"; do
    grep -qF "public static final fun $method" "$api" || { echo "FAIL: the add-on has no $method"; fail=1; }
  done
else
  echo "skipped: $api is not here, so the stand-in wasn't compared with the add-on"
fi
exit $fail
