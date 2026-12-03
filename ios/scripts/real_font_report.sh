#!/usr/bin/env bash
# The real-font layout reports of the in-app message renderer, for the release pipeline: every case and variant of the
# shared layout conformance suite laid out with CoreText and drawn by the real views, once with the stand-in font
# (Inter 4.1, in the test resources only) and once with the system font, under Mac Catalyst.
#
#   ios/scripts/real_font_report.sh OUT_DIR                     # writes the two reports
#   ios/scripts/real_font_report.sh OUT_DIR CHECKER [PYTHON]    # and checks them with the layout report checker
#
# Writes OUT_DIR/layout-report-ios-stand_in.json and OUT_DIR/layout-report-ios-system.json. CHECKER is the reference's
# report checker script (it takes a report and `--font stand_in` or `--font system`, and exits 1 on an error); PYTHON
# is the interpreter it runs with (default python3). Any error fails the script; warnings are printed.
set -euo pipefail

if [ $# -lt 1 ]; then
  sed -n '2,11p' "$0"
  exit 2
fi
IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
rm -f "$OUT/layout-report-ios-stand_in.json" "$OUT/layout-report-ios-system.json"

cd "$IOS_DIR"
TEST_RUNNER_CLIKGATE_LAYOUT_REPORTS="$OUT" xcodebuild test -scheme Clikgate-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath "$IOS_DIR/build/dd-report" \
  -only-testing:ClikgateMessagesTests/RealFontReportTests -quiet

for font in stand_in system; do
  test -s "$OUT/layout-report-ios-$font.json" || { echo "no $font report" >&2; exit 1; }
  echo "$OUT/layout-report-ios-$font.json"
done

if [ $# -ge 2 ]; then
  CHECKER="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
  PYTHON="${3:-python3}"
  status=0
  for font in stand_in system; do
    echo "== $font"
    # From the checker's project folder, where it finds the reference engine
    (cd "$(dirname "$CHECKER")/.." && "$PYTHON" "$CHECKER" "$OUT/layout-report-ios-$font.json" --font "$font") || status=1
  done
  exit $status
fi
