#!/usr/bin/env bash
# Proves that the in-app messages add-on leaves the Clikgate SDK (SPM product `Clikgate`, `pod 'Clikgate'`) exactly
# as it was: the same source, byte for byte the same compiled code, and the same packaging.
#
#   ios/scripts/check_core_unchanged.sh [base-ref]     # default: where this branch left main
#
# 1. Source: nothing under Sources/Clikgate or Sources/ClikgateEngage differs from the base.
# 2. Compiled code: the core and Engage modules are compiled for arm64 iOS the way they ship (`-Osize`, whole
#    module), once from the base's sources and once from the working tree's, in the same folder, and the object
#    files are compared byte for byte. The same again for the CocoaPods layout (`pod 'Clikgate'`: both source
#    folders in one module).
# 3. Packaging: Clikgate.podspec is the base's, byte for byte; the `Clikgate` product holds the core and Engage
#    targets as it did, and they depend on nothing new. The add-on is apart: the `ClikgateEngage` product holds
#    only the message module, and ClikgateEngage.podspec (module `ClikgateMessages`) only its sources, depending on
#    the `Clikgate` pod. With CocoaPods the add-on compiles as its own module against the `Clikgate` pod's one module.
#    The blocks add-on is apart too: the `ClikgateEngageBlocks` product holds only its own module, which depends on
#    the message module alone, and ClikgateEngageBlocks.podspec only its sources, on the same version of the add-on.
#    So are the `ClikgatePush` product (its module depends on the core alone) and `ClikgateNotificationService` (on
#    nothing), the rich push add-on (`ClikgateRichPush` on the core and its own service module; `ClikgateRichPushService` and
#    `ClikgateRichPushContent` on nothing) and the guidance add-on (`ClikgateGuidance`, on the message module and
#    the core).
#
# On main itself the base is the commit before, so steps 1 and 2 show what the last commit did to the core.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
REPO="$(cd "$IOS_DIR/.." && pwd)"
BASE="${1:-}"
if [ -z "$BASE" ]; then
  # The local main when there is one (it may be ahead of the remote's), else the remote's
  for ref in main origin/main; do
    if git -C "$REPO" rev-parse -q --verify "$ref" >/dev/null 2>&1; then
      BASE="$(git -C "$REPO" merge-base HEAD "$ref")"
      break
    fi
  done
  [ -n "$BASE" ] || BASE="$(git -C "$REPO" rev-parse HEAD)"
  [ "$BASE" != "$(git -C "$REPO" rev-parse HEAD)" ] || BASE="$(git -C "$REPO" rev-parse HEAD~1 2>/dev/null || git -C "$REPO" rev-parse HEAD)"
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/clikgate-core.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
SDK="$(xcrun -sdk iphoneos --show-sdk-path)"
TARGET="arm64-apple-ios13.0"
fail=0

echo "==> Base: $(git -C "$REPO" log -1 --format='%h %s' "$BASE" | cut -c1-100)"

echo "==> 1. Source"
if changed="$(git -C "$REPO" diff --name-only "$BASE" -- ios/Sources/Clikgate ios/Sources/ClikgateEngage)" && [ -z "$changed" ] \
   && [ -z "$(git -C "$REPO" status --porcelain -- ios/Sources/Clikgate ios/Sources/ClikgateEngage)" ]; then
  echo "core and Engage sources: identical to the base"
else
  echo "error: the core SDK's sources changed:" >&2
  { echo "$changed"; git -C "$REPO" status --porcelain -- ios/Sources/Clikgate ios/Sources/ClikgateEngage; } | sed 's/^/  /' >&2
  fail=1
fi

