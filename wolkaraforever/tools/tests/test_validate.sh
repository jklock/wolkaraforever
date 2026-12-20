#!/bin/bash
# Test the actual classifier with completed, incomplete and mixed failure logs.
set -euo pipefail
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
log=$work/log
known_failures=$work/known
printf '%s\n' tests.known.Case.test_expected > "$known_failures"
scrub() { cat; }
declare -a step_names=() step_results=() step_bodies=()
eval "$(sed -n '/^progress_event() {/,/^}/p' wolkaraforever/tools/validate.sh)"
eval "$(sed -n '/^run_platform_suite() {/,/^}/p' wolkaraforever/tools/validate.sh)"
fixture() { printf '%s\n' "$1"; return "$2"; }
check() {
    local expected=$1 status=$2 output=$3 got=0
    run_platform_suite fixture fixture "$output" "$status" > "$work/output" || got=1
    if [ "$got" != "$expected" ]; then cat "$work/output"; echo 'FAIL validation classification'; exit 1; fi
}
known='FAIL: test_expected (tests.known.Case.test_expected)'
check 0 0 'all passed'
check 0 1 "$known
PLATFORM_EMULATION_COMPLETE"
check 1 1 "$known"
check 1 134 "$known
PLATFORM_EMULATION_COMPLETE"
check 1 1 "$known
FAIL: test_other (tests.other.Case.test_other)
PLATFORM_EMULATION_COMPLETE"
check 1 1 'unknown failure without unittest output'
echo 'VALIDATION CLASSIFIER PASS: 6 checks'

# Run the actual dispatcher in a scratch checkout whose commands are all stubs.
# This tests both execution and the recorded inventory without invoking Xcode or
# a simulator (if an unexpected project command is selected, it fails to exist).
matrix="$work/matrix"
mkdir -p "$matrix/wolkaraforever/tools" "$matrix/bin" "$matrix/tmp"
tools="$matrix/wolkaraforever/tools"
cp wolkaraforever/tools/{validate,simulators,fixtures}.sh "$tools/"
: > "$tools/env.sh"
: > "$tools/known_platform_failures.txt"
cat > "$matrix/bin/git" <<'STUB'
#!/bin/bash
case "$1:$2" in
    status:--porcelain) ;;
    rev-parse:--abbrev-ref) echo fixture ;;
    rev-parse:--short) echo 0123456 ;;
    rev-parse:HEAD) echo 0123456789abcdef0123456789abcdef01234567 ;;
    *) exit 42 ;;
esac
STUB
cat > "$matrix/bin/sw_vers" <<'STUB'
#!/bin/bash
echo fixture
STUB
cat > "$matrix/bin/xcodebuild" <<'STUB'
#!/bin/bash
echo Xcode fixture
STUB
cat > "$matrix/bin/xcrun" <<'STUB'
#!/bin/bash
case "$*" in
    'simctl list devices'*)
        if [ -f "$LIFECYCLE.shutdown" ]; then STATE=$(cat "$LIFECYCLE.shutdown"); fi
        printf '{"devices":{"iOS-27-2":[{"udid":"%s","name":"iPhone Duo","state":"%s"},{"udid":"%s","name":"iPad Pro 13-inch (M5) (16GB)","state":"%s"}]}}\n' "$PHONE" "$STATE" "$IPAD" "$STATE" ;;
    *)
        [ "$1" = simctl ] && { [ "$3" = "$PHONE" ] || [ "$3" = "$IPAD" ]; } || exit 42
        case "$2" in
            erase|boot|bootstatus)
                printf '%s\n' "$2" >> "$LIFECYCLE"
                if [ "$2" = boot ]; then printf 'Booted\n' > "$LIFECYCLE.shutdown"; fi
                [ "${STARTUP_FAILURE:-}" != "$2" ] || exit 23
                ;;
            shutdown)
                printf '%s\n' "$2" >> "$LIFECYCLE"
                printf '%s\n' "${SHUTDOWN_STATE:-Shutdown}" > "$LIFECYCLE.shutdown"
                exit "${SHUTDOWN_EXIT:-0}"
                ;;
            *) exit 42 ;;
        esac
        ;;
