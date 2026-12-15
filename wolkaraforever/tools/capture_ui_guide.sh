#!/bin/bash
# Draw every launcher page and sheet once, for the user guide, and put the pictures in
# docs/screenshots/ as `ui-<name>.jpg`.
#
#   usage: wolkaraforever/tools/capture_ui_guide.sh [--out <ignored QA directory>]
#
# This is a capture walk, not a test: `test_wow_launcher_ui.sh --guide-captures` asserts nothing
# and compares nothing. The reviewed baselines stay where they are, and `check_ui_policy.sh` is
# still the gate on them.
#
# Canonical guide assets are always from the matrix iPad. Evidence captures can use
# either matrix simulator and must never overwrite the tracked guide assets.
set -euo pipefail
cd "$(dirname "$0")/../.."
usage() { echo "usage: $0 [--out <ignored QA directory>]" >&2; exit 2; }
. wolkaraforever/tools/env.sh

out=docs/screenshots
simulator=ipad
if [ "$#" -ne 0 ]; then
    [ "$#" -eq 2 ] && [ "$1" = --out ] && [ -n "$2" ] || usage
    out=$(python3 - "$2" <<'OUT'
from pathlib import Path
import sys

root = Path.cwd()
out = Path(sys.argv[1]).resolve()
try:
    rel = out.relative_to(root)
except ValueError:
    raise SystemExit("capture_ui_guide: --out must be beneath build/ or logs/")
if len(rel.parts) < 2 or rel.parts[0] not in {"build", "logs"}:
    raise SystemExit("capture_ui_guide: --out must be beneath build/ or logs/")
print(rel)
OUT
    ) || exit 2
    git check-ignore -q -- "$out/ui-home.jpg" || {
        echo "capture_ui_guide: --out must be Git-ignored" >&2; exit 2; }
    simulator=${SIMULATOR:-ipad}
fi

# The images the guide embeds. A name that the walk did not draw fails this script, so a page that
# stopped opening cannot leave the guide pointing at a picture of the page underneath it.
names=(home edition preferences language device-profile render-profile battery-saver
       interface-mode layout-create layout-editor voice-page touchpad-page
       addons-myaddons settings settings-failed about touch-settings)

output=$(SIMULATOR="$simulator" wolkaraforever/tools/test_wow_launcher_ui.sh --guide-captures)
printf '%s\n' "$output" | tail -2
screenshots=$(printf '%s\n' "$output" | sed -n 's/^screenshots: //p' | tail -1)
[ -n "$screenshots" ] && [ -d "$screenshots" ] || {
    echo "capture_ui_guide: the walk did not say where its pictures are" >&2; exit 1; }

touch_output=$(SIMULATOR="$simulator" wolkaraforever/tools/test_touch_gamepad_ui.sh --guide-captures)
touch_screenshots=$(printf '%s\n' "$touch_output" | sed -n 's/^screenshots: //p' | tail -1)
[ -n "$touch_screenshots" ] && [ -s "$touch_screenshots/guide-touch-settings.png" ] || {
    echo "capture_ui_guide: the touch fixture did not write its settings capture" >&2; exit 1; }

mkdir -p "$out"
missing=0
for name in "${names[@]}"; do
    source="$screenshots/guide-$name.png"
    [ "$name" != touch-settings ] || source="$touch_screenshots/guide-touch-settings.png"
    if [ ! -s "$source" ]; then echo "capture_ui_guide: no guide-$name.png" >&2; missing=1; continue; fi
    # 1400 px wide is enough to read every row and keeps the tracked file small; the full-size
    # PNG stays in the simulator container for anyone who wants to look closely.
    [ ! -L "$out/ui-$name.jpg" ] || {
        echo "capture_ui_guide: refusing symlink $out/ui-$name.jpg" >&2; exit 2; }
    sips -Z 1400 -s format jpeg -s formatOptions 80 "$source" \
        --out "$out/ui-$name.jpg" > /dev/null
    printf '  %s/ui-%s.jpg\n' "$out" "$name"
done
[ "$missing" = 0 ] || { echo "capture_ui_guide: some pages did not open; see the fixture log" >&2; exit 1; }
echo "capture_ui_guide: ${#names[@]} pages written"
