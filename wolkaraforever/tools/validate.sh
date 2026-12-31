#!/bin/bash
# Prove what was tested, and against exactly which commit.
#
# The finding: a validation record was tied to an older commit than the work it claimed
# to cover, and prepare.sh exports HEAD:platform while apply.sh copies
# overlay sources from the working tree - so a dirty checkout can build uncommitted code
# while the evidence names a commit. Evidence that names a commit it did not test is
# worse than no evidence.
#
# So this runs the suites and writes a local point-in-time report under ignored
# logs/validation/. It refuses to run on a dirty worktree unless told to, and says so
# in the report when it is.
#
#   wolkaraforever/tools/validate.sh [--allow-dirty] [--progress] [--full] [--device] [--group <name>] [--ui-review <record>] [--clean-simulator <UUID>] [--out <path>]
#
#   --full    also run the platform suites (test_emulation.sh, test_translation_sim.sh),
#             which are the slow ones
#   --device  also install and pilot on the connected iPad, and record what came back
#   --group   run only the steps of one group, --full ones included, so the groups can run
#             side by side on separate machines and still be this script's own list:
#               mac                            the Mac-side checks and suites, and the
#                                              platform's emulation suite (no simulator)
#               launcher                       the launcher UI policy, baselines and pages
#               simulator                      the touch, voice, controller and audio
#                                              fixtures, and the quick --full simulator suites
#                                              (content view, Metal pacing, Keychain)
#               simulator-translation-addons   the translation adapters and the fixture add-on hub
#               simulator-presentation         content/activation and shipping Shell windows
#               simulator-full                 every simulator group on one named lane;
#                                              SIMULATOR=iphone or SIMULATOR=ipad is required
#             The narrow groups can run on separate hosted runners.
#             The device steps belong to no group: they need the iPad.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 2
root=$PWD
# Resolve the parent, not the report leaf. Both the report and its sidecar must
# stay below the ignored evidence folder, even if a path component is a symlink.
local_report_path() {
    python3 - "$1" <<'REPORT_PATH'
from pathlib import Path
import sys

root = Path.cwd()
base = root / "logs" / "validation"
report = Path(sys.argv[1])
dest = report.parent.resolve() / report.name
if (base.resolve() != base or base not in dest.parents or dest.suffix != ".md"
        or dest.is_symlink() or Path(str(dest) + ".progress").is_symlink()):
    raise SystemExit("validate: progress and status require a report under logs/validation/")
print(dest)
REPORT_PATH
}

if [ "${1:-}" = --status ]; then
    [ "$#" -eq 2 ] || { echo "validate: --status requires one report path" >&2; exit 2; }
    out=$(local_report_path "$2") || exit 2
    [ -f "$out.progress" ] || { echo "validate: no progress timeline for this report" >&2; exit 2; }
    sed -n '1p' "$out.progress"
    sed -n '2,$p' "$out.progress" | tail -8
    last=$(tail -1 "$out.progress")
    case "$last" in
        *" RUN END "*)
            if [ -f "$out" ]; then echo "Final report: present."
            else echo "Final report: missing; the timeline alone is not a validation report."; fi ;;
        *" RUN INTERRUPTED "*) echo "No final verdict was recorded for this attempt." ;;
        *) echo "No terminal event recorded. This does not establish whether the run is still alive." ;;
    esac
    exit 0
fi

. wolkaraforever/tools/env.sh

allow_dirty=0
full=0
device=0
ui_review=""
out=""
group=""
clean_simulator=""
progress=0
progress_path=""
while [ $# -gt 0 ]; do
    case "$1" in
        --allow-dirty) allow_dirty=1;;
        --progress) progress=1;;
        --full) full=1;;
        --device) device=1;;
        --ui-review) shift; ui_review=${1:-};;
        --out) shift; out=${1:-};;
        --clean-simulator)
            shift
            case "${1:-}" in ""|-*) echo 'validate: --clean-simulator requires an exact UUID' >&2; exit 2;; esac
            clean_simulator=$1
            ;;
        --group)
            shift
            case "${1:-}" in ""|-*) echo 'validate: --group requires a name' >&2; exit 2;; esac
            group=$1
            ;;
        *) echo "unknown option: $1" >&2; exit 2;;
    esac
    shift
done

case "$group" in
    ""|mac|launcher|simulator|simulator-translation-addons|simulator-presentation|simulator-full) ;;
    *) echo "unknown group: $group (mac, launcher, simulator, simulator-translation-addons, simulator-presentation, simulator-full)" >&2; exit 2;;
