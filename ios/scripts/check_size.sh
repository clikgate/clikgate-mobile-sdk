#!/usr/bin/env bash
# Size budgets of the iOS SDK: core < 410 KB, Engage < 98 KB (95 KB before myLink and the token-only stats read; 80 KB
# before share.link); and of the in-app messages add-on (Clikgate Engage: SPM product `ClikgateEngage`,
# `pod 'ClikgateEngage'`, module `ClikgateMessages`) < 723 KB, measured on its own; and of the Question and Reveal
# blocks, an add-on to that add-on (SPM product and module `ClikgateEngageBlocks`) < 135 KB, measured on its own too;
# and of the flow push module (SPM product and module `ClikgatePush`) < 44 KB, measured on its own too;
# and of the rich push add-on < 265 KB for its three modules together (`ClikgateRichPush` < 75 KB in the app,
# `ClikgateRichPushService` < 140 KB in the Notification Service Extension, `ClikgateRichPushContent` < 50 KB in the
# Notification Content Extension); and of the guidance add-on (`ClikgateGuidance`) < 110 KB, on top of the in-app
# messages add-on.
#
#   ios/scripts/check_size.sh
#
# Method (no Xcode project, no simulator): each module is compiled for arm64 iOS 13 the way it
# ships in release builds (whole-module, `-Osize` as the podspec's Release config and the
# XCFramework script use; `-O` reported for information) into one object file. The figure is the
# sum of that object's sections that end up in an app binary: everything except zero-fill
# (__bss/__common, no file size), __LD,__compact_unwind (the linker turns it into the much smaller
# __unwind_info) and the __LLVM marker. No dead stripping is applied, so it is the contribution
# with *every* public API in use (an app that uses less links less).
#
# The add-on is measured the same way, on its own: its module's figure is exactly what installing it adds to an app
# that has the Clikgate SDK, whose core and Engage objects stay what they are (check_core_unchanged.sh proves it).
# It is compiled against both other modules, as apps get it (the referral invite needs Engage). The figures are
# printed (and written to the job summary) so each release can publish them.
#
# A whole-module build leaves out code that no public API reaches, which is right for what ships but would flatter
# a module whose parts aren't wired up yet. So the message module is also built with every internal declaration
# kept, and the check fails when that build is more than 35 % larger than the one that ships (a finished module
# is 15 to 20 % larger that way): then some of its code isn't reachable from its public API, and the figure
# doesn't cover it.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/clikgate-size.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
SDK="$(xcrun -sdk iphoneos --show-sdk-path)"
TARGET="arm64-apple-ios13.0"
CORE_BUDGET=$((410 * 1024))
ENGAGE_BUDGET=$((98 * 1024))
# Both set by the maintainers at the sizes measured with the Question and Reveal blocks (736,746 and 135,907 bytes).
MESSAGES_BUDGET=$((723 * 1024))
BLOCKS_BUDGET=$((135 * 1024))
# The notification service helper (product and pod ClikgateNotificationService) lives in the app's extension, not in
# the app: its own budget, set by the maintainers
NSE_BUDGET=$((24 * 1024))
# The flow push module (product ClikgatePush): its own budget, set by the maintainers (41,063 bytes when it was set)
PUSH_BUDGET=$((44 * 1024))
# The rich push add-on: one budget for its three modules together, and one for each of them; the guidance add-on:
# its own. Set by the maintainers; hard ceilings (trim, do not raise)
RICH_BUDGET=$((265 * 1024))
RICH_APP_BUDGET=$((75 * 1024))
RICH_SERVICE_BUDGET=$((140 * 1024))
RICH_CONTENT_BUDGET=$((50 * 1024))
GUIDANCE_BUDGET=$((110 * 1024))

linked_bytes() { # $1 = object file
  size -m "$1" | awk '/Section/ && !/zerofill/ && !/__LD, __compact_unwind/ && !/__LLVM/ && !/__DWARF/ { gsub(/[():,]/, " "); s += $NF } END { print s + 0 }'
}