esac
STUB
cat > "$matrix/bin/mktemp" <<'STUB'
#!/bin/bash
if [[ " $* " == *" pilot-validation "* ]]; then
    printf 'unexpected pilot allocation\n' >> "$CALLS"
    exit 42
fi
exec "$REAL_MKTEMP" "$@"
STUB
real_mktemp=$(command -v mktemp)
export REAL_MKTEMP="$real_mktemp"
chmod +x "$matrix/bin/"*
cat > "$matrix/step" <<'STUB'
#!/bin/bash
step=${0##*/}
printf '%s|%s|%s|%s\n' "$step" "$*" "$SIMULATOR" "$UI_POLICY_SIMULATORS" >> "$CALLS"
if [ "$step" = check_ui_policy.sh ] && [ "${1:-}" = --clean-simulator ]; then
    printf 'ui-clean=%s\n' "${2:?missing clean UUID}" >> "$LIFECYCLE"
fi
case "$step:${SCENARIO:-}" in
    test_voice.sh:skip)
        echo 'step: fixture is not running'
        echo '  SKIP: intentionally incomplete voice assertion'
        ;;
    test_translation_sim.sh:skip-translation)
        echo 'NOT RUN: missing a required adapter assertion'
        ;;
    test_addon_hub_live.sh:provider)
        echo 'ADDON HUB LIVE PASS: 12 passed, 0 failed, 0 not run (provider)'
        ;;
    test_addon_hub_live.sh:partial)
        echo 'FIXTURE NOT RUN: browser downloads'
        echo 'ADDON HUB FIXTURE PASS: 11 passed, 0 failed, 0 not run (contradictory)'
        ;;
    test_addon_hub_live.sh:*)
        echo 'ADDON HUB FIXTURE PASS: 12 passed, 0 failed, 0 not run (deterministic)'
        ;;
    *) echo 'step: fixture is not running'; echo 'PASS' ;;
esac
STUB

expected=(
  'check_ui_policy.sh|'
  'test_voice.sh|'
  'test_controller_input.sh|'
  'test_touch_controls_ui.sh|--self-test'
  'test_touch_gamepad_ui.sh|--self-test'
  'test_touch_gamepad_ui.sh|--self-test-input'
  'test_touch_contract_wiring.sh|'
  'test_audio_sim.sh|'
  'test_translation_sim.sh|'
  'test_addon_hub_live.sh|'
  'test_battery_saver.sh|'
  'test_appkit_content_view.sh|'
  'test_host_presentation_sim.sh|'
  'test_background_pacing_sim.sh|'
  'test_enrollment_reference_sim.sh|'
)
for row in "${expected[@]}"; do
    cp "$matrix/step" "$tools/${row%%|*}"
    chmod +x "$tools/${row%%|*}"
done

matrix_cases=0
gate() {
    matrix_cases=$((matrix_cases + 1))
    local run_lane=$1 scenario=$2 expected_rc=$3 actual=0
    shift 3
    : > "$matrix/calls"
    : > "$matrix/lifecycle"
    rm -f "$matrix/lifecycle.shutdown"
    env PATH="$matrix/bin:$PATH" SIMULATOR="$run_lane" UI_POLICY_SIMULATORS='not the lane' \
        CALLS="$matrix/calls" SCENARIO="$scenario" REAL_MKTEMP="$real_mktemp" \
        PILOT_SESSION="${provided_pilot_session:-}" LIFECYCLE="$matrix/lifecycle" \
        PHONE=00000000-0000-0000-0000-000000000001 IPAD=00000000-0000-0000-0000-000000000002 \
        STATE="${slot_state:-Shutdown}" TMPDIR="$matrix/tmp" \
        "$tools/validate.sh" --group "${validation_group:-simulator-full}" --out "$matrix/report.md" "$@" \
        > "$matrix/stdout" 2>&1 || actual=$?
    if [ "$actual" != "$expected_rc" ]; then
        cat "$matrix/stdout"
        echo "FAIL simulator-full: $scenario exit $actual, expected $expected_rc"
        exit 1
    fi
}
for lane in iphone ipad; do
    gate "$lane" all-pass 0
    : > "$matrix/expected"
    for row in "${expected[@]}"; do printf '%s|%s|%s\n' "$row" "$lane" "$lane" >> "$matrix/expected"; done
    diff -u "$matrix/expected" "$matrix/calls"
    [ "$(grep -c '^| .* | PASS |$' "$matrix/report.md")" = "${#expected[@]}" ]
    grep -Fq "SIMULATOR=$lane" "$matrix/report.md"
