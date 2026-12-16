# The simulator half of the test matrix. Sourced by the layer's tools.
#
# This project tests on three devices and no others:
#
#   1. iPhone Duo                    - simulator
#   2. iPad Pro 13-inch (M5)         - simulator
#   3. iPad Pro 12.9-inch (5th gen)  - the physical iPad, through device_matrix.sh
#
# There is no "next best device". A suite that cannot find its matrix device
# fails and says so, instead of quietly measuring a device nobody chose; and
# nothing here creates a simulator, so a missing device is a setup problem to
# report, not something to paper over.
#
# `simulator_udid [ipad|iphone|<name>|<udid>]` prints the UDID of that matrix
# device, preferring an instance that is already booted, then the newest iOS
# runtime among those that are not. Anything off the matrix
# is refused with exit 2, including a name or UDID passed in SIMULATOR.
# `simulator_name <udid>` prints the display name, for the log line that says
# which device actually ran.

# The names Xcode gives them, as prefixes: Xcode appends details such as
# "(16GB)" to some device names, and that suffix is not ours to depend on.
# Use the project's existing non-killing deadline helper for simulator calls.
. "$(dirname "${BASH_SOURCE[0]}")/fixtures.sh"

WOLKARA_MATRIX_IPAD="iPad Pro 13-inch (M5)"
WOLKARA_MATRIX_IPHONE="iPhone Duo"
WOLKARA_MATRIX_PHYSICAL="iPad Pro 12.9-inch (5th generation)"

simulator_udid() {
    local wanted=${1:-ipad} data
    # `-c`, not `-`: the program arrives on the command line so that stdin stays
    # free for simctl's JSON.
    data=$(fixture_step "resolve matrix simulator" xcrun simctl list devices available -j) || return $?
    printf '%s' "$data" | python3 -c '
import json, re, sys

# Lower-case name prefixes, so "(16GB)" and any other suffix still matches.
MATRIX = {"ipad": "ipad pro 13-inch (m5)", "iphone": "iphone duo"}
LABELS = {"ipad": "iPad Pro 13-inch (M5)", "iphone": "iPhone Duo"}

wanted = sys.argv[1].strip()

# Each device carries the iOS version of its runtime, so that when one name exists on
# several runtimes (the GitHub image has the iPad on iOS 27.0 and 27.2) the newest
# is chosen: the one the installed SDK builds for and the baselines were drawn on.
devices = []
for runtime, group in json.load(sys.stdin)["devices"].items():
    version = tuple(int(n) for n in re.findall(r"\d+", runtime.rsplit(".", 1)[-1]))
    for d in group:
        d["runtime_version"] = version
        devices.append(d)


def on_matrix(name):
    return any(name.lower().startswith(prefix) for prefix in MATRIX.values())


if wanted.lower() in MATRIX:
    prefix = MATRIX[wanted.lower()]
    found = [d for d in devices if d["name"].lower().startswith(prefix)]
    missing = "no %s simulator on this machine" % LABELS[wanted.lower()]
elif wanted:
    # A name matches the same way the matrix keys do - by prefix - so the
    # "(16GB)" Xcode appends to some device names does not turn a matrix device
    # into an unrecognised one.
    found = [
        d for d in devices
        if on_matrix(d["name"]) and (d["udid"] == wanted or d["name"].lower().startswith(wanted.lower()))
    ]
    missing = "%s is not on the test matrix" % wanted
else:
    found, missing = [], "no device was asked for"

if not found:
    sys.stderr.write(
        "%s. Tests run on iPad Pro 13-inch (M5) and iPhone Duo in the simulator, "
        "and on the iPad Pro 12.9-inch (5th generation) on hardware; nothing else.\n" % missing
    )
    raise SystemExit(2)

# Newest runtime first, then a booted instance ahead of the rest (a stable sort).
found.sort(key=lambda d: d["runtime_version"], reverse=True)
found.sort(key=lambda d: d["state"] != "Booted")
print(found[0]["udid"])' "$wanted"
}

