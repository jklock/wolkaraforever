#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d -t test-background-pacing-reset)
trap 'rm -rf "$work"' EXIT
tree="$work/tree"
mkdir -p "$tree/wolkaraforever/tools" "$work/bin" "$work/tmp"
cp "$root"/wolkaraforever/tools/{env,simulators,fixtures,test_background_pacing_sim}.sh "$tree/wolkaraforever/tools/"
cat > "$tree/wolkaraforever/tools/prepare.sh" <<'SCRIPT'
#!/bin/bash
set -eu
mkdir -p build/platform/translation/Metal
touch build/platform/translation/Metal/ldflags
SCRIPT
cat > "$work/bin/xcrun" <<'SCRIPT'
#!/bin/bash
set -eu
case "$*" in
    'simctl list devices'*) printf '{"devices":{"iOS-27-2":[{"udid":"%s","name":"iPhone Duo","state":"%s"},{"udid":"%s","name":"iPhone 18 Pro","state":"Shutdown"}]}}\n' "$PHONE" "$STATE" "$OTHER" ;;
    '--sdk iphonesimulator --show-sdk-path') echo /fake/sdk ;;
    '--sdk iphonesimulator clang '*) echo compile >> "$LOG"; exit "${COMPILE_EXIT:-0}" ;;
    *)
        [ "$1" = simctl ] && [ "$3" = "$PHONE" ] || exit 92
        printf '%s %s\n' "$2" "$3" >> "$LOG"
        case "$2" in
            erase) exit "${ERASE_EXIT:-0}" ;;
            spawn) exit "${SPAWN_EXIT:-0}" ;;
            boot) exit "${BOOT_EXIT:-0}" ;;
            bootstatus) exit "${BOOTSTATUS_EXIT:-0}" ;;
            shutdown) exit "${SHUTDOWN_EXIT:-0}" ;;
            *) exit 93 ;;
        esac
        ;;
esac
SCRIPT
chmod +x "$work/bin/xcrun" "$tree/wolkaraforever/tools/prepare.sh"
export PATH="$work/bin:$PATH" TMPDIR="$work/tmp" LOG="$work/log"
export PHONE=00000000-0000-0000-0000-000000000001 OTHER=00000000-0000-0000-0000-000000000002
export SIMULATOR=iphone STATE=Shutdown
script="$tree/wolkaraforever/tools/test_background_pacing_sim.sh"

run() {
    local expected=$1 result=0
    shift
    : > "$LOG"
    "$script" "$@" > "$work/output" 2>&1 || result=$?
    if [ "$result" -ne "$expected" ]; then
        cat "$work/output" >&2
        printf 'Expected exit %s, got %s\n' "$expected" "$result" >&2
        exit 1
    fi
}

full_log=$(printf 'compile\nerase %s\nboot %s\nbootstatus %s\nspawn %s\nshutdown %s' \
    "$PHONE" "$PHONE" "$PHONE" "$PHONE" "$PHONE")
run 0 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = "$full_log" ]
SPAWN_EXIT=17 run 17 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = "$full_log" ]
ERASE_EXIT=18 run 18 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = "$(printf 'compile\nerase %s' "$PHONE")" ]
BOOT_EXIT=20 run 20 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = "$(printf 'compile\nerase %s\nboot %s' "$PHONE" "$PHONE")" ]
BOOTSTATUS_EXIT=21 run 21 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = "$(printf 'compile\nerase %s\nboot %s\nbootstatus %s\nshutdown %s' "$PHONE" "$PHONE" "$PHONE" "$PHONE")" ]
SHUTDOWN_EXIT=22 run 1 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = "$full_log" ]
grep -q 'Could not shut down' "$work/output"
COMPILE_EXIT=19 run 19 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = compile ]
STATE=Booted run 2 --reset-simulator "$PHONE"
[ "$(cat "$LOG")" = compile ]
grep -q 'refusing to erase' "$work/output"
for target in iphone all "$OTHER" 00000000-0000-0000-0000-000000000009; do
    run 2 --reset-simulator "$target"
    [ ! -s "$LOG" ]
done
lock="$TMPDIR/wolkaraforever-ui-$PHONE.lock"
mkdir "$lock"
printf '%s\n' "$$" > "$lock/pid"
run 3 --reset-simulator "$PHONE"
[ ! -s "$LOG" ]
rm -r "$lock"
STATE=Booted run 0
[ "$(cat "$LOG")" = "$(printf 'bootstatus %s\ncompile\nspawn %s' "$PHONE" "$PHONE")" ]
echo 'BACKGROUND PACING RESET PASS: pinned target, simulator lock, failure handling, non-erasing default'