done

gate iphone skip 1
grep -Fq 'deterministic simulator step reported skipped work' "$matrix/report.md"
gate ipad skip-translation 1
grep -Fq '| translation adapters (simulator) | FAIL (exit 1) |' "$matrix/report.md"
gate iphone provider 1
grep -Fq 'missing completed Add-on Hub fixture verdict' "$matrix/report.md"
gate ipad partial 1
grep -Fq 'FIXTURE NOT RUN: browser downloads' "$matrix/report.md"
gate iphone refuse-device 2 --device
[ ! -s "$matrix/calls" ]
gate '' refuse-missing-lane 2
[ ! -s "$matrix/calls" ]
gate off-matrix refuse-off-matrix 2
[ ! -s "$matrix/calls" ]
provided_pilot_session="$matrix/caller pilot session"
mkdir -p "$provided_pilot_session"
printf '%s\n' 'owned by the caller' > "$provided_pilot_session/sentinel"
gate "$lane" inherited-pilot 0
grep -Fxq 'owned by the caller' "$provided_pilot_session/sentinel"
gate iphone skip 1
grep -Fxq 'owned by the caller' "$provided_pilot_session/sentinel"
unset provided_pilot_session
phone=00000000-0000-0000-0000-000000000001
ipad=00000000-0000-0000-0000-000000000002
gate iphone clean 0 --clean-simulator "$phone"
printf 'ui-clean=%s\n' "$phone" > "$matrix/expected-life"
for row in "${expected[@]}"; do
    case "$row" in check_ui_policy.sh\|*|test_touch_contract_wiring.sh\|*) ;; *)
        printf '%s\n' erase boot bootstatus shutdown >> "$matrix/expected-life";;
    esac
done
diff -u "$matrix/expected-life" "$matrix/lifecycle"
[ "$(find "$matrix/report-rows" -type f | wc -l | tr -d ' ')" = "${#expected[@]}" ]
! grep -R -q "$phone" "$matrix/report-rows"
gate iphone wrong-uuid 2 --clean-simulator "$ipad"
[ ! -s "$matrix/calls" ] && [ ! -s "$matrix/lifecycle" ]
gate iphone alias 2 --clean-simulator iphone
validation_group=simulator-presentation
gate iphone presentation-clean 0 --clean-simulator "$phone"
printf 'test_appkit_content_view.sh||%s|iphone\ntest_host_presentation_sim.sh||%s|iphone\n' "$phone" "$phone" > "$matrix/expected"
diff -u "$matrix/expected" "$matrix/calls"
printf '%s\n' erase boot bootstatus shutdown erase boot bootstatus shutdown > "$matrix/expected-life"
diff -u "$matrix/expected-life" "$matrix/lifecycle"
gate iphone presentation-wrong-slot 2 --clean-simulator "$ipad"
[ ! -s "$matrix/calls" ] && [ ! -s "$matrix/lifecycle" ]
gate off-matrix presentation-off-matrix 2
[ ! -s "$matrix/calls" ]
gate iphone presentation-device 2 --device
[ ! -s "$matrix/calls" ]
validation_group=simulator-translation-addons
gate ipad addons-clean 0 --clean-simulator "$ipad"
printf 'test_translation_sim.sh||%s|ipad\ntest_addon_hub_live.sh||%s|ipad\n' "$ipad" "$ipad" > "$matrix/expected"
diff -u "$matrix/expected" "$matrix/calls"
diff -u "$matrix/expected-life" "$matrix/lifecycle"
gate ipad addons-wrong-slot 2 --clean-simulator "$phone"
[ ! -s "$matrix/calls" ] && [ ! -s "$matrix/lifecycle" ]
unset validation_group
[ ! -s "$matrix/calls" ] && [ ! -s "$matrix/lifecycle" ]
slot_state=Booted gate iphone booted 1 --clean-simulator "$phone"
! grep -q '^erase' "$matrix/lifecycle"
grep -q 'NOT RUN (simulator lifecycle blocked)' "$matrix/report.md"
[ "$(wc -l < "$matrix/calls" | tr -d ' ')" = 1 ]
grep -q '^check_ui_policy.sh|' "$matrix/calls"
rm "$tools/test_audio_sim.sh"
gate iphone missing-fixture 1
grep -Fq '| the game' "$matrix/report.md"
grep -Fq 'FAIL (exit 127)' "$matrix/report.md"
echo "VALIDATION SIMULATOR MATRIX PASS: $matrix_cases cases (host stubs, no simulator or hardware)"

