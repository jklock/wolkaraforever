#!/bin/bash
# Verify Wolkara's Shell opts into the existing coordinator without enabling
# upstream's bundled Steam profiles. The upstream coordinator has its own tests.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 -I - <<'PY'
from pathlib import Path

source = Path("wolkaraforever/Shell/main.m").read_text()

def body(signature):
    offset = source.index(signature)
    return source[offset:source.index("\n}\n", offset)]

def check(condition, context):
    if not condition:
        raise SystemExit(f"FAIL: {context}")
    print(f"PASS: {context}")

launch = body("- (void)runNativeGame:")
dev = body("- (void)startGuest {")
exit_observer = body("static void GuestExitObserver")
leave = body("- (void)closeAfterGuestRefusedToQuit:")
flush = body("static void FlushSteamCloud")
check("configuredProfile:app.profile documents:cloudDocuments configuration:nil" in launch,
      "normal launch checks the local config only")
check(".steamCloud]" not in launch and "app.steamCloud" not in launch,
      "bundled profile config is not used")
check(launch.index("if (!ready)") < launch.index("startPeriodicSync") <
      launch.index("ng_initialize("), "preparation failure stops startup; periodic sync precedes guest entry")
check(launch.count("self.pendingSteamCloud != coordinator") == 2 and
      "self.pendingSteamCloud = nil;" in leave, "a withdrawn preparation cannot launch in either callback")
check("configuration:nil" in dev and "--steam-cloud-sync=" in dev and
      "startPeriodicSync" not in dev, "explicit sync uses opt-in config and does not start a game or timer")
check("if (code) return;" in exit_observer and "FlushSteamCloud(" in exit_observer and
      "ng_set_exit_observer(GuestExitObserver, (__bridge void *)self.steamCloud);" in launch,
      "clean guest exit flushes the live coordinator")
check("FlushSteamCloud(self.steamCloud);" in leave and
      "if (fullStartup && self.uiSession) {\n        FlushSteamCloud(self.steamCloud);" in launch,
      "host Leave and normal launcher return flush final saves")
check("if (!coordinator) return;" in flush and "dispatch_group_wait(" in flush and
      "20 * NSEC_PER_SEC" in flush, "unconfigured exit is a no-op and an off-main wait is bounded")
PY