esac
matrix_group=0
case "$group" in simulator-full|simulator-presentation) matrix_group=1;; esac
if [ "$group" = simulator-translation-addons ] && [ -n "$clean_simulator" ]; then matrix_group=1; fi
if [ "$matrix_group" = 1 ]; then
    if [ "$device" = 1 ]; then
        echo "validate: --group $group cannot be combined with --device" >&2
        exit 2
    fi
    case "${SIMULATOR:-}" in
        iphone) lane="iPhone Duo" ;;
        ipad) lane="iPad Pro 13-inch (M5)" ;;
        *) echo "validate: $group requires SIMULATOR=iphone or SIMULATOR=ipad" >&2; exit 2 ;;
    esac
    # The screenshot workflow normally visits both devices. This lane must use the
    # same simulator as every other row, even with a conflicting inherited setting.
    export UI_POLICY_SIMULATORS="$SIMULATOR"
fi
if [ "$device" = 1 ] && [ -z "${DEVICE:-}" ]; then
    echo "validate: --device requires DEVICE in local.env" >&2
    exit 2
fi
if [ -n "$clean_simulator" ]; then
    if [ "$matrix_group" != 1 ] ||
       [[ ! "$clean_simulator" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]]; then
        echo 'validate: --clean-simulator requires simulator-full, simulator-presentation or simulator-translation-addons and the exact matrix UUID' >&2
        exit 2
    fi
    . wolkaraforever/tools/simulators.sh
fi
# A group runs every step it holds, the --full ones included, and never the device.
if [ -n "$group" ]; then full=1; device=0; fi

sha=$(git rev-parse HEAD)
short=$(git rev-parse --short HEAD)
branch=$(git rev-parse --abbrev-ref HEAD)
# The local report is not part of what is being validated.
dirty=$(git status --porcelain)
# A dirty run is named for when it happened, not only for the commit: it is evidence
# about the working tree as much as about the commit, and the two must not be confused
# when someone reads the directory listing.
if [ -z "$out" ]; then
    if [ -n "$dirty" ]; then
        out="logs/validation/$short-dirty-$(date -u '+%Y%m%dT%H%M%SZ').md"
    else
        out="logs/validation/$short.md"
    fi
    if [ "$matrix_group" = 1 ]; then
        out="${out%.md}-$group-$SIMULATOR.md"
    elif [ -n "$group" ]; then
        out="${out%.md}-$group.md"
    fi
fi

if [ -n "$dirty" ] && [ "$allow_dirty" != 1 ]; then
    cat >&2 <<MESSAGE
validate: the working tree is dirty, so anything built now would not be the commit this
          file would name. Commit the work, or run with --allow-dirty and have the
          dirty files recorded as part of the evidence.
MESSAGE
    printf '%s\n' "$dirty" | sed 's/^/          /' >&2
    exit 2
fi

if [ "$progress" = 1 ]; then
    out=$(local_report_path "$out") || exit 2
    progress_path="$out.progress"
fi
mkdir -p "$(dirname "$out")" || exit 2
if [ -n "$progress_path" ]; then
    if [ -e "$out" ] || ! (umask 077; set -C; : > "$progress_path") 2>/dev/null; then
        echo "validate: report or timeline exists; use a new --out path for each attempt" >&2
        exit 2
    fi
fi

# Record only fixed suite labels, relative tool names and verdicts: subprocess
# output and configuration never go into the timeline.
progress_event() {
    [ -n "${progress_path:-}" ] || return 0
    printf '%s %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >> "$progress_path"
}
completed=0
case "${SIMULATOR:-}" in
    ipad|iphone) progress_simulator=$SIMULATOR ;;
    "") progress_simulator=default ;;
    *) progress_simulator=unrecorded ;;
esac
progress_event RUN START "sha=$sha" "group=${group:-all}" "simulator=$progress_simulator" "physical=$device" || exit 2

# One pilot session for the whole run. The pilot keeps its work files per run, and a run is
# this script - not each of the commands below. Without this, `pilot.sh cycle` recorded a
# baseline in one directory and `pilot.sh log` looked in another, so the log step could not
# tell a fresh launch from a stale log.
# Only the physical-device sequence calls Pilot. A directory provided by the
# caller belongs to the caller and must be left intact, even after a failed run.
owned_pilot_session=""
if [ "$device" = 1 ] && [ -z "${PILOT_SESSION:-}" ]; then
    owned_pilot_session=$(mktemp -d -t pilot-validation) || exit 2
    export PILOT_SESSION="$owned_pilot_session"