# Direct consumers must also shut down a slot they booted. On Bash 3.2 the
# function-local scope may be gone by the time its subshell EXIT trap runs.
run_clean_helper() {
    env PATH="$matrix/bin:$PATH" PHONE="$phone" IPAD="$ipad" STATE=Shutdown TMPDIR="$matrix/tmp" \
        LIFECYCLE="$matrix/lifecycle" /bin/bash -ec '
            . "$1"
            simulator_clean_row "$2" /bin/bash -c "exit $3"
        ' clean-fixture "$tools/simulators.sh" "$phone" "$1"
}
for fixture_rc in 0 17; do
    rm -f "$matrix/lifecycle.shutdown"
    : > "$matrix/lifecycle"
    actual_rc=0
    run_clean_helper "$fixture_rc" > "$matrix/standalone" 2>&1 || actual_rc=$?
    if [ "$actual_rc" -ne "$fixture_rc" ]; then cat "$matrix/standalone"; exit 1; fi
    printf 'erase\nboot\nbootstatus\nshutdown\n' > "$matrix/expected-life"
    diff -u "$matrix/expected-life" "$matrix/lifecycle"
    test ! -e "$matrix/tmp/wolkaraforever-clean-$phone.lock"
    ! grep -q 'integer expression expected' "$matrix/standalone"
done
echo 'VALIDATION STANDALONE CLEAN ROW PASS: cleanup on success and fixture failure (host stubs)'

# Exercise the real UI policy as well: the two child suites must boot separately.
cp wolkaraforever/tools/check_ui_policy.sh "$tools/"
for tool in record_ui_baselines.sh test_wow_launcher_ui.sh test_touch_gamepad_ui.sh; do
    cat > "$tools/$tool" <<'STUB'
#!/bin/bash
printf '%s:%s:%s\n' "${0##*/}" "$SIMULATOR" "$UI_BASELINE_MODE" >> "$LIFECYCLE"
STUB
    chmod +x "$tools/$tool"
done
touch "$tools/compare_ui_baselines.swift"
mkdir -p "$matrix/wolkaraforever/WoW/tests/ui-baselines/launcher/"{iphone-duo,ipad-pro-13-m5} \
    "$matrix/wolkaraforever/Touch/tests/ui-baselines/gamepad/"{iphone-duo,ipad-pro-13-m5} \
    "$matrix/wolkaraforever/Shell"
printf '%s\n' 'WKPopupMaximumScreenFraction = 0.85' > "$matrix/wolkaraforever/Shell/WolkaraForeverTheme.m"
: > "$matrix/lifecycle"
env PATH="$matrix/bin:$PATH" PHONE="$phone" IPAD="$ipad" STATE=Shutdown TMPDIR="$matrix/tmp" \
    LIFECYCLE="$matrix/lifecycle" "$tools/check_ui_policy.sh" --clean-simulator "$phone"
{
    for tool in test_wow_launcher_ui.sh test_touch_gamepad_ui.sh; do
        printf 'erase\nboot\nbootstatus\n%s:%s:check\nshutdown\n' "$tool" "$phone"
    done
} > "$matrix/expected-life"
diff -u "$matrix/expected-life" "$matrix/lifecycle"
# A leftover environment variable is not an opt-in to either reset.
: > "$matrix/lifecycle"
env PATH="$matrix/bin:$PATH" PHONE="$phone" IPAD="$ipad" STATE=Shutdown TMPDIR="$matrix/tmp" \
    LIFECYCLE="$matrix/lifecycle" WOLKARA_UI_CLEAN_UUID="$phone" UI_POLICY_SIMULATORS=iphone \
    "$tools/check_ui_policy.sh"
