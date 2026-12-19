#!/usr/bin/env bash
# The real-font layout reports of the in-app message renderer, for the release pipeline: every case and variant of the
# shared layout conformance suite laid out with CoreText and drawn by the real views, once with the stand-in font
# (Inter 4.1, in the test resources only) and once with the system font, under Mac Catalyst. Clikgate Engage's own
# reports cover the designs without a Question or Reveal block; the reports of the blocks add-on cover every design,
# each block in the state its case names.
#
#   ios/scripts/real_font_report.sh OUT_DIR                     # writes the four reports
#   ios/scripts/real_font_report.sh OUT_DIR CHECKER [PYTHON]    # and checks them with the layout report checker
#
# Writes OUT_DIR/layout-report-ios-stand_in.json, OUT_DIR/layout-report-ios-system.json and the same two with
# `blocks-` before the font. CHECKER is the reference's report checker script (it takes a report and `--font stand_in`
# or `--font system`, and exits 1 on an error; for the blocks reports, one whose reference draws the blocks); PYTHON
# is the interpreter it runs with (default python3). Any error fails the script; warnings are printed.
set -euo pipefail

if [ $# -lt 1 ]; then
  sed -n '2,14p' "$0"
  exit 2
fi
IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
REPORTS="stand_in system blocks-stand_in blocks-system"
for report in $REPORTS; do rm -f "$OUT/layout-report-ios-$report.json"; done

cd "$IOS_DIR"
TEST_RUNNER_CLIKGATE_LAYOUT_REPORTS="$OUT" xcodebuild test -scheme Clikgate-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath "$IOS_DIR/build/dd-report" \
  -only-testing:ClikgateMessagesTests/RealFontReportTests -only-testing:ClikgateMessagesTests/BlocksRealFontReportTests -quiet

for report in $REPORTS; do
  test -s "$OUT/layout-report-ios-$report.json" || { echo "no $report report" >&2; exit 1; }
  echo "$OUT/layout-report-ios-$report.json"
done

if [ $# -ge 2 ]; then
  CHECKER="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
  PYTHON="${3:-python3}"
  status=0
  for report in $REPORTS; do
    echo "== $report"
    # From the checker's project folder, where it finds the reference engine
    (cd "$(dirname "$CHECKER")/.." && "$PYTHON" "$CHECKER" "$OUT/layout-report-ios-$report.json" --font "${report#blocks-}") || status=1
  done
  exit $status
fi