fi
log=$(mktemp)
# Written to a temporary file and moved into place at the end, so a run that is
# interrupted leaves no half-manifest that reads like evidence.
record=$(mktemp "$(dirname "$out")/.validation-report.XXXXXX") || exit 2
cleanup() {
    local rc=$?
    if [ "$completed" = 0 ]; then progress_event RUN INTERRUPTED "exit=$rc" || true; fi
    rm -f "$log" "$record" "${details:-}" "${known_failures:-}"
    if [ -n "$owned_pilot_session" ]; then rm -rf -- "$owned_pilot_session"; fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# Establish the timeline before the first potentially blocking simulator query.
if [ -n "$clean_simulator" ]; then
    progress_event PREFLIGHT START simulator-resolution || exit 2
    echo 'validate: resolving the original simulator slot (bounded discovery)'
    selected=$(simulator_udid "$clean_simulator") || exit $?
    display_name=$(simulator_name "$selected") || exit $?
    case "$display_name" in
        "$lane"|"$lane ("*) ;;
        *) echo 'validate: UUID does not match the selected simulator lane' >&2; exit 2;;
    esac
    progress_event PREFLIGHT END simulator-resolution PASS || exit 2
fi

# What the iPad is, in words that can be committed. `devicectl`'s own summary carries
# the model identifier and the OS version, and the device's UDID as well - which is the
# one part that must not end up in a file in the repository.
details=$(mktemp)
device_description() {
    xcrun devicectl device info details --device "$DEVICE" > "$details" 2>/dev/null || true
    local model os
    # `devicectl` prints "Marketing Name", not "Model", so the first version of this
    # line never matched and every record said "an iPad" - a device result has to name
    # the device, or it is not a device result. Keep the Model fallback for a future
    # output change, and never fall back to anything that identifies the unit.
    model=$(sed -n 's/.*Marketing Name: *//p' "$details" | head -1 | cut -c1-60)
    [ -n "$model" ] || model=$(sed -n 's/.*[Mm]odel[^:]*: *//p' "$details" | head -1 | cut -c1-60)
    os=$(sed -n 's/.*OS [Vv]ersion[^:]*: *//p' "$details" | head -1 | cut -c1-40)
    [ -n "$model" ] || model="an unnamed iPad"
    [ -n "$os" ] || os="OS unknown"
    printf '%s, %s' "$model" "$os"
}

{
    echo "# Validation: $short"
    echo
    echo "- Commit: \`$sha\` (branch \`$branch\`)"
    echo "- Recorded: $(date -u '+%Y-%m-%d %H:%M:%SZ')"
    [ -z "$group" ] || echo "- Group: \`$group\`"
    if [ "$matrix_group" = 1 ]; then
        echo "- Simulator: $lane (\`SIMULATOR=$SIMULATOR\`)"
        echo "- Scope: deterministic simulator fixtures only; no physical device or live provider run"
    fi
    if [ -n "$dirty" ]; then
        echo "- **Working tree: dirty** - the results below are not this commit alone:"
        echo
        echo '```'
        printf '%s\n' "$dirty"
        echo '```'
    else
        echo "- Working tree: clean"
    fi
    echo "- Host: $(sw_vers -productName) $(sw_vers -productVersion) ($(uname -m))"
    echo "- Xcode: $(xcodebuild -version 2>/dev/null | head -1)"
    if [ "$device" = 1 ]; then
        # The model and the OS, never the device identifier: this file is meant to be
        # committed, and an identifier does not belong in a commit. See AGENTS.md.
        echo "- Device: $(device_description)"
    fi
    echo
    echo "## Results"
    echo
    echo "| Step | Result |"
    echo "| --- | --- |"
} > "$record"

# Anything a step printed goes through this before it reaches the record. The commands
# themselves can print the device they were given - `install.sh --build-only` prints the
# `devicectl` line it would have run, device identifier and all - and this file is meant
# to be committed. AGENTS.md is explicit that device identifiers stay out of commits.
scrub() {
    python3 -c '
import os, re, sys
text = sys.stdin.read()
for key in ("DEVICE", "DEVELOPMENT_TEAM", "SIGN_IDENTITY"):
    value = os.environ.get(key)
    if value:
        text = text.replace(value, "<redacted-" + key.lower() + ">")
text = re.sub(r"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}", "<device>", text)
text = re.sub(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}", "<identifier>", text)
sys.stdout.write(text)
'
}

