#!/usr/bin/env bash
# Type-checks the iOS glue (every Swift file in react-native-engage/ios) without building the Clikgate Engage
# add-on, against a stand-in module that declares the add-on's public API
# (scripts/ios-addon-standin/ClikgateMessagesStandIn.swift). It fails when:
#
#   1. the Swift glue doesn't type-check in Swift 5 mode for the iOS simulator;
#   2. it doesn't type-check, without a single warning, with complete concurrency checking;
#   3. a selector the Objective-C++ files (ios/*.mm) send to the Swift classes is not in the Objective-C header
#      Swift makes for them: messages to `[ClikgateMessagesRN shared]`, `[ClikgateValuesRN shared]`, to variables declared as
#      `ClikgateMessagesRN *` or `ClikgateRNPlaceContainer *`, the initialiser after
#      `[ClikgateRNPlaceContainer alloc]`, and properties read or set with dot syntax on those variables;
#   4. a public declaration of the stand-in is not in the add-on's own sources, when they are here
#      (ios/Sources/ClikgateMessages/Public/*.swift at the repository root, or the folder given with --addon).
#      What is compared: each stand-in line that says `public`, continued until its brackets close and cut at
#      its body's `{`, with all white space removed, must appear in the add-on's public Swift files with whole-line
#      comments and all white space removed. Without the add-on's sources this step is skipped, and says so.
#
# Needs macOS with the Xcode command-line tools (swiftc, xcrun, the iOS simulator SDK) and python3. Elsewhere
# it says that it was skipped and exits 0. It writes only to a new temporary directory, which it leaves in
# place for a look at the generated header.
#
# Usage: react-native-engage/scripts/check_ios_glue.sh [--addon <folder of the add-on's Public/*.swift>]
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PKG="$(cd "$HERE/.." && pwd)"
ROOT="$(cd "$PKG/.." && pwd)"
ADDON="$ROOT/ios/Sources/ClikgateMessages/Public"
ADDON_GIVEN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --addon)
      [ $# -ge 2 ] || { echo "error: --addon needs a folder" >&2; exit 2; }
      ADDON="$2"; ADDON_GIVEN=1; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ] || ! command -v xcrun >/dev/null 2>&1 \
  || ! SDK="$(xcrun --sdk iphonesimulator --show-sdk-path 2>/dev/null)" || [ -z "$SDK" ]; then
  echo "check_ios_glue: skipped (needs macOS with the Xcode command-line tools and the iOS simulator SDK)."
  exit 0
fi
command -v python3 >/dev/null 2>&1 || { echo "error: python3 is needed" >&2; exit 2; }
if [ "$ADDON_GIVEN" = 1 ] && [ ! -d "$ADDON" ]; then
  echo "error: no folder $ADDON" >&2
  exit 2
fi

TARGET="arm64-apple-ios15.1-simulator"
STANDIN="$HERE/ios-addon-standin/ClikgateMessagesStandIn.swift"
WORK="$(mktemp -d -t clikgate-ios-glue)"
HEADER="$WORK/ClikgateReactNativeEngage-Swift.h"

