#!/bin/sh
# The Clikgate SDK for Flutter (clikgate_flutter, the folder flutter/) is the same with or without the add-on.
#
# Clikgate Engage needs the Clikgate SDK; the Clikgate SDK neither needs nor knows the add-on. This check proves
# the add-on left it alone:
#   1. nothing in flutter/ depends on the add-on or imports it;
#   2. with --base <git ref>: every file git tracks under flutter/ is byte for byte the file of that commit, and
#      nothing was added or removed there. Use the commit the add-on's work started from, or the main branch.
#
# Usage: flutter_engage/tool/check_core_unchanged.sh [--base <git ref>]
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
base=""
while [ $# -gt 0 ]; do
  case "$1" in
    --base) base="$2"; shift 2 ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
cd "$root"
fail=0
# A dependency on the add-on, or an import of it. (The SDK's own notes may still name an earlier package of the
# same name, which was merged into it.)
uses='package:clikgate_engage/|^[[:space:]]+clikgate_engage:'
if git grep -n -I -E "$uses" -- flutter >/dev/null 2>&1; then
  echo "FAIL: the Clikgate SDK uses the add-on:"
  git grep -n -I -E "$uses" -- flutter | head -20
  fail=1
else
  echo "--- the Clikgate SDK neither depends on the add-on nor imports it"
fi
if [ -n "$(git status --porcelain -- flutter)" ]; then
  echo "FAIL: flutter/ has changes that aren't committed:"
  git status --porcelain -- flutter | head -20
  fail=1
fi
if [ -n "$base" ]; then
  if git diff --quiet "$base" -- flutter; then
    echo "--- same: every file under flutter/ is the one of $base ($(git ls-files flutter | wc -l | tr -d ' ') files)"
  else
    echo "FAIL: flutter/ differs from $base:"
    git diff --stat "$base" -- flutter | tail -20
    fail=1
  fi
fi
[ $fail = 0 ] && echo "The Clikgate SDK for Flutter is unchanged by Clikgate Engage."
exit $fail
