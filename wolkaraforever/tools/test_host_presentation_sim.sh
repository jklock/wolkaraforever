#!/bin/bash
# Present the shipping Shell windows in an unsigned simulator app, without a guest.
# The normal countdown and Close action end their own fixture process.
set -euo pipefail
cd "$(dirname "$0")/../.."
. wolkaraforever/tools/env.sh
. wolkaraforever/tools/simulators.sh
simulator_use "${SIMULATOR:-ipad}"
simulator_ui_lock test_host_presentation
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh
root=$PWD
derived="$root/build/host-presentation-sim"
FIXTURE_STEP_LIMIT=900 fixture_step "boot of $SIM_NAME" xcrun simctl bootstatus "$SIM_ID" -b > /dev/null
echo 'step: build shipping Shell presentation fixture'
build_rc=0
FIXTURE_STEP_LIMIT=${FIXTURE_COMPILE_LIMIT:-900} fixture_step "build shipping Shell presentation fixture" \
    xcodebuild -project build/platform/Tolkara.xcodeproj -scheme TolkaraDiagnostics \
    -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' -configuration Release \
    -derivedDataPath "$derived" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= CODE_SIGN_IDENTITY= \
    GUEST_EXE= NATIVE_GUEST_SHIMS=GENERIC TOLKARA_SYSTEM_ROOTS=YES TOLKARA_EXPERIMENTAL_ADAPTERS= TOLKARA_PROFILE= TOLKARA_MODE= \
    OBJROOT="$derived/Intermediates.noindex" SYMROOT="$derived/Products" build \
    > "$root/build/host-presentation-build.log" 2>&1 || build_rc=$?
if [ "$build_rc" -ne 0 ]; then
    tail -25 "$root/build/host-presentation-build.log" >&2
    exit "$build_rc"
fi
app="$derived/Products/Release-iphonesimulator/TolkaraDiagnostics.app"
python3 - "$app" <<'PY'
from pathlib import Path
import plistlib, sys
app = Path(sys.argv[1])
adapters = list((app / 'Frameworks').glob('ak*.dylib'))
if not adapters or not (app / 'Frameworks/libAKSupport.dylib').is_file():
    raise SystemExit('generic simulator build: missing compatibility adapters')
with (app / 'CompatibilityRootCertificates.plist').open('rb') as stream:
    roots = plistlib.load(stream)
if not isinstance(roots, list) or not roots or not all(isinstance(root, bytes) and root for root in roots):
    raise SystemExit('generic simulator build: missing builder public roots')
if sorted(path.name for path in (app / 'Guest/Profiles').glob('*.json')) != ['wow-forever.json']:
    raise SystemExit('generic simulator build: expected the Forever-only packaged profile')
print(f'GENERIC SIMULATOR LINK PASS: {len(adapters)} adapters, {len(roots)} public roots, Forever-only profile')
PY
bundle=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Info.plist")
fixture_refuse_if_running "$bundle"
fixture_step 'install shipping Shell presentation fixture' xcrun simctl install "$SIM_ID" "$app"
for mode in countdown close; do
    log="$root/build/host-presentation-$mode.log"
    if [ "$mode" = close ]; then
        fixture_launch "$log" "$bundle" --selftest=host-presentation --presentation-close --presentation-german-large
    else
        fixture_launch "$log" "$bundle" --selftest=host-presentation
    fi
    grep -Eq 'selftest: host-presentation PASS [1-9][0-9]*/[1-9][0-9]* checks' "$log"
    grep -q 'HOST PRESENTATION EXIT: shipping cleanup observed' "$log"
    if grep -Eq 'selftest: host-presentation FAIL|preparing original guest|starting guest' "$log"; then
        echo 'HOST PRESENTATION FAIL: failed assertion or unexpected guest path' >&2
        exit 1
    fi
    if [ "$mode" = close ]; then
        grep -q 'closing now: the user pressed Close WolkaraForever' "$log"
    else
        grep -q 'closing in 0' "$log"
    fi
done
echo "HOST PRESENTATION SIM PASS: $SIM_NAME; shipping scene, startup/progress/failure, English countdown, German largest-text Close, actual cleanup"
