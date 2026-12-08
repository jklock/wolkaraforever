#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun clang -fobjc-arc -Wall -Wextra -Werror -O1 -g -Iwolkaraforever/Shell -framework Foundation \
    -DWOLKARA_EXTERNAL_JIT_DIAGNOSTICS_FIXTURE \
    wolkaraforever/Shell/ExternalJITDiagnostics.m wolkaraforever/Shell/tests/test_external_jit_diagnostics.m \
    -o "$work/test_external_jit_diagnostics"
: > "$work/native.log"
examine() {
    local outcome=$1 expected=$2 actual
    WOLKARA_FIXTURE_LOG="$work/$outcome.log" "$work/test_external_jit_diagnostics" "$outcome"
    actual=$(python3 wolkaraforever/tools/classify_external_jit.py --native "$work/native.log" --host "$work/$outcome.log")
    [ "$actual" = "$expected" ] || { echo "FAIL $outcome: expected $expected, got $actual" >&2; exit 1; }
    echo "PASS $outcome: persisted host markers -> $actual"
}
examine guest-zero native-return-success
examine guest-nonzero native-return-guest-exit-nonzero
examine initializer-only native-return-success
examine failed-start native-return-stopped
wolkaraforever/tools/tests/test_classify_external_jit.sh