# Each step is a command line and a name; the exit status decides the result, and the
# tail of the output is kept so a failure can be read without re-running it.
lifecycle_blocked=0
declare -a step_names=()
declare -a step_results=()
declare -a step_bodies=()

# Which group a step belongs to, by the command it runs (see --group above).
step_group() {
    case "$*" in
        *check_ui_policy.sh*) echo launcher ;;
        *test_appkit_content_view.sh*|*test_host_presentation_sim.sh*) echo simulator-presentation ;;
        *test_touch_*|*test_voice.sh*|*test_controller_input.sh*|*test_audio_sim.sh*|\
        *test_appkit_content_view.sh*|*test_host_presentation_sim.sh*|*test_background_pacing_sim.sh*|*test_enrollment_reference_sim.sh*|\
        *test_battery_saver.sh*) echo simulator ;;
        *test_translation_sim.sh*|*test_addon_hub_live.sh*) echo simulator-translation-addons ;;
        *tools/pilot.sh*|*device_matrix.sh*) echo device ;;
        *) echo mac ;;
    esac
}
# True when the step is to run: no group was asked for, or it is the step's group.
in_group() {
    local step
    step=$(step_group "$@")
    case "${group:-}:$step" in
        :*|simulator:simulator-presentation|simulator-full:simulator-presentation|simulator-full:simulator|simulator-full:simulator-translation-addons|simulator-full:launcher) return 0 ;;
    esac
    [ "$step" = "$group" ]
}

# A deterministic wrapper that reported incomplete work must never turn green just
# because it returned zero. Prefixes matter: "is not running" in fixture logs and
# "0 not run" in a completed summary are ordinary evidence, not a skipped case.
simulator_row_verdict() {
    local script=$1
    if [ "$matrix_group" = 1 ] || [ "$script" = wolkaraforever/tools/test_addon_hub_live.sh ]; then
        local skipped
        if skipped=$(grep -Ei '^[[:space:]]*((FIXTURE|LIVE)[[:space:]]+)?(NOT RUN([^[:alpha:]]|$)|SKIP(PED)?([[:space:]:-]|$))' "$log"); then
            printf '%s\n' "$skipped" >> "$log"
            echo 'validate: deterministic simulator step reported skipped work' >> "$log"
            return 1
        fi
    fi
    if [ "$script" = wolkaraforever/tools/test_addon_hub_live.sh ] &&
       ! grep -Eq '^ADDON HUB FIXTURE PASS: [1-9][0-9]* passed, 0 failed, 0 not run( |$)' "$log"; then
        echo 'validate: missing completed Add-on Hub fixture verdict' >> "$log"
        return 1
    fi
}

run_step() {
    local name=$1; shift
    [ -z "${group:-}" ] || in_group "$@" || return 0
    progress_event STEP START "$name" "tool=${1##*/}" || exit 2
    printf '\n== %s\n' "$name"
    : > "$log"
    local rc=0
    if [ "$lifecycle_blocked" = 1 ]; then
        step_names+=("$name")
        step_results+=("NOT RUN (simulator lifecycle blocked)")
        step_bodies+=("Not run: a prior lifecycle refusal or cleanup failure stopped this lane.")
        progress_event STEP END "$name" "NOT RUN lifecycle blocked" || exit 2
        return 1
    fi
    if [ -n "$clean_simulator" ]; then
        case "$1" in
            wolkaraforever/tools/check_ui_policy.sh)
                "$@" --clean-simulator "$clean_simulator" >> "$log" 2>&1 || rc=$?
                ;;
            wolkaraforever/tools/test_touch_contract_wiring.sh)
                "$@" >> "$log" 2>&1 || rc=$?
                ;;
            *)
                simulator_clean_row "$clean_simulator" "$@" >> "$log" 2>&1 || rc=$?
                ;;
        esac
        mkdir -p "${out%.md}-rows" || return 2
        scrub < "$log" > "${out%.md}-rows/${#step_results[@]}-${1##*/}.log" || return 2
    else
        "$@" >> "$log" 2>&1 || rc=$?
    fi
    if [ -n "$clean_simulator" ]; then
        case "$rc" in 2|3|125) lifecycle_blocked=1;; esac
    fi
    if [ "$rc" -eq 0 ] && ! simulator_row_verdict "$1"; then rc=1; fi
    step_names+=("$name")
    if [ $rc -eq 0 ]; then step_results+=("PASS"); else step_results+=("FAIL (exit $rc)"); fi
    step_bodies+=("$( { printf 'Command: %s\n' "$*"; tail -25 "$log"; } | scrub)")
    progress_event STEP END "$name" "${step_results[${#step_results[@]}-1]}" || exit 2
    printf '   %s\n' "${step_results[${#step_results[@]}-1]}"
    return $rc
}

