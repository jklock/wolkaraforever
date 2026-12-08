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
mkdir -p "$matrix/wolkaraforever/tools" "$matrix/bin"
tools="$matrix/wolkaraforever/tools"
cp wolkaraforever/tools/validate.sh "$tools/"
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
printf 'unexpected xcrun\n' >> "$CALLS"
exit 42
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
chmod +x "$matrix/bin/"*
cat > "$matrix/step" <<'STUB'
#!/bin/bash
step=${0##*/}
printf '%s|%s|%s|%s\n' "$step" "$*" "$SIMULATOR" "$UI_POLICY_SIMULATORS" >> "$CALLS"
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
  'test_background_pacing_sim.sh|'
  'test_enrollment_reference_sim.sh|'
)
for row in "${expected[@]}"; do
    cp "$matrix/step" "$tools/${row%%|*}"
    chmod +x "$tools/${row%%|*}"
done

gate() {
    local run_lane=$1 scenario=$2 expected_rc=$3 actual=0
    shift 3
    : > "$matrix/calls"
    env PATH="$matrix/bin:$PATH" SIMULATOR="$run_lane" UI_POLICY_SIMULATORS='not the lane' \
        CALLS="$matrix/calls" SCENARIO="$scenario" REAL_MKTEMP="$real_mktemp" \
        PILOT_SESSION="${provided_pilot_session:-}" \
        "$tools/validate.sh" --group simulator-full --out "$matrix/report.md" "$@" \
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
rm "$tools/test_audio_sim.sh"
gate iphone missing-fixture 1
grep -Fq '| the game' "$matrix/report.md"
grep -Fq 'FAIL (exit 127)' "$matrix/report.md"
echo 'VALIDATION SIMULATOR MATRIX PASS: 12 cases (host stubs, no simulator or hardware)'
