#!/bin/bash
# Background lifecycle, in the simulator, through the adapter's retained entry
# point. It proves backgrounding adds no WolkaraForever frame cap and that the
# bounded event-poll hold releases on foreground and expiry. No game binary or
# account is involved.
set -euo pipefail
cd "$(dirname "$0")/../.."
. wolkaraforever/tools/env.sh
. wolkaraforever/tools/simulators.sh
usage() {
    printf '%s\n' "Usage: $(basename "$0") [--reset-simulator <matrix-UDID>]" \
        "Reset erases all apps, data and settings on that shut-down simulator."
}

reset=0
case "$#:${1:-}" in
    0:) simulator_use "${SIMULATOR:-ipad}" ;;
    1:--help|1:-h) usage; exit 0 ;;
    2:--reset-simulator)
        if [[ ! "$2" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
            usage >&2
            exit 2
        fi
        reset=1
        simulator_use "$2"
        ;;
    *) usage >&2; exit 2 ;;
esac

simulator_ui_lock
trap 'exit 130' INT
trap 'exit 143' TERM
wolkaraforever/tools/prepare.sh
cd build/platform
if [ "$reset" -eq 0 ]; then
    xcrun simctl bootstatus "$SIM_ID" -b > /dev/null
fi
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
mkdir -p build/emulation
xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -isysroot "$SDK" \
    -fobjc-arc -O1 -g -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations \
    -Itranslation/AKSupport \
    translation/AKSupport/AKSupport.m translation/Metal/BackgroundPacing.m translation/AppKit/BackgroundHold.m \
    tests/test_background_pacing.m \
    $(cat translation/Metal/ldflags) -o build/emulation/test_background_pacing
if [ "$reset" -eq 1 ]; then
    # Check immediately before erasing. Never stop a simulator the caller left booted.
    state=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
matches = [d for group in devices.values() for d in group if d["udid"] == sys.argv[1]]
if len(matches) != 1:
    raise SystemExit("Selected simulator is missing or ambiguous")
print(matches[0]["state"])
' "$SIM_ID")
    if [ "$state" != Shutdown ]; then
        printf '%s is %s; refusing to erase a simulator that is not shut down.\n' "$SIM_NAME" "$state" >&2
        exit 2
    fi
    printf 'Erasing apps, data and settings on %s.\n' "$SIM_NAME" >&2
    xcrun simctl erase "$SIM_ID"
    printf 'Booting %s.\n' "$SIM_NAME" >&2
    xcrun simctl boot "$SIM_ID"
    # Keep the parent suite's lock until after this run's simulator shuts down.
    (
        cleanup() {
            local result=$?
            if ! xcrun simctl shutdown "$SIM_ID"; then
                printf 'Could not shut down %s.\n' "$SIM_NAME" >&2
                [ "$result" -ne 0 ] || result=1
            fi
            exit "$result"
        }
        trap cleanup EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        xcrun simctl bootstatus "$SIM_ID" > /dev/null
        xcrun simctl spawn "$SIM_ID" "$PWD/build/emulation/test_background_pacing"
    )
else
    xcrun simctl spawn "$SIM_ID" "$PWD/build/emulation/test_background_pacing"
fi