# A platform suite, judged against the list of failures that are the platform's own.
#
#   run_platform_suite <name> <command...>
#
# The suite prints its failures in unittest's form, and the list at
# wolkaraforever/tools/known_platform_failures.txt says which of them are not the layer's doing.
# Everything else still fails the run.
known_failures=$(mktemp)
# A line is a test id, optionally commented out, then a dash and the reason. Commented
# entries count: this list is meant to be readable as a document, and the first version of
# it had the only real entry behind a `#`, so nothing matched and the platform's known
# failure read as ours.
sed -E 's/^[[:space:]]*#?[[:space:]]*//; s/[[:space:]]+(-|—).*$//' wolkaraforever/tools/known_platform_failures.txt \
    | grep -E '^[a-zA-Z_][a-zA-Z0-9_.]*$' | sort -u > "$known_failures"
run_platform_suite() {
    local name=$1; shift
    [ -z "${group:-}" ] || in_group "$@" || return 0
    progress_event STEP START "$name" "tool=${1##*/}" || exit 2
    printf '\n== %s\n' "$name"
    : > "$log"
    "$@" >> "$log" 2>&1
    local rc=$?
    local mine=0 theirs=0
    local line id
    while IFS= read -r line; do
        case "$line" in
        *"FAIL: "*|*"ERROR: "*)
            id=$(printf '%s' "$line" | sed -E 's/.*(FAIL|ERROR): [^(]*\(([^)]*)\).*/\2/')
            if [ -n "$id" ] && grep -qxF "$id" "$known_failures"; then
                theirs=$((theirs + 1))
            else
                mine=$((mine + 1))
                printf '  %s\n' "$line"
            fi
            ;;
        esac
    done < <(grep -E "^(FAIL|ERROR): " "$log")
    step_names+=("$name")
    if [ "$rc" -eq 0 ]; then
        step_results+=("PASS")
    elif [ "$rc" -eq 1 ] && [ "$mine" -eq 0 ] && [ "$theirs" -gt 0 ] &&
         grep -qx PLATFORM_EMULATION_COMPLETE "$log"; then
        # Only known platform failures: say so, name them, and do not hide them.
        step_results+=("PASS ($theirs known platform failure(s))")
    else
        step_results+=("FAIL (exit $rc, $mine failure(s) not known to be the platform's)")
    fi
    step_bodies+=("$( { printf 'Command: %s\n' "$*"; printf '%s\n' "known platform failures in this run: $theirs"; \
        [ "$theirs" -gt 0 ] && sed -E 's/^([[:space:]]*#?[[:space:]]*)/  \1/' wolkaraforever/tools/known_platform_failures.txt | grep -E "^  [a-zA-Z_]"; \
        [ "$mine" -gt 0 ] && echo "failures that are not on that list:" && grep -E "^(FAIL|ERROR): " "$log"; \
        tail -18 "$log"; } 2>/dev/null | scrub)")
    progress_event STEP END "$name" "${step_results[${#step_results[@]}-1]}" || exit 2
    printf '   %s\n' "${step_results[${#step_results[@]}-1]}"
    if [ "$rc" -eq 0 ] || { [ "$rc" -eq 1 ] && [ "$mine" -eq 0 ] && [ "$theirs" -gt 0 ] &&
         grep -qx PLATFORM_EMULATION_COMPLETE "$log"; }; then return 0; fi
    return 1
}

failures=0
run_step "layer gate (check_layers.sh)" wolkaraforever/tools/check_layers.sh || failures=$((failures+1))
if [ -n "$ui_review" ]; then
    run_step "immutable launcher UI policy and matrix baselines" wolkaraforever/tools/check_ui_policy.sh --review "$ui_review" || failures=$((failures+1))
else
    run_step "immutable launcher UI policy and matrix baselines" wolkaraforever/tools/check_ui_policy.sh || failures=$((failures+1))
