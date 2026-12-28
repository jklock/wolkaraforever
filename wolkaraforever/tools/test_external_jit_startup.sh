#!/bin/bash
# Check the launch ordering and mode guards without touching a device.
set -euo pipefail
cd "$(dirname "$0")/../.."
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh
python3 - <<'PY'
from pathlib import Path

source = Path("wolkaraforever/Shell/main.m").read_text()
main = source.split("int main(int argc, char *argv[])", 1)[1]
early = main.split("[TKBattleNetSession beginProcess]", 1)[0]
assert "ReserveExternalJITArena()" not in early
assert "!hd_debugger_attached()" in early
assert "mode==TKExecutionModeLocalSigning || mode==TKExecutionModeDeveloperService" in early
assert early.index("mode==TKExecutionModeLocalSigning") < early.index("nc_reserve_low_ranges()")
helper = source.split("static void ReserveExternalJITArena(void)", 1)[1].split("- (void)reserveExecutableMemory", 1)[0]
assert helper.index("ng_arena_reserved()") < helper.index("ng_reserve_arena(")
assert "hd_debugger_attached()" in helper and "CanStartApps()" in helper
scene = source.split("- (void)reserveExecutableMemory", 1)[1].split("\n}", 1)[0]
assert "TKExecutionModeExternalJIT" in scene and "ReserveExternalJITArena()" in scene
assert scene.index("externalJITReservationInProgress=YES") < scene.index("dispatch_after(") < scene.index("ReserveExternalJITArena()")
assert scene.index("dispatch_get_main_queue()") < scene.index("externalJITReservationInProgress=NO")
assert "[self.window makeKeyAndVisible];\n        [self reserveExecutableMemory];" in source
assert "[self.window makeKeyAndVisible];\n    [self reserveExecutableMemory];" in source
launch = source.split("- (void)launchExternalJITApp:", 1)[1].split("- (void)startExternalJITGame", 1)[0]
assert launch.index("externalJITReservationInProgress") < launch.index("ng_arena_reserved()") < launch.index("[self endSession:")
native = source.split("- (void)runNativeGame:", 1)[1]
assert native.index("externalJITReservationInProgress") < native.index("WKHostLifetimeDiagnosticsBegin")
guest = source.split("- (void)startGuest {", 1)[1]
assert guest.index("externalJITReservationInProgress") < guest.index("NSProcessInfo")
runtime = Path("build/platform/runtime/NativeGuest.m").read_text()
reserve = runtime.split("bool ng_reserve_arena(FILE *log)", 1)[1].split("#define LOG", 1)[0]
assert reserve.index("nc_release_unused_low_ranges()") < reserve.index("da_request_arena(")
external = runtime.split("else if(external) {", 1)[1]
assert external.index("nc_release_unused_low_ranges()") < external.index("da_request_arena(")
memory = Path("build/platform/runtime/NativeCodeMemory.c").read_text()
assert "void nc_release_unused_low_ranges(void) { release_low_tail(); low_reservation_attempted=false; }" in memory
assert "__attribute__((constructor)) static void reserve_low_arena" not in memory
assert "void nc_reserve_low_ranges(void)" in memory
debugger = Path("build/platform/runtime/DebuggerArena.c").read_text()
request = debugger.split("bool da_request_arena(", 1)[1].split("bool da_adopt_region(", 1)[0]
assert request.index("nc_allocate_low_region(size,DA_NINE_DIGITS)") < request.index("jit26_prepare_region(region,size)")
assert request.index("jit26_prepare_region(region,size)") < request.index("da_requested_region_prepared(region,size)")
assert request.index("da_requested_region_prepared(region,size)") < request.index("nc_adopt(memory,region,size)")
print("PASS: scene ordering and bounded, caller-requested External JIT preparation")
PY
