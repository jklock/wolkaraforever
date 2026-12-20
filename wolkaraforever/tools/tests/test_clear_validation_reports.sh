#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tree/wolkaraforever/tools" "$work/tree/logs/validation/rows"
cp "$root/wolkaraforever/tools/clear_validation_reports.sh" "$work/tree/wolkaraforever/tools/"
touch "$work/tree/logs/validation/report.md" "$work/tree/logs/validation/report.md.progress" \
    "$work/tree/logs/validation/rows/keep.log" "$work/tree/logs/other.md"
"$work/tree/wolkaraforever/tools/clear_validation_reports.sh" > /dev/null
[ ! -e "$work/tree/logs/validation/report.md" ]
[ ! -e "$work/tree/logs/validation/report.md.progress" ]
[ -f "$work/tree/logs/validation/rows/keep.log" ]
[ -f "$work/tree/logs/other.md" ]
echo 'VALIDATION REPORT CLEANUP PASS: report and sidecar removed, unrelated local files preserved'