fi
run_step "legacy simulator lease recovery refuses unsafe states" wolkaraforever/tools/tests/test_recover_simulator_lease.sh || failures=$((failures+1))
run_step "committed Tolkara pin provenance" wolkaraforever/tools/tests/test_tolkara_pin.sh || failures=$((failures+1))
run_step "pacing reset ownership and failure handling" wolkaraforever/tools/tests/test_background_pacing_reset.sh || failures=$((failures+1))
run_step "validation report and progress cleanup" wolkaraforever/tools/tests/test_clear_validation_reports.sh || failures=$((failures+1))
run_step "validation inventory and failure classification" wolkaraforever/tools/tests/test_validate.sh || failures=$((failures+1))
run_step "install does the right thing per execution mode" wolkaraforever/tools/tests/test_after_install.sh || failures=$((failures+1))
run_step "External-JIT diagnostics and termination classification" wolkaraforever/tools/test_external_jit_diagnostics.sh || failures=$((failures+1))
run_step "the External-JIT request follows the game's code size" wolkaraforever/tools/test_code_size.sh || failures=$((failures+1))
run_step "code identity delegates the original bundle to the system" wolkaraforever/tools/test_code_identity.sh || failures=$((failures+1))
run_step "allocator forwarding never inspects application heap bytes" wolkaraforever/tools/test_operator_new_privacy.sh || failures=$((failures+1))
run_step "large blocks live in a file and behave as the system's" wolkaraforever/tools/test_large_blocks.sh || failures=$((failures+1))
run_step "the game's file locks are let go in the background" wolkaraforever/tools/test_background_locks.sh || failures=$((failures+1))
run_step "pilot.sh fails closed and keeps its own session" wolkaraforever/tools/tests/test_pilot.sh || failures=$((failures+1))
run_step "input, voice and config rules (simulator fixture)" wolkaraforever/tools/test_voice.sh || failures=$((failures+1))
run_step "bounded controller command path (simulator fixture)" wolkaraforever/tools/test_controller_input.sh || failures=$((failures+1))
# The app language is a product setting, not a build detail: it has its own suite,
# and nothing was running it. A missing or one-sided table is caught by the layer
# gate, but resolution, fallback and formatting were only ever run by hand.
run_step "app language resolution, tables and formatting" wolkaraforever/tools/test_localization.sh || failures=$((failures+1))
run_step "the previous game session's log is kept" wolkaraforever/tools/test_guest_log_rotation.sh || failures=$((failures+1))
run_step "the closing page ends the process without the game's exit-time teardown" wolkaraforever/tools/test_process_end.sh || failures=$((failures+1))
run_step "Steam is disabled across the product shell, project and packaging" wolkaraforever/tools/test_steam_disabled.sh || failures=$((failures+1))
# The two touch fixtures are ours and nothing ran them: not this script, and not either
# platform suite. That is how a fixture asserting whole-field replacement sat failing for a
# day while every recorded run said PASS - the assertions were about behaviour the adapter
# had stopped having, and no step asked. They are bounded (a watchdog in self-test mode),
# so they belong here.
run_step "on-screen controls and the game text field (simulator fixture)" wolkaraforever/tools/test_touch_controls_ui.sh --self-test || failures=$((failures+1))
run_step "the on-screen gamepad (simulator fixture)" wolkaraforever/tools/test_touch_gamepad_ui.sh --self-test || failures=$((failures+1))
run_step "on-screen gamepad input (simulator fixture)" wolkaraforever/tools/test_touch_gamepad_ui.sh --self-test-input || failures=$((failures+1))
run_step "TouchPlay's contract is loaded at game start (wiring)" wolkaraforever/tools/test_touch_contract_wiring.sh || failures=$((failures+1))
run_step "iPad touch's crash fallback is wired at every exit (wiring)" wolkaraforever/tools/test_crash_guard_wiring.sh || failures=$((failures+1))
# The game's sound with and without iOS's HAL (patch 0065): the game's HAL calls and a test tone through both audio
# adapters, with the switch on (0 calls reach iOS's HAL) and off (the old path).
run_step "the game's sound without iOS's HAL (patch 0065, simulator)" wolkaraforever/tools/test_audio_sim.sh || failures=$((failures+1))
# And these two were run by nothing either, for the same kind of reason: they were only ever
# reached through the loop at the end of test_emulation.sh, and that loop never ran, because
# the platform's suite exits 1 on its one known failure and `set -e` stopped the script
# there. One of them is the only test of a patch we carry. Every suite the layer owns now
# has a row of its own, so coverage does not depend on a wrapper's loop being reached.
run_step "local service retry (patch 0006)" wolkaraforever/tools/test_local_service_retry.sh || failures=$((failures+1))
# The developer-service handoff: peer verification, the managed transport, the
# capability check and the preparation service's one permitted attach. Its probes
# existed and nothing ran them, so these rows are new coverage, not new behaviour.
run_step "developer-service handoff (synthetic peer)" wolkaraforever/tools/test_authorization_handoff.sh || failures=$((failures+1))
run_step "the add-on index answers as the system does" wolkaraforever/tools/test_addon_index.sh || failures=$((failures+1))
run_step "a shorter name for a deep game folder" wolkaraforever/tools/test_short_game_path.sh || failures=$((failures+1))
run_step "network health policy and lifecycle" wolkaraforever/tools/test_network_health.sh || failures=$((failures+1))
run_step "history-preserving Tolkara importer" wolkaraforever/tools/tests/test_update_tolkara.sh || failures=$((failures+1))
run_step "CurseForge response and request contracts" wolkaraforever/tools/test_curseforge.sh || failures=$((failures+1))
run_step "real ZIP extraction (Swift and pinned ZIPFoundation)" wolkaraforever/tools/test_addon_archive.sh || failures=$((failures+1))
run_step "add-on install queue (two downloads, one install, stop and retry)" wolkaraforever/tools/test_addon_install_queue.sh || failures=$((failures+1))
run_step "the app icon's assets and catalog" wolkaraforever/tools/test_icon_assets.sh || failures=$((failures+1))
run_step "game file verification and repair (CASC)" wolkaraforever/tools/test_wow_launcher.sh || failures=$((failures+1))
# Backup, restore, the CVar rules and the gamepad setting are the operations a user
# cannot redo if they go wrong, and this suite was only ever run by hand.
run_step "config, gamepad and UI backup/restore" wolkaraforever/tools/test_forever_ui.sh || failures=$((failures+1))
# The unit suites under tools/tests/ and the two Mac-side add-on suites had no row here,
# and nothing else ran them either: a suite nobody runs is a file, not coverage. Each one
# puts a stub in front of the device, so they are cheap enough to belong in every run.
run_step "device discovery and local.env parsing" wolkaraforever/tools/tests/test_device_variables.sh || failures=$((failures+1))
run_step "the Mac prerequisites report" wolkaraforever/tools/tests/test_install_prerequisites.sh || failures=$((failures+1))
run_step "preflight explains what is missing" wolkaraforever/tools/tests/test_preflight.sh || failures=$((failures+1))
run_step "a game copy refuses an unsafe push" wolkaraforever/tools/tests/test_push_game.sh || failures=$((failures+1))
run_step "a running app is recognised, not assumed" wolkaraforever/tools/tests/test_running_app.sh || failures=$((failures+1))
run_step "the test-app dispatcher stays on the test app" wolkaraforever/tools/tests/test_test_install.sh || failures=$((failures+1))
run_step "an .ipa is refused unless it is the External-JIT one" wolkaraforever/tools/tests/test_verify_ipa.sh || failures=$((failures+1))
run_step "a silent device cannot hang a devicectl call" wolkaraforever/tools/tests/test_xcrun_device_timeout.sh || failures=$((failures+1))
run_step "the simulator suites' fixture helpers (launch, time limits, reuse)" wolkaraforever/tools/tests/test_fixtures.sh || failures=$((failures+1))
run_step "External-JIT log classification" wolkaraforever/tools/tests/test_classify_external_jit.sh || failures=$((failures+1))
run_step "the bundled add-on is what its reviewed sources produce" wolkaraforever/tools/test_addon_package.sh || failures=$((failures+1))
run_step "the mobile add-on's Lua, saves and game API" wolkaraforever/tools/test_mobile_addon.sh || failures=$((failures+1))
if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
    run_step "the signed app builds for the device" wolkaraforever/tools/install.sh --build-only || failures=$((failures+1))
