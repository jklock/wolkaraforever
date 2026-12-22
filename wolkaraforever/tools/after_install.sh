#!/bin/bash
# What happens after the app is on the device, decided by the execution mode.
#
# Run from inside the prepared tree (build/platform) with the mode as its argument.
# Split out of install.sh so it can be tested without building anything: the test puts
# a stub `enroll.sh` and a stub `xcrun` in front of it and asserts what the mode does.
#
# Enrollment is never an install step. The developer-service enrollment is one-time
# device state in the app's device-only Keychain: no install, script or agent creates,
# replaces or forgets it, and there is no USB enrollment here. Developer service
# therefore has nothing to run after an install. Local signing checks that the page
# container for this build's executable is on the device; External JIT is prepared by
# a JIT enabler at launch and the runtime refuses to enter the guest while anything is
# attached; an unchosen mode does nothing. The rule for each mode is in
# docs/BUILDING.md.
#
# usage: after_install.sh [developer-service|local-signing|external-jit|""]
set -uo pipefail

mode=${1:-}
bundle=${TOLKARA_BUNDLE_ID:-local.tolkara.app}
device=${DEVICE:-}

step() { printf '\n== %s\n' "$*"; }
die() { printf 'after_install: %s\n' "$*" >&2; exit 2; }

[ -n "$device" ] || die "Set DEVICE=<iPad UDID> in local.env (see local.env.example)."

# The page container for an executable is named after the SHA-256 of that executable,
# because that is what the runtime looks for at launch.
page_container_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

# Which page containers the app should be holding for the executables this build was
# made against. Empty in a generic build, where there is nothing to sign for.
expected_containers() {
    local exe
    [ -n "${GUEST_EXE:-}" ] || return 0
    IFS=: read -r -a _exes <<< "$GUEST_EXE"
    for exe in ${_exes[@]+"${_exes[@]}"}; do
        [ -f "$exe" ] || continue
        page_container_sha "$exe"
    done
}

device_has_container() {
    local sha=$1
    xcrun devicectl device info files --device "$device" --domain-type appDataContainer \
        --domain-identifier "$bundle" --username mobile 2>/dev/null | grep -q "$sha"
}

case "$mode" in
developer-service)
    step "after install: nothing (this mode's own step)"
    # The one-time enrollment lives in the app's device-only Keychain. It is not an
    # install step: no install, script or agent creates, replaces or forgets it, and
    # no USB enrollment runs here. Missing or unverifiable enrollment is the device's
    # state and is reported, never repaired by this script.
    echo "   Developer service is installed with the app; its one-time enrollment is stored"
    echo "   on the iPad and is never created, replaced or forgotten by an install. This"
    echo "   script does not run tools/enroll.sh."
    ;;

local-signing)
    step "after install: check the page containers (this mode's own step)"
    # No enrollment here: nothing in this mode signs application code, and the service
    # is not involved. What matters is that the container the runtime will ask for is
    # on the device - a container whose SHA does not match this build's executable is
    # the same as no container at all.
    shas=$(expected_containers)
    if [ -z "$shas" ]; then
        echo "   nothing to check: this is a generic build, with no executable to sign for"
    else
        missing=0
        for sha in $shas; do
            if device_has_container "$sha"; then
                echo "   page container present: ${sha:0:16}…"
            else
                echo "   NO PAGE CONTAINER for ${sha:0:16}… - Local signing cannot start that" >&2
                echo "   executable. Build one with TOLKARA_MODE=local-signing tools/install.sh." >&2
                missing=1
            fi
        done
        [ "$missing" = 0 ] || exit 1
    fi
    ;;

external-jit)
    step "after install: nothing (this mode's own step)"
    echo "   External JIT is prepared by a JIT enabler when the app is launched, and the"
    echo "   runtime refuses to enter the guest while anything is attached. Enrolling would"
    echo "   be work against a service this mode does not use, so none is done."
    ;;

"")
    step "after install: nothing yet (no mode chosen)"
    echo "   The app asks for its execution mode on first launch. Enrollment is one-time"
    echo "   device state and is never created, replaced or forgotten by an install."
    ;;

*)
    die "unknown mode '$mode' (developer-service, local-signing, external-jit, or empty)"
    ;;
esac
