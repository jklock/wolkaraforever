#!/bin/bash
# Check the launch ordering and mode guards without touching a device.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
from pathlib import Path

source = Path("wolkaraforever/Shell/main.m").read_text()
main = source.split("int main(int argc, char *argv[])", 1)[1]
early = main.split("[TKBattleNetSession beginProcess]", 1)[0]
assert "hd_debugger_attached()" in early
assert "TKExecutionModeSaveArgument" in early
assert "TKWolkaraForeverExecutionMode(" in early
assert "mode==TKExecutionModeExternalJIT" in early
assert "TKExecutionModeAvailable(mode,NULL)" in early
assert early.index("ReserveExternalJITArena()") < main.index("UIApplicationMain(")
helper = source.split("static void ReserveExternalJITArena(void)", 1)[1].split("- (void)reserveExecutableMemory", 1)[0]
assert helper.index("ng_arena_reserved()") < helper.index("ng_reserve_arena(")
assert "hd_debugger_attached()" in helper and "CanStartApps()" in helper
scene = source.split("- (void)reserveExecutableMemory", 1)[1].split("\n}", 1)[0]
assert "TKExecutionModeExternalJIT" in scene and "ReserveExternalJITArena()" in scene
print("PASS: early External JIT reservation ordering and guards")
PY
