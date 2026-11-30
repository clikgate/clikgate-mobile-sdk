#!/usr/bin/env bash
# Proves that in-app messages leave the SDK without messages (SPM product `ClikgateCore`, `pod 'Clikgate/Core'`)
# exactly as it was: the same source, and byte for byte the same compiled code.
#
#   ios/scripts/check_core_unchanged.sh [base-ref]     # default: where this branch left main
#
# 1. Source: nothing under Sources/Clikgate or Sources/ClikgateEngage differs from the base.
# 2. Compiled code: the core and Engage modules are compiled for arm64 iOS the way they ship (`-Osize`, whole
#    module), once from the base's sources and once from the working tree's, in the same folder, and the object
#    files are compared byte for byte. The same again for the CocoaPods layout (`pod 'Clikgate/Core'`: both source
#    folders in one module).
# 3. Packaging: the `ClikgateCore` product and the `Core` subspec hold the core and Engage only, with the files and
#    settings they had; the core and Engage targets depend on nothing new; and when the message module's sources
#    are added to the CocoaPods module (`pod 'Clikgate'`), everything still compiles as one module.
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
# `pod 'Clikgate'`: the message module's sources join the same module, and it must still compile
if xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name Clikgate -parse-as-library -wmo -Onone -typecheck -D CLIKGATE_POD_SINGLE_MODULE \
     $(find "$IOS_DIR/Sources/Clikgate" "$IOS_DIR/Sources/ClikgateEngage" "$IOS_DIR/Sources/ClikgateMessages" -name '*.swift' | sort) 2>"$WORK/pod.log"; then
  echo "CocoaPods layout: core, Engage and messages compile as one module"
else
  echo "error: the CocoaPods layout (one module) doesn't compile:" >&2
  grep -E "error" "$WORK/pod.log" | head -10 >&2
  fail=1
fi
python3 - "$IOS_DIR/Package.swift" "$IOS_DIR/Clikgate.podspec" <<'PY' || fail=1
import re, sys
pkg = open(sys.argv[1]).read()
pod = open(sys.argv[2]).read()

def targets(product):
    m = re.search(r'\.library\(\s*name:\s*"%s",\s*targets:\s*\[([^\]]*)\]' % product, pkg)
    return re.findall(r'"([^"]+)"', m.group(1)) if m else None

if targets("ClikgateCore") != ["Clikgate", "ClikgateEngage"]:
    sys.exit("error: Package.swift: the ClikgateCore product must hold exactly the Clikgate and ClikgateEngage targets")
if targets("Clikgate") != ["Clikgate", "ClikgateEngage", "ClikgateMessages"]:
    sys.exit("error: Package.swift: the Clikgate product must hold Clikgate, ClikgateEngage and ClikgateMessages")
core = re.search(r'\.target\(\s*name:\s*"Clikgate",(.*?)\n\s*\),', pkg, re.S)
engage = re.search(r'\.target\(\s*name:\s*"ClikgateEngage",(.*?)\n\s*\),', pkg, re.S)
if not core or "dependencies" in core.group(1):
    sys.exit("error: Package.swift: the Clikgate target must have no dependencies")
if not engage or not re.search(r'dependencies:\s*\["Clikgate"\]', engage.group(1)):
    sys.exit("error: Package.swift: the ClikgateEngage target must depend on Clikgate only")

sub = re.search(r"s\.subspec 'Core' do \|(\w+)\|(.*?)\n  end", pod, re.S)
if not sub:
    sys.exit("error: Clikgate.podspec: no Core subspec")
body = sub.group(2)
if "Sources/ClikgateMessages" in body or "dependency" in body:
    sys.exit("error: Clikgate.podspec: the Core subspec must not include or depend on in-app messages")
wanted = "'Sources/Clikgate/**/*.swift', 'Sources/ClikgateEngage/**/*.swift'"
if wanted not in body:
    sys.exit("error: Clikgate.podspec: the Core subspec's source files changed")
if not re.search(r"s\.default_subspecs\s*=\s*'Core',\s*'Messages'", pod):
    sys.exit("error: Clikgate.podspec: `pod 'Clikgate'` must install Core and Messages")
print("packaging: ClikgateCore = core + Engage; pod 'Clikgate/Core' = core + Engage; the full SDK adds messages on top")
PY

[ $fail = 0 ] && echo "The SDK without messages is unchanged."
exit $fail