elif [ -z "$group" ] || [ "$group" = mac ]; then
    step_names+=("signed device app build")
    step_results+=("NOT RUN (DEVELOPMENT_TEAM unset)")
    step_bodies+=("Not run: local.env has no DEVELOPMENT_TEAM. This source/simulator validation does not claim a signed device build.")
fi
if [ "$full" = 1 ]; then
    # The platform's suites, with its known failures told apart from ours. A failure the
    # layer causes must fail the run; a failure that reproduces in a pristine checkout of
    # the platform must not, and must still be printed every time so it stays visible.
    # Layer suites already have explicit rows; the wrapper would run them again and
    # could misclassify a layer failure alongside the known platform failure.
    # The suite runs from the prepared tree, which an earlier row has usually made; on its own
    # (--group mac, before any suite has prepared) nothing may have, so it prepares first,
    # reusing an unchanged tree.
    run_platform_suite "platform emulation suite" \
        bash -c 'WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh && bash build/platform/tools/test_emulation.sh' \
        || failures=$((failures+1))
    # Translation is deterministic; it must pass outright, not get the Mac
    # platform-emulation allowance for known, unrelated native failures.
    run_step "translation adapters (simulator)" wolkaraforever/tools/test_translation_sim.sh || failures=$((failures+1))
    # The simulator suites that had no row. `test_launcher_matrix.sh --check` is deliberately
    # not listed: it runs test_wow_launcher_ui.sh on both matrix devices, which the
    # `check_ui_policy.sh` row above already does, and a second identical lane only doubles
    # the run. `test_emulation.sh` is the "run everything" wrapper and would re-run every row.
    run_step "the add-on hub user flows (simulator fixture)" wolkaraforever/tools/test_addon_hub_live.sh || failures=$((failures+1))
    run_step "Battery Saver pacing, idle and wake (simulator fixture)" wolkaraforever/tools/test_battery_saver.sh || failures=$((failures+1))
    run_step "content sizing and activation order (simulator)" wolkaraforever/tools/test_appkit_content_view.sh || failures=$((failures+1))
    run_step "shipping startup and closing windows (simulator)" wolkaraforever/tools/test_host_presentation_sim.sh || failures=$((failures+1))
    run_step "inactive Metal submission (simulator)" wolkaraforever/tools/test_background_pacing_sim.sh || failures=$((failures+1))
    run_step "the enrolment reference in the Keychain (simulator)" wolkaraforever/tools/test_enrollment_reference_sim.sh || failures=$((failures+1))