shopt -s nullglob
SWIFT_FILES=("$PKG"/ios/*.swift)
MM_FILES=("$PKG"/ios/*.mm)
shopt -u nullglob
[ ${#SWIFT_FILES[@]} -gt 0 ] || { echo "error: no Swift file in $PKG/ios" >&2; exit 1; }

echo "check_ios_glue: $(xcrun swiftc --version 2>&1 | head -1)"
echo "  the stand-in module: $STANDIN"
xcrun swiftc -emit-module -module-name ClikgateMessages -sdk "$SDK" -target "$TARGET" -swift-version 5 \
  -emit-module-path "$WORK/ClikgateMessages.swiftmodule" "$STANDIN"

echo "  type-check, Swift 5 (${#SWIFT_FILES[@]} files), with the Objective-C header"
xcrun swiftc -typecheck -sdk "$SDK" -target "$TARGET" -swift-version 5 -I "$WORK" \
  -module-name ClikgateReactNativeEngage -emit-objc-header-path "$HEADER" "${SWIFT_FILES[@]}"

echo "  type-check, Swift 5 with complete concurrency checking, warnings as errors"
xcrun swiftc -typecheck -sdk "$SDK" -target "$TARGET" -swift-version 5 -I "$WORK" \
  -module-name ClikgateReactNativeEngage -strict-concurrency=complete -warnings-as-errors "${SWIFT_FILES[@]}"

echo "  selectors the Objective-C++ files send to Swift"
python3 - "$HEADER" "${MM_FILES[@]}" <<'PY'
import re
import sys

header_path, mm_paths = sys.argv[1], sys.argv[2:]
CLASSES = ("ClikgateMessagesRN", "ClikgateRNPlaceContainer", "ClikgateValuesRN")
OPEN, CLOSE = "([{", ")]}"


def strip_comments_and_strings(text):
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    text = re.sub(r"//[^\n]*", " ", text)
    return re.sub(r'@?"(?:\\.|[^"\\\n])*"', '""', text)


def matching(text, start):
    """Index of the bracket closing the one at `start`."""
    depth = 0
    for i in range(start, len(text)):
        if text[i] in OPEN:
            depth += 1
        elif text[i] in CLOSE:
            depth -= 1
            if depth == 0:
                return i
    return -1


def top_level(text):
    """The text with everything inside brackets blanked out."""
    out, depth = [], 0
    for ch in text:
        if ch in CLOSE:
            depth -= 1
        out.append(ch if depth == 0 else " ")
        if ch in OPEN:
            depth += 1
    return "".join(out)


def selector(text):
    flat = top_level(text)
    keywords = re.findall(r"(?<![\w:])(\w+)\s*:(?!:)", flat)
    if keywords:
        return "".join(k + ":" for k in keywords)
    word = re.match(r"\s*(\w+)", flat)
    return word.group(1) if word else ""


# What the header declares, per class
declared = {}
header = open(header_path, encoding="utf-8").read()
for name, body in re.findall(r"@interface (\w+)\b[^\n]*\n(.*?)\n@end", header, flags=re.S):
    names = declared.setdefault(name, set())
    for line in body.split("\n"):
        line = line.strip()
        prop = re.search(r"@property\s*\(([^)]*)\)\s*(.*?);", line)
        if prop:
            block = re.search(r"\(\^\s*(?:_Nullable|_Nonnull)?\s*(\w+)\)", prop.group(2))
            pname = block.group(1) if block else re.findall(r"\w+", prop.group(2))[-1]
            names.add(pname)
            if "readonly" not in prop.group(1):
                names.add("set" + pname[0].upper() + pname[1:] + ":")
        elif re.match(r"[-+]\s*\(", line):
            rest = line[matching(line, line.index("(")) + 1:]
            names.add(selector(rest.split(";")[0]))

missing, sent = [], 0
for path in mm_paths:
    text = strip_comments_and_strings(open(path, encoding="utf-8").read())
    variables = dict(
        (var, cls) for cls, var in re.findall(r"\b(%s)\s*\*\s*(\w+)" % "|".join(CLASSES), text)
    )
    for i, ch in enumerate(text):
        if ch != "[":
            continue
        end = matching(text, i)
        if end < 0:
            continue
        inner = text[i + 1:end]
        receiver = inner.lstrip()
        cls, rest = None, None
        if receiver.startswith("["):
            close = matching(receiver, 0)
            nested = " ".join(receiver[1:close].split())
            rest = receiver[close + 1:]
            for name in CLASSES:
                if nested in (name + " shared", name + " alloc"):
                    cls = name
        else:
            word = re.match(r"(\w+)", receiver)
            if word and (word.group(1) in variables or word.group(1) in CLASSES):
                cls = variables.get(word.group(1), word.group(1))
                rest = receiver[word.end():]
        if cls is None:
            continue
        sel = selector(rest)
        if not sel or sel == "alloc":
            continue
        sent += 1
        if sel not in declared.get(cls, set()):
            missing.append("%s: [%s %s]" % (path.rsplit("/", 1)[-1], cls, sel))
    for var, prop in re.findall(r"(?<![\w.])(\w+)\.(\w+)", text):
        if var in variables:
            sent += 1
            if prop not in declared.get(variables[var], set()):
                missing.append("%s: %s.%s (%s)" % (path.rsplit("/", 1)[-1], var, prop, variables[var]))

if sent == 0:
    print("    no message to the Swift classes was found: this check can't read the .mm files")
    sys.exit(1)
if missing:
    print("    not in the Objective-C header Swift makes:")
    for line in sorted(set(missing)):
        print("      " + line)
    sys.exit(1)
print("    %d sends and property uses, all in the header" % sent)
PY

if [ -d "$ADDON" ]; then
  shopt -s nullglob
  ADDON_FILES=("$ADDON"/*.swift)
  shopt -u nullglob
  if [ ${#ADDON_FILES[@]} -eq 0 ]; then
    echo "error: no Swift file in $ADDON" >&2
    exit 1
  fi
  echo "  the stand-in's public declarations against the add-on's sources in $ADDON"
  python3 - "$STANDIN" "${ADDON_FILES[@]}" <<'PY'
import re
import sys

standin_path, addon_paths = sys.argv[1], sys.argv[2:]


def squeeze(text):
    return re.sub(r"\s+", "", text)


addon = squeeze(
    "\n".join(
        line
        for path in addon_paths
        for line in open(path, encoding="utf-8").read().split("\n")
        if not line.strip().startswith("//")
    )
)

lines = open(standin_path, encoding="utf-8").read().split("\n")
declarations = []
i = 0
while i < len(lines):
    line = lines[i]
    if line.strip().startswith("//") or not re.search(r"\bpublic\b", line):
        i += 1
        continue
    text, depth, j = "", 0, i
    while j < len(lines):
        cut = None
        for k, ch in enumerate(lines[j]):
            if ch in "([":
                depth += 1
            elif ch in ")]":
                depth -= 1
            elif ch == "{" and depth == 0:
                cut = k
                break
        text += " " + (lines[j] if cut is None else lines[j][:cut])
        if cut is not None or depth == 0:
            break
        j += 1
    declarations.append(squeeze(text))
    i = j + 1

missing = [d for d in declarations if d not in addon]
if missing:
    print("    not in the add-on's sources (white space removed):")
    for d in missing:
        print("      " + d)
    sys.exit(1)
print("    %d declarations, all in the add-on's sources" % len(declarations))
PY
else
  echo "  the add-on's sources are not in this checkout ($ADDON): declarations not compared"
fi

echo "check_ios_glue: passed (generated header: $HEADER)"
