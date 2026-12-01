#!/bin/sh
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
xcrun clang -fobjc-arc -Wall -Wextra -Werror -O1 -g -Iwolkaraforever/Shell -framework Foundation \
    wolkaraforever/Shell/HostLifetimeDiagnostics.m wolkaraforever/Shell/tests/test_host_lifetime_diagnostics.m \
    -o "$work/test_host_lifetime_diagnostics"
"$work/test_host_lifetime_diagnostics" --host-lifetime-diagnostics
