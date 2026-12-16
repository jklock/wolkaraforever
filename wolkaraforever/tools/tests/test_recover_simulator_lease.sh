#!/bin/bash
# Entirely synthetic: every simulator operation is intercepted and only list is permitted.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tree/wolkaraforever/tools" "$work/tree/logs" "$work/bin" "$work/tmp"
cp "$root"/wolkaraforever/tools/{env,simulators,fixtures,recover_simulator_lease}.sh "$work/tree/wolkaraforever/tools/"
cat > "$work/bin/xcrun" <<'STUB'
#!/bin/bash
case "$*" in
  'simctl list devices'*) printf '{"devices":{"iOS":[{"udid":"%s","name":"iPad Pro 13-inch (M5) (16GB)","state":"%s"}]}}\n' "$SLOT" "${STATE:-Shutdown}" ;;
  *) echo 'unexpected mutation' >> "$CALLS"; exit 42;;
esac
STUB
chmod +x "$work/bin/xcrun"
export PATH="$work/bin:$PATH" TMPDIR="$work/tmp" CALLS="$work/calls"
export SLOT=00000000-0000-0000-0000-000000000002
lease="$TMPDIR/wolkaraforever-clean-$SLOT.lock"
ui="$TMPDIR/wolkaraforever-ui-$SLOT.lock"
evidence="$work/tree/logs/original.log"
tool="$work/tree/wolkaraforever/tools/recover_simulator_lease.sh"
record() {
  printf 'simulators: iPad Pro 13-inch (M5) (16GB) (%s)\nclean validation: another lifecycle lease exists; no erase\n' "$SLOT" > "$evidence"
}
run() {
  local expected=$1 actual=0; shift
  "$tool" "$@" "$evidence" > "$work/out" 2>&1 || actual=$?
  if [ "$actual" != "$expected" ]; then cat "$work/out"; echo "FAIL recovery: $actual expected $expected"; exit 1; fi
}
mkdir "$lease"; record
task_lease_inode=$(stat -f %i "$lease")
run 0 --inspect
[ -d "$lease" ]
[ "$(stat -f %i "$lease")" = "$task_lease_inode" ]
run 0 --quarantine-legacy
[ ! -e "$lease" ]
[ "$(find "$TMPDIR" -maxdepth 1 -type d -name 'wolkaraforever-abandoned-lifecycle-*' | wc -l | tr -d ' ')" = 1 ]
task_preserved_lease=$(find "$TMPDIR" -maxdepth 1 -type d -name 'wolkaraforever-abandoned-lifecycle-*')
[ "$(stat -f %i "$task_preserved_lease")" = "$task_lease_inode" ]
mkdir "$lease"; record
STATE=Booted run 3 --quarantine-legacy
[ -d "$lease" ]
printf 'pid=fixture\n' > "$lease/owner"
run 3 --quarantine-legacy
grep -q 'pid=fixture' "$lease/owner"
rm "$lease/owner"
mkdir "$ui"
run 3 --quarantine-legacy
[ -d "$ui" ] && [ -d "$lease" ]
rmdir "$ui"
mkdir "$ui"
printf '%s\n' "$$" > "$ui/pid"
record
run 3 --quarantine-legacy
[ -f "$ui/pid" ] && [ -d "$lease" ]
rm "$ui/pid"
task_dead_pid=$(python3 - <<'PY'
import subprocess
p=subprocess.Popen(['/usr/bin/true'])
p.wait()
print(p.pid)
PY
)
printf '%s\n' "$task_dead_pid" > "$ui/pid"
record
run 0 --inspect
[ -f "$ui/pid" ] && [ -d "$lease" ]
run 0 --quarantine-legacy
[ ! -e "$ui" ] && [ ! -e "$lease" ]
[ "$(find "$TMPDIR" -maxdepth 1 -type d -name 'wolkaraforever-abandoned-ui-*' | wc -l | tr -d ' ')" = 1 ]
task_preserved_ui=$(find "$TMPDIR" -maxdepth 1 -type d -name 'wolkaraforever-abandoned-ui-*')
[ "$(cat "$task_preserved_ui/pid")" = "$task_dead_pid" ]
mkdir "$work/valuable"
printf 'keep\n' > "$work/valuable/sentinel"
ln -s "$work/valuable" "$lease"
run 3 --quarantine-legacy
[ -L "$lease" ] && grep -q keep "$work/valuable/sentinel"
rm "$lease"
mkdir "$lease"; record
python3 - "$evidence" <<'PY'
import os,sys
os.utime(sys.argv[1],(1,1))
PY
run 3 --quarantine-legacy
[ -d "$lease" ]
record
printf 'simulators: second (%s)\n' "$SLOT" >> "$evidence"
run 2 --quarantine-legacy
[ ! -e "$CALLS" ]
echo 'LEASE RECOVERY PASS: inspect, preserved quarantine, active slot, managed lease, UI lease, symlink, newer lease, ambiguous record; no simulator mutation'
