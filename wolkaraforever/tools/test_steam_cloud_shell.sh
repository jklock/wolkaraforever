#!/bin/bash
# Run the shipping Shell flush helper against synthetic coordinators and the real exit watchdog.
set -euo pipefail
cd "$(dirname "$0")/../.."
build=build/steam-cloud-shell
mkdir -p "$build"
python3 - "$build/fixture.m" <<'PY'
from pathlib import Path
import sys
source = Path('wolkaraforever/Shell/main.m').read_text()
start = source.index('static void FlushSteamCloud(')
end = source.index('\n}\n', start) + 3
fixture = Path('wolkaraforever/tools/tests/test_steam_cloud_shell.m').read_text()
assert fixture.count('/* SHIPPING_FLUSH_HELPER */') == 1
Path(sys.argv[1]).write_text(fixture.replace('/* SHIPPING_FLUSH_HELPER */', source[start:end]))
PY
xcrun clang -std=gnu11 -Wall -Wextra -Werror -c platform/runtime/ProcessEnd.c -o "$build/process-end.o"
xcrun clang -fobjc-arc -Wall -Wextra -Werror -Iplatform/runtime -framework Foundation \
    "$build/fixture.m" "$build/process-end.o" -o "$build/test_steam_cloud_shell"
"$build/test_steam_cloud_shell" responsive
"$build/test_steam_cloud_shell" timeout
echo 'STEAM CLOUD SHELL PASS: nil, delayed main callback, responsive wait, 20-second bound before 30-second watchdog'
