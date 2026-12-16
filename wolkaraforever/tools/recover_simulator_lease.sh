#!/bin/bash
# Recover only an empty legacy lifecycle lease identified by its original refusal.
# No app, simulator lifecycle or Apple service is changed by this command.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
case "${1:-}" in --inspect|--quarantine-legacy) mode=$1;; *) echo "usage: $0 --inspect|--quarantine-legacy <original-guard-log>" >&2; exit 2;; esac
[ "$#" -eq 2 ] || exit 2
evidence=$2
. wolkaraforever/tools/env.sh
. wolkaraforever/tools/simulators.sh
slot=$(python3 - "$evidence" "$root" <<'PY'
from pathlib import Path
import re, sys
p=Path(sys.argv[1])
if p.is_symlink() or not p.resolve().is_relative_to(Path(sys.argv[2]).resolve()/'logs'):
    raise SystemExit('lease recovery: the original refusal must be a local log under logs/')
s=p.read_text()
rows=re.findall(r'^simulators: (.+) \(([0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})\)$',s,re.M)
if len(rows)!=1 or 'clean validation: another lifecycle lease exists; no erase' not in s:
    raise SystemExit('lease recovery: expected one original-slot lifecycle refusal')
print(rows[0][1])
PY
) || exit 2
selected=$(simulator_udid "$slot") || exit 2
name=$(simulator_name "$selected") || exit 2
data=$(fixture_step "inspect original simulator lease state" xcrun simctl list devices available -j) || exit $?
state=$(printf '%s' "$data" | python3 -c '
import json,sys
matches=[d for group in json.load(sys.stdin)["devices"].values() for d in group if d["udid"]==sys.argv[1]]
if len(matches)!=1: raise SystemExit("lease recovery: original slot is missing or ambiguous")
print(matches[0]["state"])
' "$slot") || exit 2
python3 - "$mode" "$evidence" "$slot" "$name" "$state" "${TMPDIR:-/tmp}" <<'PY'
from pathlib import Path
import os, re, stat, sys, tempfile
mode,evidence,slot,name,state,tmp=sys.argv[1:]
def refuse(reason):
    print('lease recovery: '+reason,file=sys.stderr)
    raise SystemExit(3)
p=Path(evidence)
recorded=re.findall(r'^simulators: (.+) \(([0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})\)$',p.read_text(),re.M)
if recorded!=[(name,slot)]: refuse('original slot record changed or its model no longer matches')
if state!='Shutdown': refuse(f'{name} is {state}; recovery changes no simulator state')
lease=Path(tmp)/f'wolkaraforever-clean-{slot}.lock'
ui=Path(tmp)/f'wolkaraforever-ui-{slot}.lock'
if not os.path.lexists(lease): refuse('no legacy lifecycle lease exists')
snapshot=lease.lstat()
if not stat.S_ISDIR(snapshot.st_mode): refuse('lifecycle lease is not a plain directory')
if list(lease.iterdir()): refuse('lifecycle lease contains ownership or other data; nothing changed')
born=getattr(snapshot,'st_birthtime',snapshot.st_ctime)
if born>p.stat().st_mtime: refuse('lease was created after the original refusal; nothing changed')
ui_snapshot=None
ui_pid=None
if os.path.lexists(ui):
    ui_snapshot=ui.lstat()
    if not stat.S_ISDIR(ui_snapshot.st_mode): refuse('UI lease is not a plain directory')
    if {entry.name for entry in ui.iterdir()}!={'pid'}: refuse('UI lease has no single verifiable owner record')
    owner=ui/'pid'
    if not stat.S_ISREG(owner.lstat().st_mode): refuse('UI owner record is not a plain file')
    if owner.stat().st_mtime>p.stat().st_mtime: refuse('UI owner record is newer than the original refusal')
    text=owner.read_text().strip()
    if not text.isdecimal() or int(text)<=1: refuse('UI owner record is invalid')
    ui_pid=int(text)
    def require_dead_owner():
        try:
            os.kill(ui_pid,0)  # No signal: the project's existing UI-lock liveness check.
        except ProcessLookupError:
            return
        except (PermissionError,OverflowError):
            refuse('UI owner cannot be verified; nothing changed')
        refuse('UI owner is still running; nothing changed')
    require_dead_owner()
    if getattr(ui_snapshot,'st_birthtime',ui_snapshot.st_ctime)>p.stat().st_mtime:
        refuse('UI lease was created after the original refusal; nothing changed')
print(f'lease recovery: {name}; Shutdown; empty legacy lease predates the original refusal')
if ui_snapshot is not None: print('lease recovery: old UI lease owner is gone')
if mode=='--inspect':
    print('lease recovery: inspection only; nothing changed')
    raise SystemExit(0)
# Recheck exact identities before preserving only abandoned project metadata.
current=lease.lstat()
if (current.st_dev,current.st_ino)!=(snapshot.st_dev,snapshot.st_ino) or list(lease.iterdir()):
    refuse('lifecycle lease changed during inspection; nothing changed')
items=[]
if ui_snapshot is not None:
    current_ui=ui.lstat()
    if (current_ui.st_dev,current_ui.st_ino)!=(ui_snapshot.st_dev,ui_snapshot.st_ino) or {entry.name for entry in ui.iterdir()}!={'pid'}:
        refuse('UI lease changed during inspection; nothing changed')
    if not stat.S_ISREG((ui/'pid').lstat().st_mode) or (ui/'pid').read_text().strip()!=str(ui_pid):
        refuse('UI owner changed during inspection; nothing changed')
    require_dead_owner()
    items.append(('UI',ui))
elif os.path.lexists(ui):
    refuse('a UI lease appeared during inspection; nothing changed')
items.append(('lifecycle',lease))
for kind,source in items:
    quarantine=Path(tempfile.mkdtemp(prefix='wolkaraforever-abandoned-'+kind.lower()+'-',dir=tmp))
    try:
        os.rename(source,quarantine)
    except BaseException:
        quarantine.rmdir()  # Only our newly created, empty destination.
        raise
    print(f'lease recovery: {kind} directory preserved at {quarantine}')
print('lease recovery: no simulator was booted, erased, shut down or restarted')
PY