build() { # $1 = opt flag; sets CORE / ENGAGE / MESSAGES / BLOCKS / NSE / PUSH
  local dir="$WORK/$1"
  mkdir -p "$dir"
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name Clikgate -parse-as-library -wmo "$1" -c \
    -emit-module -emit-module-path "$dir/Clikgate.swiftmodule" -o "$dir/Clikgate.o" \
    $(find "$IOS_DIR/Sources/Clikgate" -name '*.swift' | sort)
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateEngage -parse-as-library -wmo "$1" -c \
    -I "$dir" -emit-module -emit-module-path "$dir/ClikgateEngage.swiftmodule" -o "$dir/ClikgateEngage.o" \
    $(find "$IOS_DIR/Sources/ClikgateEngage" -name '*.swift' | sort)
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateMessages -parse-as-library -wmo "$1" -c \
    -I "$dir" -emit-module -emit-module-path "$dir/ClikgateMessages.swiftmodule" -o "$dir/ClikgateMessages.o" \
    $(find "$IOS_DIR/Sources/ClikgateMessages" -name '*.swift' | sort)
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateEngageBlocks -parse-as-library -wmo "$1" -c \
    -I "$dir" -o "$dir/ClikgateEngageBlocks.o" $(find "$IOS_DIR/Sources/ClikgateEngageBlocks" -name '*.swift' | sort)
  CORE=$(linked_bytes "$dir/Clikgate.o")
  ENGAGE=$(linked_bytes "$dir/ClikgateEngage.o")
  MESSAGES=$(linked_bytes "$dir/ClikgateMessages.o")
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateNotificationService -parse-as-library -wmo "$1" \
    -application-extension -c -o "$dir/ClikgateNotificationService.o" \
    $(find "$IOS_DIR/Sources/ClikgateNotificationService" -name '*.swift' | sort)
  NSE=$(linked_bytes "$dir/ClikgateNotificationService.o")
  BLOCKS=$(linked_bytes "$dir/ClikgateEngageBlocks.o")
  # The flow push module (product ClikgatePush), compiled against the core as apps get it
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgatePush -parse-as-library -wmo "$1" -c \
    -I "$dir" -o "$dir/ClikgatePush.o" $(find "$IOS_DIR/Sources/ClikgatePush" -name '*.swift' | sort)
  PUSH=$(linked_bytes "$dir/ClikgatePush.o")
  # The rich push add-on: its two extension modules alone, extension-safe APIs only; its app module against the core
  # and the service extension module (whose folder, calls and checks it uses)
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateRichPushService -parse-as-library -wmo "$1" \
    -application-extension -c -emit-module -emit-module-path "$dir/ClikgateRichPushService.swiftmodule" \
    -o "$dir/ClikgateRichPushService.o" $(find "$IOS_DIR/Sources/ClikgateRichPushService" -name '*.swift' | sort)
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateRichPush -parse-as-library -wmo "$1" -c \
    -I "$dir" -o "$dir/ClikgateRichPush.o" $(find "$IOS_DIR/Sources/ClikgateRichPush" -name '*.swift' | sort)
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateRichPushContent -parse-as-library -wmo "$1" \
    -application-extension -c -o "$dir/ClikgateRichPushContent.o" $(find "$IOS_DIR/Sources/ClikgateRichPushContent" -name '*.swift' | sort)
  RICH_APP=$(linked_bytes "$dir/ClikgateRichPush.o")
  RICH_SERVICE=$(linked_bytes "$dir/ClikgateRichPushService.o")
  RICH_CONTENT=$(linked_bytes "$dir/ClikgateRichPushContent.o")
  RICH=$((RICH_APP + RICH_SERVICE + RICH_CONTENT))
  # The guidance add-on, against the message module and the core as apps get it
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateGuidance -parse-as-library -wmo "$1" -c \
    -I "$dir" -o "$dir/ClikgateGuidance.o" $(find "$IOS_DIR/Sources/ClikgateGuidance" -name '*.swift' | sort)
  GUIDANCE=$(linked_bytes "$dir/ClikgateGuidance.o")
}

build_messages_whole() { # sets MESSAGES_WHOLE: the message module at -Osize with every internal declaration kept
  local dir="$WORK/-Osize"
  xcrun swiftc -sdk "$SDK" -target "$TARGET" -module-name ClikgateMessages -parse-as-library -wmo -Osize -enable-testing -c \
    -I "$dir" -o "$dir/ClikgateMessages.whole.o" $(find "$IOS_DIR/Sources/ClikgateMessages" -name '*.swift' | sort)
  MESSAGES_WHOLE=$(linked_bytes "$dir/ClikgateMessages.whole.o")
}

kb() { awk -v b="$1" 'BEGIN { printf "%.1f KB", b / 1024 }'; }

