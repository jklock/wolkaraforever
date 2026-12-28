#!/bin/bash
# Add-on Hub production UI + archive/restore end-to-end on one named simulator.
# Default: modeled provider API and downloadable fixture files served on loopback,
# including a rendered project page and real WebKit download. No provider key.
# Optional: --live-provider, with WK_LIVE_API_KEY in the invoking environment
# forwarded to the app for the real provider smoke test. Any NOT RUN fails the smoke.
set -euo pipefail
mode=fixture
case ${1:-} in
    '') ;;
    --live-provider)
        [ $# = 1 ] && [ -n "${WK_LIVE_API_KEY:-}" ] || {
            echo 'Add-on Hub live provider requires WK_LIVE_API_KEY and no other arguments' >&2; exit 2;
        }
        mode=live ;;
    --real-import)
        [ $# = 1 ] || exit 2
        mode=real-import ;;
    --probe-transport)
        [ $# = 1 ] || { echo 'Use --probe-transport alone' >&2; exit 2; }
        mode=transport ;;
    *) echo "usage: $0 [--live-provider|--probe-transport|--real-import]" >&2; exit 2 ;;
esac
cd "$(dirname "$0")/../.."
. wolkaraforever/tools/env.sh
. wolkaraforever/tools/simulators.sh
. wolkaraforever/tools/fixtures.sh
root=$PWD

# CoreSimulator has occasionally left container operations waiting forever. A live test must
# produce a verdict, not strand the whole simulator matrix behind an uninstall or launch.
simctl() {
    /usr/bin/xcrun simctl "$@" &
    local child=$! waited=0 limit=${WOLKAREFOREVER_SIMCTL_TIMEOUT:-45}
    while kill -0 "$child" 2>/dev/null; do
        if [ "$waited" -ge "$limit" ]; then
            kill "$child" 2>/dev/null || true
            echo "test_addon_hub_live: simctl $1 did not answer within ${limit}s" >&2
            return 124
        fi
        sleep 1
        waited=$((waited + 1))
    done
    wait "$child"
}

if [ "${ADDON_HUB_BUILD_ONLY:-0}" != 1 ]; then
    simulator_use "${SIMULATOR:-ipad}"
    simulator_ui_lock test_addon_hub_live
    # Existing per-simulator lock plus this suite's children. Keep the helper's lock
    # held while cleaning up so another suite cannot race the old recording.
    cleanup() {
        if [ -n "${server_pid:-}" ]; then
            kill "$server_pid" 2>/dev/null || true
            wait "$server_pid" 2>/dev/null || true
        fi
        if [ -n "${record_pid:-}" ]; then
            kill -INT "$record_pid" 2>/dev/null || true
            wait "$record_pid" 2>/dev/null || true
        fi
        rm -rf "$SIM_UI_LOCK"
    }
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    # A cold simulator can take minutes to start; use the other UI suites' boot budget.
    FIXTURE_STEP_LIMIT=900 fixture_step "boot of $SIM_NAME" xcrun simctl bootstatus "$SIM_ID" -b > /dev/null
fi

# An unchanged prepared tree is reused (prepare.sh), so a second suite does not rebuild it.
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh
cd build/platform
APP=build/addon-hub-live/AddonHubLive.app
APP_ABS=$PWD/$APP
OBJ=build/addon-hub-live/obj
OUT=$PWD/build/addon-hub-live
rm -rf build/addon-hub-live
mkdir -p "$APP" "$OBJ"
# The pinned ZIPFoundation the app itself uses. The archive suite already clones it; reuse that
# checkout and insist on the same revision, so this run links the library the app ships with.
revision=$(sed -n 's/^+    revision: //p' "$root"/wolkaraforever/patches/0010*.patch)
ZIP=${ZIPFOUNDATION_SOURCE:-$root/build/addon-archive/ZIPFoundation}
if [ ! -d "$ZIP/.git" ]; then
    git clone --quiet https://github.com/weichsel/ZIPFoundation.git "$ZIP"
    git -C "$ZIP" checkout --quiet "$revision"
