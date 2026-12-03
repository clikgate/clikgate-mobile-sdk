#!/bin/sh
# How large the parts of this package that need no Flutter are once compiled: compiles ENTRY (a Dart file whose
# main() reaches what is to be measured, with its input read at run time so nothing is folded away) ahead of time
# and prints the instruction bytes of each library of this package. Quick (seconds) and light: it is the measure to
# write code by. The figure an app gets, widgets and all, is tool/check_size.sh.
#   tool/dart_size.sh tool/size/trust_probe.dart [--functions seal.dart]
# FLUTTER (env) names the flutter binary (default: flutter on PATH, else ~/fvm/versions/3.35.4).
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
FLUTTER="${FLUTTER:-$(command -v flutter || echo "$HOME/fvm/versions/3.35.4/bin/flutter")}"
DART="$(dirname "$FLUTTER")/cache/dart-sdk/bin/dart"
entry="$1"
shift
out="${TMPDIR:-/tmp}/clikgate_engage_size.$$"
mkdir -p "$out"
trap 'rm -rf "$out"' EXIT
cd "$here"
"$DART" compile aot-snapshot --extra-gen-snapshot-options=--print-instructions-sizes-to="$out/sizes.json" \
  -o "$out/probe.aot" "$entry" >/dev/null
"$DART" tool/size/report.dart "$out/sizes.json" "$@"