else
    step_names+=("platform emulation suite (--full)")
    step_results+=("NOT RUN")
    step_bodies+=("Not run: the sanitizer suite takes minutes. Pass --full to include it.")
    step_names+=("translation adapters (--full)")
    step_results+=("NOT RUN")
    step_bodies+=("Not run. Pass --full to include it.")
fi
if [ "$device" = 1 ]; then
    # A failed install means anything read afterwards is from a *different* build. The
    # first version ran the log step anyway and recorded a stale log as PASS, which is
    # worse than recording nothing: it is evidence for a commit that never ran.
    if run_step "install and launch on the iPad" wolkaraforever/tools/pilot.sh cycle; then
        run_step "the app's own log, from the launch above" wolkaraforever/tools/pilot.sh log 40 || failures=$((failures+1))
        # The parts of the device matrix a Mac can drive by itself. What needs a person is
        # listed inside the step's own output rather than left unsaid.
        run_step "the device matrix, so far as a script can go" wolkaraforever/tools/device_matrix.sh || failures=$((failures+1))
    else
        failures=$((failures+1))
        step_names+=("the app's own log, from the launch above")
        step_results+=("NOT RUN")
        step_bodies+=("Not run: the install or launch above failed, so a log read now would be written by an older build. Nothing here is evidence about this commit.")
    fi
elif [ -z "$group" ]; then
    step_names+=("device run (--device)")
    step_results+=("NOT RUN")
    step_bodies+=("Not run: pass --device with an iPad connected.")
fi

{
    for index in "${!step_names[@]}"; do
        printf '| %s | %s |\n' "${step_names[$index]}" "${step_results[$index]}"
    done
    echo
    echo "## What each step printed"
    for index in "${!step_names[@]}"; do
        echo
        echo "### ${step_names[$index]} - ${step_results[$index]}"
        echo
        echo '```'
        printf '%s\n' "${step_bodies[$index]}"
        echo '```'
    done
    echo
    echo "## Read this as"
    echo
    if [ "$failures" -eq 0 ]; then
        echo "Every step that ran passed, on the commit named above."
    else
        echo "**$failures step(s) failed.** The failures are above, with what they printed."
    fi
    echo
    echo "A step marked NOT RUN is not evidence. Anything the audit asked for that is not"
    echo "listed as PASS here has not been shown for this commit."
} >> "$record"

mv "$record" "$out" || exit 2
progress_event RUN END "failures=$failures" || exit 2
completed=1
echo
echo "validation: $out"
[ "$failures" -eq 0 ] || exit 1