echo "==> 2. Compiled code"
compile() { # $1 = label; the sources are in $WORK/src; objects go to $WORK/$1
  local out="$WORK/$1"
  mkdir -p "$out"
  (
    cd "$WORK/src"
    xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name Clikgate -parse-as-library -wmo -Osize -c \
      -emit-module -emit-module-path "$out/Clikgate.swiftmodule" -o "$out/Clikgate.o" $(find Sources/Clikgate -name '*.swift' | sort)
    xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateEngage -parse-as-library -wmo -Osize -c \
      -I "$out" -o "$out/ClikgateEngage.o" $(find Sources/ClikgateEngage -name '*.swift' | sort)
    # The CocoaPods layout of the SDK without messages: one module from both folders
    xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name Clikgate -parse-as-library -wmo -Osize -c -D CLIKGATE_POD_SINGLE_MODULE \
      -o "$out/ClikgatePodCore.o" $(find Sources/Clikgate Sources/ClikgateEngage -name '*.swift' | sort)
  ) 2>/dev/null
}
mkdir -p "$WORK/src"
git -C "$REPO" archive "$BASE" ios/Sources/Clikgate ios/Sources/ClikgateEngage | tar -x -C "$WORK/src" --strip-components 1
compile base
rm -rf "$WORK/src/Sources"
mkdir -p "$WORK/src/Sources"
cp -R "$IOS_DIR/Sources/Clikgate" "$IOS_DIR/Sources/ClikgateEngage" "$WORK/src/Sources/"
compile tree
# Everything that is linked into an app is compared. The one part left out is the 16-byte module hash the compiler
# stamps on each compile (section __LLVM,__swift_modhash): it differs between two compiles of the same source and
# never reaches an app.
python3 - "$WORK/base" "$WORK/tree" <<'PY' || fail=1
import hashlib, re, subprocess, sys

def linked(path):
    data = bytearray(open(path, "rb").read())
    out = subprocess.run(["otool", "-l", path], capture_output=True, text=True, check=True).stdout
    for block in out.split("Section\n")[1:]:
        name = re.search(r"sectname (\S+)", block)
        if name and name.group(1) == "__swift_modhash":
            offset = int(re.search(r"\n\s+offset (\d+)", block).group(1))
            size = int(re.search(r"\n\s+size (0x[0-9a-f]+)", block).group(1), 16)
            data[offset:offset + size] = bytes(size)
    return bytes(data)

failed = False
for name in ("Clikgate.o", "ClikgateEngage.o", "ClikgatePodCore.o"):
    base, tree = linked(f"{sys.argv[1]}/{name}"), linked(f"{sys.argv[2]}/{name}")
    if base == tree:
        print(f"{name}: byte for byte the same ({len(tree)} bytes, sha256 {hashlib.sha256(tree).hexdigest()[:16]})")
    else:
        print(f"error: {name} differs from the base's", file=sys.stderr)
        failed = True
sys.exit(1 if failed else 0)
PY

echo "==> 3. Packaging"
# `pod 'ClikgateEngage'`: its own module, against the `Clikgate` pod's single module (core and Engage in one)
mkdir -p "$WORK/pod"
if xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name Clikgate -parse-as-library -wmo -Onone -D CLIKGATE_POD_SINGLE_MODULE \
     -emit-module -emit-module-path "$WORK/pod/Clikgate.swiftmodule" \
     $(find "$IOS_DIR/Sources/Clikgate" "$IOS_DIR/Sources/ClikgateEngage" -name '*.swift' | sort) 2>"$WORK/pod.log" \
   && xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateMessages -parse-as-library -wmo -Onone -typecheck -I "$WORK/pod" \
     $(find "$IOS_DIR/Sources/ClikgateMessages" -name '*.swift' | sort) 2>>"$WORK/pod.log"; then
  echo "CocoaPods layout: the add-on compiles as its own module against the Clikgate pod"
else
  echo "error: the add-on doesn't compile against the Clikgate pod:" >&2
  grep -E "error" "$WORK/pod.log" | head -10 >&2
  fail=1
fi
if git -C "$REPO" show "$BASE:ios/Clikgate.podspec" > "$WORK/base.podspec" 2>/dev/null && cmp -s "$WORK/base.podspec" "$IOS_DIR/Clikgate.podspec"; then
  echo "Clikgate.podspec: byte for byte the base's"
else
  echo "error: Clikgate.podspec differs from the base's (the Clikgate pod must stay as it is)" >&2
  fail=1
fi
git -C "$REPO" show "$BASE:ios/Package.swift" > "$WORK/base.Package.swift" 2>/dev/null || : > "$WORK/base.Package.swift"
python3 - "$IOS_DIR/Package.swift" "$WORK/base.Package.swift" "$IOS_DIR/ClikgateEngage.podspec" "$IOS_DIR/ClikgateEngageBlocks.podspec" <<'PY' || fail=1
import re, sys
pkg, base = open(sys.argv[1]).read(), open(sys.argv[2]).read()
addon = open(sys.argv[3]).read()
blocks = open(sys.argv[4]).read()

