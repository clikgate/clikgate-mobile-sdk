#!/usr/bin/env bash
# Public-API snapshot and module boundary checks for the iOS SDK.
#
#   ios/scripts/check_api.sh            # compare with ios/api/*.api.txt, fail on any difference
#   ios/scripts/check_api.sh --update   # rewrite the snapshots
#
# How: compiles the `Clikgate`, `ClikgateEngage`, `ClikgateMessages` and `ClikgateEngageBlocks` modules for arm64 iOS with `swiftc
# -emit-module` (no Xcode project, no simulator), extracts their symbol graphs with
# `swift-symbolgraph-extract -minimum-access-level public -include-spi-symbols`, and prints one
# line per public declaration (`[spi] ` prefix for @_spi declarations). Then:
#   1. the listings must equal the checked-in snapshots;
#   2. the core listing must not contain Engage features (leaderboards, referral stats, link
#      creation, codes, share helpers, identity signals). The only allowed hits are the feature-key
#      constants `ClikgateFeatures.leaderboards` / `.whatsappAttribution` (string keys for
#      isFeatureEnabled; `whatsapp_attribution` is a server-side attribution feature);
#   3. core never depends on Engage or on in-app messages, and Engage never depends on in-app messages:
#      Package.swift's Clikgate target has no dependencies and neither source folder imports the others. The
#      Engage helpers ship inside the `Clikgate` product and `pod 'Clikgate'` (one pod, no subspecs), as before;
#      in-app messages are the separate Clikgate Engage add-on: the `ClikgateEngage` product (the
#      `ClikgateMessages` target only) and ClikgateEngage.podspec (module `ClikgateMessages`, depending on the
#      Clikgate pod). The package and podspec checks below enforce that too (ios/scripts/check_core_unchanged.sh
#      proves the Clikgate SDK, compiled and packaged, is unchanged). The Question and Reveal blocks are an add-on to
#      that add-on: the `ClikgateEngageBlocks` product and pod, depending on Clikgate Engage only; nothing else
#      imports them.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
UPDATE=0
[ "${1:-}" = "--update" ] && UPDATE=1
WORK="$(mktemp -d "${TMPDIR:-/tmp}/clikgate-api.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

SDK="$(xcrun -sdk iphoneos --show-sdk-path)"
TARGET="arm64-apple-ios13.0"
fail=0

echo "==> Emitting modules"
xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name Clikgate -parse-as-library \
  -emit-module -emit-module-path "$WORK/Clikgate.swiftmodule" $(find "$IOS_DIR/Sources/Clikgate" -name '*.swift' | sort)
xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateEngage -parse-as-library -I "$WORK" \
  -emit-module -emit-module-path "$WORK/ClikgateEngage.swiftmodule" $(find "$IOS_DIR/Sources/ClikgateEngage" -name '*.swift' | sort)
xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateMessages -parse-as-library -I "$WORK" \
  -emit-module -emit-module-path "$WORK/ClikgateMessages.swiftmodule" $(find "$IOS_DIR/Sources/ClikgateMessages" -name '*.swift' | sort)
xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateNotificationService -parse-as-library \
  -emit-module -emit-module-path "$WORK/ClikgateNotificationService.swiftmodule" $(find "$IOS_DIR/Sources/ClikgateNotificationService" -name '*.swift' | sort)
xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgatePush -parse-as-library -I "$WORK" \
  -emit-module -emit-module-path "$WORK/ClikgatePush.swiftmodule" $(find "$IOS_DIR/Sources/ClikgatePush" -name '*.swift' | sort)
xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateEngageBlocks -parse-as-library -I "$WORK" \
  -emit-module -emit-module-path "$WORK/ClikgateEngageBlocks.swiftmodule" $(find "$IOS_DIR/Sources/ClikgateEngageBlocks" -name '*.swift' | sort)
for module in ClikgateRichPushService ClikgateRichPush ClikgateRichPushContent ClikgateGuidance; do
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name "$module" -parse-as-library -I "$WORK" \
    -emit-module -emit-module-path "$WORK/$module.swiftmodule" $(find "$IOS_DIR/Sources/$module" -name '*.swift' | sort)
done

