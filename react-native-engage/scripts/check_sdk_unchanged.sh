#!/usr/bin/env bash
# Clikgate Engage is an add-on: installing it must leave the Clikgate SDK for React Native
# (@clikgate/react-native, the react-native/ folder) exactly as it is. This check fails when any
# file of that folder differs from the base branch, and when the add-on's folder reaches into it.
#
# Usage: react-native-engage/scripts/check_sdk_unchanged.sh [--base <git ref>]   (default: main)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BASE="main"
while [ $# -gt 0 ]; do
  case "$1" in
    --base) BASE="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

cd "$ROOT"
if ! git rev-parse --verify --quiet "$BASE" >/dev/null; then
  echo "error: no git ref named $BASE to compare with" >&2
  exit 2
fi
changed="$(git diff --name-only "$BASE" -- react-native; git ls-files --others --exclude-standard -- react-native)"
if [ -n "$changed" ]; then
  echo "The Clikgate SDK for React Native differs from $BASE:"
  echo "$changed" | sed 's/^/  /'
  exit 1
fi
# The add-on uses the SDK only as an app does: by its package name, never by a path into its folder
if grep -rnE "from ['\"](\.\./)+react-native/|require\(['\"](\.\./)+react-native/" react-native-engage/src --include='*.ts' --include='*.tsx' | grep -v '__tests__' ; then
  echo "The add-on's sources reach into the SDK's folder (see above)."
  exit 1
fi
files="$(git ls-files react-native | wc -l | tr -d ' ')"
echo "The Clikgate SDK for React Native is unchanged against $BASE ($files files)."