printf '%s\n' 'test_wow_launcher_ui.sh:iphone:check' 'test_touch_gamepad_ui.sh:iphone:check' > "$matrix/expected-life"
diff -u "$matrix/expected-life" "$matrix/lifecycle"
echo 'VALIDATION UI POLICY CLEAN ROWS PASS: explicit resets only, same pinned target, baselines unchanged'

# A shutdown command returning zero is insufficient: verify the observed state.
for shutdown_case in false-success command-failure; do
    rm -f "$matrix/lifecycle.shutdown"
    : > "$matrix/lifecycle"
    actual_rc=0
    if [ "$shutdown_case" = false-success ]; then
        SHUTDOWN_STATE=Booted run_clean_helper 0 > "$matrix/standalone" 2>&1 || actual_rc=$?
    else
        SHUTDOWN_EXIT=7 run_clean_helper 17 > "$matrix/standalone" 2>&1 || actual_rc=$?
    fi
    [ "$actual_rc" = 125 ]
    test -f "$matrix/tmp/wolkaraforever-clean-$phone.lock/owner"
    grep -q 'lifecycle lease retained' "$matrix/standalone"
    # This is a temporary stub lease owned by this test, never a live device lease.
    rm -r "$matrix/tmp/wolkaraforever-clean-$phone.lock"
done
rm -f "$matrix/lifecycle.shutdown"
# Timeout leaves possibly running fixture work for the owner, never shutdown/retry.
: > "$matrix/lifecycle"
actual_rc=0
run_clean_helper 124 > "$matrix/standalone" 2>&1 || actual_rc=$?
[ "$actual_rc" = 125 ]
! grep -q '^shutdown$' "$matrix/lifecycle"
test -f "$matrix/tmp/wolkaraforever-clean-$phone.lock/owner"
rm -r "$matrix/tmp/wolkaraforever-clean-$phone.lock"
# The fixture signals only its own clean-row parent in this stub process tree.
rm -f "$matrix/lifecycle.shutdown"
cat > "$matrix/signal-fixture.sh" <<'SIGNAL'
kill -TERM "$PPID"
SIGNAL
: > "$matrix/lifecycle"
actual_rc=0
env PATH="$matrix/bin:$PATH" PHONE="$phone" IPAD="$ipad" STATE=Shutdown TMPDIR="$matrix/tmp" \
    LIFECYCLE="$matrix/lifecycle" /bin/bash -ec '
        . "$1"
        simulator_clean_row "$2" /bin/bash "$3"
    ' clean-fixture "$tools/simulators.sh" "$phone" "$matrix/signal-fixture.sh" > "$matrix/signal" 2>&1 || actual_rc=$?
[ "$actual_rc" = 143 ]
grep -q 'verified Shutdown' "$matrix/signal"
test ! -e "$matrix/tmp/wolkaraforever-clean-$phone.lock"
# Existing leases are never taken over.
mkdir "$matrix/tmp/wolkaraforever-clean-$phone.lock"
actual_rc=0
run_clean_helper 0 > "$matrix/standalone" 2>&1 || actual_rc=$?
[ "$actual_rc" = 3 ]
rmdir "$matrix/tmp/wolkaraforever-clean-$phone.lock"
echo 'VALIDATION SHUTDOWN VERIFICATION PASS: false success, command failure, retained lease, refusal'