simulator_name() {
    local data
    data=$(fixture_step "read matrix simulator name" xcrun simctl list devices -j) || return $?
    printf '%s' "$data" | python3 -c '
import json, sys
for group in json.load(sys.stdin)["devices"].values():
    for device in group:
        if device["udid"] == sys.argv[1]:
            print(device["name"])
            raise SystemExit
print(sys.argv[1])' "$1"
}

# Resolve SIMULATOR (or the matrix default) once, print the device, and export
# the UDID as SIMULATOR so a script that shells out to the platform's own tools
# hands them the same device.
simulator_use() {
    local wanted=${1:-${SIMULATOR:-ipad}}
    SIM_ID=$(simulator_udid "$wanted") || exit 2
    SIMULATOR=$SIM_ID
    export SIMULATOR
    SIM_NAME=$(simulator_name "$SIM_ID") || exit 2
    printf '%s: %s (%s)\n' "$(basename "${BASH_SOURCE[1]:-script}" .sh)" "$SIM_NAME" "$SIM_ID" >&2
}

# For a fresh machine with nothing booted, such as a hosted CI runner: a first boot takes minutes,
# so the Validate workflow starts it early, in the background, and each suite still waits for its
# simulator to finish booting. Not for a Mac someone is using: it boots a device, which on a
# person's Mac is their decision.
#
# simulator_start_boot [ipad|iphone]   starts booting that matrix simulator and returns at once.
simulator_start_boot() {
    simulator_use "${1:-${SIMULATOR:-ipad}}"
    nohup xcrun simctl boot "$SIM_ID" > /dev/null 2>&1 &
}

# simulator_app_documents <bundle id> [ipad|iphone]   prints that app's Documents folder on the
# matrix simulator, where the fixtures leave the pictures they drew.
simulator_app_documents() {
    local udid
    udid=$(simulator_udid "${2:-${SIMULATOR:-ipad}}") || return 2
    printf '%s/Documents\n' "$(xcrun simctl get_app_container "$udid" "$1" data 2>/dev/null)"
}

# One UI suite per simulator, enforced. Two suites on the same device install over each other's
# app, take the foreground from each other and interleave their sheets; whatever runs second then
# reports failures it does not have. Measured twice: on 2026-11-13 a touch-controls suite launched
# on the iPad while the launcher suite was mid-run and its fixture was pulled out from under it,
# and on 2026-11-16 a touch suite's window was in front when the launcher suite drew one baseline,
# which moved 908 pixels of it. Refusing to start is honest; a bogus red lane is not.
#
# simulator_ui_lock <owner>   takes it or exits 3. Released on exit; a lock whose owner is gone is
# taken over, so a killed run cannot wedge the device for every run after it.
simulator_ui_lock() {
    local owner=${1:-$(basename "${BASH_SOURCE[1]:-suite}" .sh)}
    # A global, because the trap that releases it runs after this function has returned: a local
    # name is out of scope by then and the release failed with "unbound variable".
    SIM_UI_LOCK="${TMPDIR:-/tmp}/wolkaraforever-ui-${SIM_ID}.lock"
    if ! mkdir "$SIM_UI_LOCK" 2>/dev/null; then
        local holder
        holder=$(cat "$SIM_UI_LOCK/pid" 2>/dev/null || true)
        if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
            echo "$owner: taking over a stale UI lock (pid $holder is gone)" >&2
            rm -rf "$SIM_UI_LOCK"
            mkdir "$SIM_UI_LOCK" 2>/dev/null || { echo "$owner: cannot take $SIM_UI_LOCK" >&2; exit 3; }
        else
            echo "$owner: another UI suite is using $SIM_NAME ($SIM_UI_LOCK${holder:+, pid $holder})" >&2
            echo "$owner: remove the lock only if no suite is running" >&2
            exit 3
        fi
    fi
    printf '%s\n' "$$" > "$SIM_UI_LOCK/pid"
    trap 'rm -rf "$SIM_UI_LOCK"' EXIT INT TERM
}