build -O
echo "-O     (info):   core $(kb "$CORE"), Engage $(kb "$ENGAGE"), in-app messages $(kb "$MESSAGES"), Question and Reveal blocks $(kb "$BLOCKS")"
build -Osize
echo "-Osize (budget): core $(kb "$CORE") (< 410 KB), Engage $(kb "$ENGAGE") (< 98 KB); in-app messages add-on $(kb "$MESSAGES") (< 723 KB)"
echo "the add-on adds $(kb "$MESSAGES") to an app with the Clikgate SDK, which stays as it is"
echo "-Osize (budget): the Question and Reveal blocks $(kb "$BLOCKS") (< 135 KB) on top of that, $BLOCKS bytes; in-app messages $MESSAGES bytes"
echo "notification service helper (in the app's extension): $(kb "$NSE") (< 24 KB), $NSE bytes"
echo "flow push module ClikgatePush: $(kb "$PUSH") (< 44 KB), $PUSH bytes, on top of the core ($CORE bytes)"
echo "rich push add-on: $(kb "$RICH") (< 265 KB), $RICH bytes: in the app $(kb "$RICH_APP") (< 75 KB, $RICH_APP bytes), service extension $(kb "$RICH_SERVICE") (< 140 KB, $RICH_SERVICE bytes), content extension $(kb "$RICH_CONTENT") (< 50 KB, $RICH_CONTENT bytes)"
echo "guidance add-on ClikgateGuidance: $(kb "$GUIDANCE") (< 110 KB), $GUIDANCE bytes, on top of the in-app messages add-on"
build_messages_whole
echo "in-app messages with every internal declaration kept: $(kb "$MESSAGES_WHOLE") (what ships is what the public API reaches)"

fail=0
[ "$CORE" -lt "$CORE_BUDGET" ] || { echo "error: core iOS SDK is $(kb "$CORE"), budget 410 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
[ "$ENGAGE" -lt "$ENGAGE_BUDGET" ] || { echo "error: ClikgateEngage is $(kb "$ENGAGE"), budget 98 KB" >&2; fail=1; }
[ "$NSE" -lt "$NSE_BUDGET" ] || { echo "error: the notification service helper is $(kb "$NSE"), budget 24 KB" >&2; fail=1; }
[ "$PUSH" -lt "$PUSH_BUDGET" ] || { echo "error: the flow push module ClikgatePush is $(kb "$PUSH"), budget 44 KB" >&2; fail=1; }
[ "$RICH" -lt "$RICH_BUDGET" ] || { echo "error: the rich push add-on is $(kb "$RICH"), budget 265 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
[ "$RICH_APP" -lt "$RICH_APP_BUDGET" ] || { echo "error: the rich push app module is $(kb "$RICH_APP"), budget 75 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
[ "$RICH_SERVICE" -lt "$RICH_SERVICE_BUDGET" ] || { echo "error: the rich push service extension module is $(kb "$RICH_SERVICE"), budget 140 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
[ "$RICH_CONTENT" -lt "$RICH_CONTENT_BUDGET" ] || { echo "error: the rich push content extension module is $(kb "$RICH_CONTENT"), budget 50 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
[ "$GUIDANCE" -lt "$GUIDANCE_BUDGET" ] || { echo "error: the guidance add-on is $(kb "$GUIDANCE"), budget 110 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
[ "$MESSAGES" -lt "$MESSAGES_BUDGET" ] || { echo "error: the in-app messages add-on is $(kb "$MESSAGES"), budget 723 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
[ "$BLOCKS" -lt "$BLOCKS_BUDGET" ] || { echo "error: the Question and Reveal blocks are $(kb "$BLOCKS"), budget 135 KB (a hard ceiling: trim, do not raise it)" >&2; fail=1; }
# More than 35 % of code that no public API reaches: the figure above would leave out parts that aren't wired up yet
[ $((MESSAGES_WHOLE * 100)) -le $((MESSAGES * 135)) ] || { echo "error: the in-app message module holds code its public API doesn't reach ($(kb "$MESSAGES_WHOLE") with everything kept against $(kb "$MESSAGES") shipped): wire it up or remove it, so the size figure covers the whole module" >&2; fail=1; }
[ -z "${GITHUB_STEP_SUMMARY:-}" ] || echo "iOS sizes (-Osize, arm64): core $(kb "$CORE"), Engage $(kb "$ENGAGE"), in-app messages add-on $(kb "$MESSAGES") (on top of the Clikgate SDK), Question and Reveal blocks $(kb "$BLOCKS") (on top of that), ClikgatePush $(kb "$PUSH"), notification service helper $(kb "$NSE"), rich push add-on $(kb "$RICH") (app $(kb "$RICH_APP"), service extension $(kb "$RICH_SERVICE"), content extension $(kb "$RICH_CONTENT")), guidance add-on $(kb "$GUIDANCE")" >> "$GITHUB_STEP_SUMMARY"
exit $fail