listing() { # $1 = module
  local out="$WORK/sg-$1"
  mkdir -p "$out"
  xcrun swift-symbolgraph-extract -module-name "$1" -target "$TARGET" -sdk "$SDK" -I "$WORK" \
    -output-dir "$out" -minimum-access-level public -include-spi-symbols >/dev/null
  python3 - "$out" <<'PY'
import json, os, sys
lines = set()
d = sys.argv[1]
for f in sorted(os.listdir(d)):
    g = json.load(open(os.path.join(d, f)))
    for s in g.get("symbols", []):
        if s.get("accessLevel") not in ("public", "open"):
            continue
        decl = "".join(x["spelling"] for x in s.get("declarationFragments", []))
        path = ".".join(s.get("pathComponents", []))
        ext = f.split("@")[1].split(".")[0] + " " if "@" in f else ""
        decl = " ".join(decl.split())
        # Newer Swift (Xcode 26.4+) prints a main-actor function type as "@MainActor @Sendable";
        # it was already Sendable (SE-0434), so both spellings are the same API. Any other
        # @Sendable still shows up.
        decl = decl.replace("@MainActor @Sendable ", "@MainActor ")
        lines.add(("[spi] " if s.get("spi") else "") + ext + path + ": " + decl)
print("\n".join(sorted(lines)))
PY
}

check_snapshot() { # $1 = module
  local snap="$IOS_DIR/api/$1.api.txt" cur="$WORK/$1.api.txt"
  listing "$1" > "$cur"
  if [ "$UPDATE" = 1 ]; then
    cp "$cur" "$snap"; echo "updated $snap ($(wc -l < "$snap" | tr -d ' ') declarations)"
  elif ! diff -u "$snap" "$cur"; then
    echo "error: the public API of $1 changed. Review the diff and run ios/scripts/check_api.sh --update" >&2
    fail=1
  else
    echo "$1: public API matches the snapshot ($(wc -l < "$cur" | tr -d ' ') declarations)"
  fi
}

check_snapshot Clikgate
check_snapshot ClikgateEngage
check_snapshot ClikgateMessages
check_snapshot ClikgateNotificationService
check_snapshot ClikgatePush
check_snapshot ClikgateEngageBlocks
check_snapshot ClikgateRichPush
check_snapshot ClikgateRichPushService
check_snapshot ClikgateRichPushContent
check_snapshot ClikgateGuidance

echo "==> Core boundary"
FORBIDDEN='leaderboard|createLink|myStats|ReferralLink|ReferralStats|redeem|Redemption|RedeemedCode|share(?!d)|whatsapp|identitySignal|identity_signal|MyRank|hostedPage'
hits="$(python3 - "$WORK/Clikgate.api.txt" "$FORBIDDEN" <<'PY'
import re, sys
pat = re.compile(sys.argv[2], re.I)
allowed = re.compile(r'^ClikgateFeatures\.(leaderboards|whatsappAttribution): static let \w+: String$')
for line in open(sys.argv[1]):
    line = line.rstrip("\n")
    if pat.search(line) and not allowed.match(line):
        print(line)
PY
)"
if [ -n "$hits" ]; then
  echo "error: the core SDK's public API contains Engage features:" >&2
  echo "$hits" >&2
  fail=1
else
  echo "core public API has no leaderboard / referral-stats / link-creation / code / share / identity-signal API"
fi

if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+(ClikgateEngage|ClikgateMessages|ClikgatePush)' "$IOS_DIR/Sources/Clikgate"; then
  echo "error: Sources/Clikgate imports ClikgateEngage, ClikgateMessages or ClikgatePush" >&2; fail=1
fi
if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+ClikgateMessages' "$IOS_DIR/Sources/ClikgateEngage"; then
  echo "error: Sources/ClikgateEngage imports ClikgateMessages" >&2; fail=1
fi
if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+Clikgate[A-Z]' "$IOS_DIR/Sources/ClikgatePush"; then
  echo "error: Sources/ClikgatePush imports another Clikgate module than the core" >&2; fail=1
fi
# The notification service helper runs in an app extension: it stands alone (no Clikgate module, no UIApplication)
if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+(Clikgate|UIKit)' "$IOS_DIR/Sources/ClikgateNotificationService"; then
  echo "error: Sources/ClikgateNotificationService imports a Clikgate module or UIKit" >&2; fail=1
fi
if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+ClikgateEngageBlocks' "$IOS_DIR/Sources/Clikgate" "$IOS_DIR/Sources/ClikgateEngage" "$IOS_DIR/Sources/ClikgateMessages"; then
  echo "error: the SDK or Clikgate Engage imports the Question and Reveal blocks" >&2; fail=1
fi
# The rich push and guidance add-ons: nothing of the SDK, Engage or the other add-ons knows them
if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+(ClikgateRichPush|ClikgateGuidance)' "$IOS_DIR/Sources/Clikgate" "$IOS_DIR/Sources/ClikgateEngage" \
    "$IOS_DIR/Sources/ClikgateMessages" "$IOS_DIR/Sources/ClikgateEngageBlocks" "$IOS_DIR/Sources/ClikgatePush" "$IOS_DIR/Sources/ClikgateNotificationService"; then
  echo "error: a module of the SDK imports the rich push or the guidance add-on" >&2; fail=1