mkdir -p logs/validation
case_dir=$(mktemp -d logs/validation/test-progress.XXXXXX)
trap 'rm -rf "$work" "$case_dir"' EXIT
report="$case_dir/qa.md"
progress_path="$report.progress"
progress_event RUN START sha=fixture
group="" clean_simulator="" lifecycle_blocked=0
eval "$(sed -n '/^simulator_row_verdict() {/,/^}/p' wolkaraforever/tools/validate.sh)"
eval "$(sed -n '/^run_step() {/,/^}/p' wolkaraforever/tools/validate.sh)"
run_step 'ordinary fixture' fixture 'unpublished subprocess output' 7 > "$work/output" && exit 1
grep -q 'STEP END ordinary fixture FAIL (exit 7)' "$progress_path"
! grep -q 'unpublished subprocess output' "$progress_path"
check 0 0 'synthetic fixture output'
! grep -q 'synthetic fixture output' "$progress_path"
validator=wolkaraforever/tools/validate.sh
"$validator" --status "$report" > "$work/state"
grep -q 'does not establish whether' "$work/state"
progress_event RUN INTERRUPTED exit=143
"$validator" --status "$report" > "$work/state"
grep -q 'No final verdict' "$work/state"
progress_event RUN END failures=0
"$validator" --status "$report" > "$work/state"
grep -q 'Final report: missing' "$work/state"
: > "$report"
"$validator" --status "$report" > "$work/state"
grep -q 'Final report: present' "$work/state"
if "$validator" --status "$work/outside.md" > "$work/state" 2>&1; then
    echo 'FAIL status accepted a path outside local evidence'; exit 1
fi
echo 'VALIDATION PROGRESS PASS: no subprocess output, incomplete status, terminal status, path guard'

# Startup failure is a lifecycle failure, not an ordinary fixture assertion failure.
for startup_stage in erase boot bootstatus; do
    rm -f "$matrix/lifecycle.shutdown"
    : > "$matrix/lifecycle"
    actual_rc=0
    STARTUP_FAILURE="$startup_stage" run_clean_helper 0 > "$matrix/startup" 2>&1 || actual_rc=$?
    if [ "$actual_rc" != 125 ]; then
        echo "FAIL clean startup $startup_stage: got $actual_rc, expected lifecycle failure 125"
        exit 1
    fi
    if [ "$startup_stage" = bootstatus ]; then
        grep -q 'verified Shutdown' "$matrix/startup"
        test ! -e "$matrix/tmp/wolkaraforever-clean-$phone.lock"
    else
        test -f "$matrix/tmp/wolkaraforever-clean-$phone.lock/owner"
        ! grep -q '^shutdown$' "$matrix/lifecycle"
        rm -r "$matrix/tmp/wolkaraforever-clean-$phone.lock"
    fi
done
echo 'VALIDATION STARTUP FAILURE PASS: erase, partial boot, bootstatus, no unsafe retry'

rm -f "$matrix/lifecycle.shutdown"
cat > "$matrix/bin/xcrun" <<'STALLED'
#!/bin/bash
case "$*" in
    'simctl list devices'*) sleep 4 ;;
    *) echo 'unexpected simulator mutation' >> "$LIFECYCLE"; exit 42 ;;
esac
STALLED
mkdir -p "$matrix/logs/validation"
: > "$matrix/lifecycle"
actual_rc=0
started=$SECONDS
env PATH="$matrix/bin:$PATH" SIMULATOR=iphone FIXTURE_STEP_LIMIT=1 \
    CALLS="$matrix/calls" REAL_MKTEMP="$real_mktemp" LIFECYCLE="$matrix/lifecycle" \
    "$tools/validate.sh" --group simulator-full --clean-simulator "$phone" \
    --progress --out "$matrix/logs/validation/discovery.md" > "$matrix/stalled" 2>&1 || actual_rc=$?
[ "$actual_rc" = 124 ]
[ $((SECONDS-started)) -lt 4 ]
[ ! -s "$matrix/lifecycle" ]
grep -q 'PREFLIGHT START simulator-resolution' "$matrix/logs/validation/discovery.md.progress"
grep -q 'RUN INTERRUPTED exit=124' "$matrix/logs/validation/discovery.md.progress"
[ ! -e "$matrix/logs/validation/discovery.md" ]
grep -q "time limit: 'resolve matrix simulator'" "$matrix/stalled"
sleep 4
# Even after the delayed command returns, the validator cannot resume into mutation.
[ ! -s "$matrix/lifecycle" ]
echo 'VALIDATION DISCOVERY DEADLINE PASS: early timeline, bounded exit, no delayed erase or boot'