# Local validation only. The caller explicitly authorizes clearing one exact
# slot. Use the validated UUID end to end, never a preferred/booted model.
simulator_clean_row() (
    # The EXIT trap outlives the function-local scope on Bash 3.2. The
    # subshell already isolates this ownership state from the caller.
    id=$1 rc=0 state= owned=0
    shift
    if [[ ! "$id" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
        echo 'clean validation: a matrix UUID is required' >&2
        exit 2
    fi
    simulator_use "$id"
    # A separate lifecycle lease covers the child suite's different UI lock.
    # A stale lease is not removed automatically before a destructive operation.
    lease="${TMPDIR:-/tmp}/wolkaraforever-clean-${SIM_ID}.lock"
    if ! mkdir "$lease" 2>/dev/null; then
        echo 'clean validation: another lifecycle lease exists; no erase' >&2
        exit 3
    fi
    printf 'pid=%s\n' "$$" > "$lease/owner"
    clean_slot_state() {
        local data
        data=$(fixture_step "read clean simulator state" xcrun simctl list devices available -j) || return $?
        printf '%s' "$data" | python3 -c '
import json, sys
matches = [d for group in json.load(sys.stdin)["devices"].values() for d in group
           if d["udid"] == sys.argv[1]]
if len(matches) != 1:
    raise SystemExit("clean validation: simulator missing or ambiguous")
print(matches[0]["state"])
' "$SIM_ID"
    }
    cleanup_clean_row() {
        local result=$? final_state
        trap - EXIT
        if [ "$result" -eq 124 ]; then
            echo "clean validation: timed-out work may still be running; lifecycle lease retained" >&2
            exit 125
        fi
        if [ "$result" -eq 125 ] && [ "$owned" -eq 0 ]; then
            echo "clean validation: startup ownership is uncertain; lifecycle lease retained" >&2
            exit 125
        fi
        if [ "$owned" -eq 1 ]; then
            if ! fixture_step "shut down owned simulator" xcrun simctl shutdown "$SIM_ID"; then
                echo "clean validation: shutdown failed; lifecycle lease retained" >&2
                exit 125
            fi
            final_state=$(clean_slot_state) || final_state=unknown
            if [ "$final_state" != Shutdown ]; then
                echo "clean validation: shutdown unconfirmed ($final_state); lifecycle lease retained" >&2
                exit 125
            fi
            echo "clean validation: verified Shutdown for $SIM_NAME" >&2
        fi
        rm -f "$lease/owner"
        rmdir "$lease" || exit 125
        exit "$result"
    }
    trap cleanup_clean_row EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    if [ -e "${TMPDIR:-/tmp}/wolkaraforever-ui-${SIM_ID}.lock" ]; then
        echo 'clean validation: a fixture UI lease exists; no erase' >&2
        exit 3
    fi
    state=$(clean_slot_state) || exit 2
    if [ "$state" != Shutdown ]; then
        printf 'clean validation: %s is %s; no erase\n' "$SIM_NAME" "$state" >&2
        exit 2
    fi
    printf 'clean validation: erasing and starting %s\n' "$SIM_NAME" >&2
    clean_start_step() {
        local result=0
        fixture_step "$@" || result=$?
        [ "$result" -ne 124 ] || exit 124
        [ "$result" -eq 0 ] || exit 125
    }
    clean_start_step "erase clean simulator" xcrun simctl erase "$SIM_ID"
    clean_start_step "boot clean simulator" xcrun simctl boot "$SIM_ID"
    owned=1
    FIXTURE_STEP_LIMIT=${FIXTURE_BOOT_LIMIT:-900} clean_start_step "wait for owned simulator boot" xcrun simctl bootstatus "$SIM_ID" >/dev/null
    "$@" || rc=$?
    exit "$rc"
)