fi
# Its two extension modules stand alone (no Clikgate module); its app module knows the core and the service module only
if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+Clikgate' "$IOS_DIR/Sources/ClikgateRichPushService" "$IOS_DIR/Sources/ClikgateRichPushContent"; then
  echo "error: a rich push extension module imports a Clikgate module" >&2; fail=1
fi
if grep -rnE '^\s*(@[_A-Za-z()]+\s+)*import\s+Clikgate[A-Z]' "$IOS_DIR/Sources/ClikgateRichPush" | grep -v 'import ClikgateRichPushService$'; then
  echo "error: Sources/ClikgateRichPush imports another Clikgate module than the core and ClikgateRichPushService" >&2; fail=1
fi
python3 - "$IOS_DIR/Package.swift" "$IOS_DIR/Clikgate.podspec" "$IOS_DIR/ClikgateEngage.podspec" "$IOS_DIR/ClikgateEngageBlocks.podspec" <<'PY' || fail=1
import re, sys
pkg = open(sys.argv[1]).read()
m = re.search(r'\.target\(\s*name:\s*"Clikgate",(.*?)\n\s*\),', pkg, re.S)
if not m or "dependencies" in m.group(1):
    sys.exit("error: Package.swift: the Clikgate target must have no dependencies")
products = {p.group(1): re.findall(r'"([^"]+)"', p.group(2))
            for p in re.finditer(r'\.library\(\s*name:\s*"([^"]+)",\s*targets:\s*\[([^\]]*)\]', pkg)}
wanted = {"Clikgate": ["Clikgate", "ClikgateEngage"], "ClikgateEngage": ["ClikgateMessages"],
          "ClikgateNotificationService": ["ClikgateNotificationService"], "ClikgatePush": ["ClikgatePush"],
          "ClikgateEngageBlocks": ["ClikgateEngageBlocks"], "ClikgateRichPush": ["ClikgateRichPush"],
          "ClikgateRichPushService": ["ClikgateRichPushService"], "ClikgateRichPushContent": ["ClikgateRichPushContent"],
          "ClikgateGuidance": ["ClikgateGuidance"]}
if products != wanted:
    sys.exit(f"error: Package.swift: the Clikgate product holds Clikgate and ClikgateEngage; the ClikgateEngage add-on holds "
             f"ClikgateMessages only; ClikgateNotificationService and ClikgatePush hold themselves; the blocks add-on holds ClikgateEngageBlocks "
             f"only; the rich push add-on's three modules and ClikgateGuidance hold themselves; nothing else (found {products})")
m = re.search(r'\.target\(\s*name:\s*"ClikgateEngageBlocks",(.*?)\n\s*\),', pkg, re.S)
if not m or re.findall(r'dependencies:\s*\[([^\]]*)\]', m.group(1)) != ['"ClikgateMessages"']:
    sys.exit("error: Package.swift: the ClikgateEngageBlocks target depends on ClikgateMessages only")
pod = open(sys.argv[2]).read()
if re.search(r"\.subspec\s", pod):
    sys.exit("error: Clikgate.podspec: one pod, no subspecs (Engage ships in the default pod)")
if "Sources/ClikgateEngage" not in pod or "Sources/ClikgateMessages" in pod:
    sys.exit("error: Clikgate.podspec: the pod holds the core and Engage sources, and nothing of in-app messages")
addon = open(sys.argv[3]).read()
if "s.name             = 'ClikgateEngage'" not in addon or "s.module_name      = 'ClikgateMessages'" not in addon:
    sys.exit("error: ClikgateEngage.podspec: the add-on is pod ClikgateEngage, module ClikgateMessages")
if not re.search(r"s\.dependency 'Clikgate', ", addon) or "Sources/Clikgate/" in addon or "Sources/ClikgateEngage" in addon:
    sys.exit("error: ClikgateEngage.podspec: the add-on depends on the Clikgate pod and holds none of its sources")
blocks = open(sys.argv[4]).read()
if "s.name             = 'ClikgateEngageBlocks'" not in blocks or not re.search(r"s\.dependency 'ClikgateEngage', s\.version\.to_s", blocks) \
        or "Sources/ClikgateMessages" in blocks or "s.dependency 'Clikgate'," in blocks:
    sys.exit("error: ClikgateEngageBlocks.podspec: the blocks add-on depends on ClikgateEngage of its own version, and holds only its own sources")
print("dependency check: core never depends on Engage or in-app messages; the Clikgate product and pod ship core and Engage, "
      "the ClikgateEngage add-on ships in-app messages (Package.swift, podspecs, imports)")
PY

exit $fail