def products(text):
    return {m.group(1): re.findall(r'"([^"]+)"', m.group(2))
            for m in re.finditer(r'\.library\(\s*name:\s*"([^"]+)",\s*targets:\s*\[([^\]]*)\]', text)}

def target(text, name):
    m = re.search(r'\.target\(\s*name:\s*"%s",(.*?)\n\s*\),' % name, text, re.S)
    return re.sub(r"\s+", " ", m.group(1)) if m else None

now, was = products(pkg), products(base)
if now.get("Clikgate") != was.get("Clikgate", ["Clikgate", "ClikgateEngage"]):
    sys.exit(f"error: Package.swift: the Clikgate product must hold what it held: {was.get('Clikgate')}")
for name in ("Clikgate", "ClikgateEngage"):
    if base and target(pkg, name) != target(base, name):
        sys.exit(f"error: Package.swift: the {name} target changed")
if now.get("ClikgateEngage") != ["ClikgateMessages"]:
    sys.exit("error: Package.swift: the ClikgateEngage product (the add-on) must hold the ClikgateMessages target only")
if set(now) != {"Clikgate", "ClikgateEngage", "ClikgateEngageBlocks", "ClikgatePush", "ClikgateNotificationService",
                "ClikgateRichPush", "ClikgateRichPushService", "ClikgateRichPushContent", "ClikgateGuidance"}:
    sys.exit(f"error: Package.swift: nine products, Clikgate, the ClikgateEngage add-on, its blocks, ClikgatePush, "
             f"ClikgateNotificationService, the three of the rich push add-on and ClikgateGuidance (found {sorted(now)})")
for name, deps in (("ClikgatePush", ['"Clikgate"']), ("ClikgateNotificationService", []), ("ClikgateRichPush", ['"Clikgate", "ClikgateRichPushService"']),
                   ("ClikgateRichPushService", []), ("ClikgateRichPushContent", []),
                   ("ClikgateGuidance", ['"ClikgateMessages", "Clikgate"'])):
    if now.get(name) != [name]:
        sys.exit(f"error: Package.swift: the {name} product must hold the {name} target only")
    if re.findall(r"dependencies:\s*\[([^\]]*)\]", target(pkg, name) or "") != deps:
        sys.exit(f"error: Package.swift: the {name} target depends on {deps or 'nothing'} only")
if now.get("ClikgateEngageBlocks") != ["ClikgateEngageBlocks"]:
    sys.exit("error: Package.swift: the ClikgateEngageBlocks product must hold the ClikgateEngageBlocks target only")
if 'dependencies: ["ClikgateMessages"]' not in (target(pkg, "ClikgateEngageBlocks") or ""):
    sys.exit("error: Package.swift: the ClikgateEngageBlocks target depends on the message module only")
if ("s.module_name      = 'ClikgateEngageBlocks'" not in blocks or "s.dependency 'ClikgateEngage', s.version.to_s" not in blocks
        or re.findall(r"s\.dependency", blocks) != ["s.dependency"]):
    sys.exit("error: ClikgateEngageBlocks.podspec: module ClikgateEngageBlocks, depending on the same version of ClikgateEngage only")
if re.findall(r"source_files\s*=\s*(.*)", blocks) != ["'Sources/ClikgateEngageBlocks/**/*.swift'"] or ".subspec" in blocks:
    sys.exit("error: ClikgateEngageBlocks.podspec: the blocks module's sources only")
if "s.module_name      = 'ClikgateMessages'" not in addon or not re.search(r"s\.dependency 'Clikgate', '>= [0-9.]+', '< [0-9.]+'", addon):
    sys.exit("error: ClikgateEngage.podspec: module ClikgateMessages, depending on a range of the Clikgate pod")
if re.findall(r"source_files\s*=\s*(.*)", addon) != ["'Sources/ClikgateMessages/**/*.swift'"] or ".subspec" in addon:
    sys.exit("error: ClikgateEngage.podspec: the message module's sources only")
print("packaging: the Clikgate product and pod as they were; the ClikgateEngage add-on holds the message module only,"
      " and its blocks add-on the blocks module only")
PY

[ $fail = 0 ] && echo "The Clikgate SDK is unchanged."
exit $fail