fi
[ "$(git -C "$ZIP" rev-parse HEAD)" = "$revision" ] || { echo 'ZIPFoundation revision differs from the app'; exit 1; }

TARGET="-target arm64-apple-ios17.0-simulator"
SYSROOT=$(xcrun --sdk iphonesimulator --show-sdk-path)
CFLAGS="$TARGET -fobjc-arc -O1 -g -Wall -Wextra -Werror -Wno-deprecated-declarations -isysroot $SYSROOT"
SFLAGS="$TARGET -sdk $SYSROOT"
INCLUDES="-Ilauncher/App -Ilauncher/Voice -Ilauncher/Input -Ilauncher/Controller -Ilauncher/WoW -Itests"

sources=(launcher/WoW/*.m launcher/App/LaunchProgressView.m launcher/App/WolkaraForeverTheme.m
         launcher/App/WolkaraForeverLog.m launcher/App/WKLocalization.m launcher/App/WolkaraForeverConfig.m
         launcher/Voice/*.m launcher/Input/*.m launcher/Controller/ControllerInspector.m
         tests/addon_hub_live.m tests/addon_hub_live_main.m tests/test_real_addon_import.m)
objects=()
for source in "${sources[@]}"; do
    object="$OBJ/$(basename "${source%.*}").o"
    # shellcheck disable=SC2086
    xcrun clang $CFLAGS $INCLUDES -c "$source" -o "$object"
    objects+=("$object")
done

# The Swift half: the ZIP extractor the store finds by name, the archive the launcher's backup and
# restore use, and the bundled-package verifier. Built for the simulator with the same pinned
# ZIPFoundation the app ships.
# shellcheck disable=SC2086
xcrun swiftc $SFLAGS -O -wmo -parse-as-library -emit-object -emit-module \
    -module-name ZIPFoundation -module-link-name ZIPFoundation \
    -emit-module-path "$OBJ/ZIPFoundation.swiftmodule" \
    "$ZIP"/Sources/ZIPFoundation/*.swift -o "$OBJ/ZIPFoundation.o"
# shellcheck disable=SC2086
xcrun swiftc $SFLAGS -O -wmo -parse-as-library -emit-object -emit-module -module-name TolkaraLayer \
    -I "$OBJ" -emit-module-path "$OBJ/TolkaraLayer.swiftmodule" \
    launcher/WoW/ForeverUIArchive.swift launcher/WoW/AddonPackage.swift launcher/WoW/AddonArchive.swift \
    -o "$OBJ/TolkaraLayer.o"

# shellcheck disable=SC2086
xcrun swiftc $SFLAGS -O -I "$OBJ" "${objects[@]}" "$OBJ/ZIPFoundation.o" \
    "$OBJ/TolkaraLayer.o" \
    -framework Foundation -framework UIKit -framework QuartzCore -framework CoreGraphics \
    -framework Security -framework UniformTypeIdentifiers -framework GameController \
    -framework AVFAudio -framework Speech -framework WebKit -framework CryptoKit -lz \
    -o "$APP/AddonHubLive"

cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.tolkara.tests.addon-hub-live</string>
<key>CFBundleExecutable</key><string>AddonHubLive</string>
<key>CFBundleName</key><string>Add-on Hub live</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>17.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/></dict>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
</dict></plist>
PLIST

# The add-on's own language tables, so the page draws its sentences rather than keys.
for LANGUAGE in en de fr; do
    mkdir -p "$APP/$LANGUAGE.lproj"
    cp "launcher/App/$LANGUAGE.lproj/Localizable.strings" "$APP/$LANGUAGE.lproj/"
done
# A real archive for the Files import: a small add-on built here with zip(1), so the run imports
# something that is not already in the fabricated installation.
staging=build/addon-hub-live/staging/LiveImported
mkdir -p "$staging"
printf '## Title: Live Imported\n## Version: 3.0\n## Author: Nobody\n## Interface: 16001\n' > "$staging/LiveImported.toc"
printf -- '-- lua\n' > "$staging/Core.lua"
( cd build/addon-hub-live/staging && zip -qr "$APP_ABS/LiveAddon.zip" LiveImported )
# Distinct archives allow the install, update and browser tests to check exact identity.
for addon in APIInstalled HandMade BrowserInstalled CancelQueued; do
    mkdir -p "$OUT/staging/$addon"
    printf '## Title: %s\n## Version: 2.0\n## Interface: 16001\n' "$addon" > "$OUT/staging/$addon/$addon.toc"
    printf '%s\n' '-- fixture archive' > "$OUT/staging/$addon/Core.lua"
    ( cd "$OUT/staging" && zip -qr "$OUT/$addon.zip" "$addon" )
done
if [ "$mode" = real-import ]; then
    assets="$root/build/addon-real-qa"
    mkdir -p "$assets"
    for version in v1.10.28 v1.10.29; do
        gh release download "$version" --repo AdiAddons/AdiBags --pattern "AdiBags-$version.zip" --dir "$assets" --clobber
        cp "$assets/AdiBags-$version.zip" "$APP/"
    done
fi
codesign --force --sign - "$APP" > /dev/null
if [ "${ADDON_HUB_BUILD_ONLY:-0}" = 1 ]; then
    echo "Add-on Hub fixture build: PASS (no simulator touched)"
    exit 0
fi
bundle=org.tolkara.tests.addon-hub-live
fixture_refuse_if_running "$bundle" || exit 1
simctl uninstall "$SIM_ID" "$bundle" > /dev/null 2>&1 || true
simctl install "$SIM_ID" "$APP"
echo "add-on hub $mode: $(simulator_name "$SIM_ID")"

if [ "$mode" = real-import ]; then
    console="$OUT/real-import.log"
    FIXTURE_STEP_LIMIT=180 fixture_launch "$console" "$bundle" --real-import
    grep -E '^REAL IMPORT ' "$console" || true
    grep -qx 'REAL IMPORT PASS' "$console"
    exit
fi

if [ "$mode" = transport ]; then
    console="$OUT/console.log"
    WK_LIVE_API_KEY= SIMCTL_CHILD_WK_LIVE_API_KEY= FIXTURE_STEP_LIMIT=85 \
        fixture_launch "$console" "$bundle" --probe-addon-transport
    cat "$console"
    grep -qx 'ADDON HUB TRANSPORT PASS' "$console"
    exit
fi

# Only this test's files are served and only the loopback interface is bound. The OS
# assigns a port so an unrelated process is neither reused nor evicted.
if [ "$mode" = fixture ]; then
    port_file="$OUT/loopback.port"
    python3 - "$OUT" "$port_file" <<'PY_SERVER' &
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import sys
import time
from urllib.parse import urlsplit

root, port_file = map(Path, sys.argv[1:])
assets = {
    "/assets/api.zip": "APIInstalled.zip",
    "/assets/handmade.zip": "HandMade.zip",
    "/assets/cancel.zip": "CancelQueued.zip",
    "/project/download/1404": "BrowserInstalled.zip",
}

class Fixture(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        route = urlsplit(self.path).path
        if route == "/project":
            payload = (b"<!doctype html><title>Fixture Add-on Project</title>"
                       b"<main><h1>Fixture Add-on Project</h1>"
                       b"<a id='download' href='/project/download/1404'>Download</a></main>")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
        elif route in assets:
            # Leave an update in flight long enough for the cancel action. Its commit
            # is allowed to complete; the following queued update must not start.
            if route == "/assets/handmade.zip":
                time.sleep(0.75)
            payload = (root / assets[route]).read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Disposition", "attachment; filename=" + assets[route])
        else:
            self.send_error(404)
            return
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

with ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as http:
    port_file.write_text(str(http.server_port) + "\n")
    http.serve_forever()
PY_SERVER
    server_pid=$!
    for _ in $(seq 1 50); do
        [ -s "$port_file" ] && break
        kill -0 "$server_pid" 2>/dev/null || break
        sleep 0.1
    done
    [ -s "$port_file" ] || { echo 'Add-on Hub fixture server did not start' >&2; exit 1; }
    read -r port < "$port_file"
    console="$OUT/console.log"
    # A key already in the invoking environment cannot affect deterministic mode.
    WK_LIVE_API_KEY= SIMCTL_CHILD_WK_LIVE_API_KEY= FIXTURE_STEP_LIMIT=330 \
        fixture_launch "$console" "$bundle" --fixture-addons "$port"
    cat "$console"
    grep -Eq '^ADDON HUB FIXTURE PASS: [1-9][0-9]* passed, 0 failed, 0 not run' "$console" &&
        ! grep -Eq '^FIXTURE (FAIL|NOT RUN)' "$console" || {
        echo 'Add-on Hub fixture: missing a complete passing verdict' >&2; exit 1;
    }
    exit 0
fi

# The whole screen, recorded. `recordVideo` finishes on SIGINT and writes the file then.
video=$OUT/live-run.mp4
console=$OUT/console.log
: > "$console"
simctl io "$SIM_ID" recordVideo --codec h264 --force "$video" > /dev/null 2>&1 &
record_pid=$!
sleep 2
started=$(date +%s)

# The key goes in the app's environment, not on disk. fixture_launch terminates a previous run,
# so it cannot be what answers, and reads the app's output from files and its own system log
# rather than the console relay, which drops the end of a run (fixtures.sh). It runs in the
# background so the loop below can answer the app while it runs; the console file is written
# when the app exits.
SIMCTL_CHILD_WK_LIVE_API_KEY="$WK_LIVE_API_KEY" FIXTURE_STEP_LIMIT=330 \
    fixture_launch "$console" org.tolkara.tests.addon-hub-live --live-addons > /dev/null 2>&1 &
launch_pid=$!
documents="$(simctl get_app_container "$SIM_ID" org.tolkara.tests.addon-hub-live data)/Documents"
browser_at=""
for _ in $(seq 1 600); do
    if [ -z "$browser_at" ] && [ -f "$documents/browser-ready" ]; then
        browser_at=$(( $(date +%s) - started ))
        : > "$documents/browser-shot-taken"
    fi
    kill -0 "$launch_pid" 2>/dev/null || break
    sleep 0.5
done
wait "$launch_pid" || true
kill -INT "$record_pid" 2>/dev/null || true
wait "$record_pid" 2>/dev/null || true
unset record_pid
cat "$console"
if ! grep -Eq '^ADDON HUB LIVE PASS: [1-9][0-9]* passed, 0 failed, 0 not run( |$)' "$console" ||
   grep -Eq '^LIVE (FAIL|NOT RUN)( |$)' "$console"; then
    echo "add-on hub live: FAILED" >&2
    grep -E "^LIVE " "$console" || true
    exit 1
fi

# A frame of the in-app browser, from the recording, at the moment the run said the real page was
# on screen. Two seconds in, so the sheet has finished animating under it.
if [ -n "$browser_at" ] && [ -f "$video" ] && command -v ffmpeg > /dev/null; then
    ffmpeg -loglevel error -y -ss "$((browser_at + 2))" -i "$video" -frames:v 1 \
        "$OUT/live-hub-browser-screen.png" || true
fi
echo "add-on hub live: PASS - recording and captures under $OUT"
[ -f "$OUT/live-hub-browser-screen.png" ] && echo "add-on hub live: the in-app browser's page is in $OUT/live-hub-browser-screen.png"
[ -f "$video" ] && echo "add-on hub live: the run is recorded in $video"
echo "--- addon-hub events ---"
grep -F "[addon-hub]" "$documents/wolkaraforever.log" | tail -40 || true
echo "--- captures ---"
ls -1 "$documents"/*.png 2>/dev/null || true
# Last, so a report that keeps only the end of this output still says what a pass could not
# measure and why: every check that was not run, the run's notes, and the verdict line.
echo "--- not run, notes and verdict ---"
grep -E "^LIVE (NOT RUN|INFO)|^ADDON HUB LIVE " "$console" || true
