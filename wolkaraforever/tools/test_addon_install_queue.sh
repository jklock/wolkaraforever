#!/bin/bash
# The add-on install queue against a download service the test answers by hand, once under the
# address and undefined-behaviour checkers and once under the thread checker.
set -euo pipefail
cd "$(dirname "$0")/../.."
. wolkaraforever/tools/env.sh
build=build/addon-install-queue
mkdir -p "$build"
for checks in address,undefined thread; do
    xcrun clang -fobjc-arc -Wall -Wextra -Werror -Wno-unused-parameter -g -O1 -fsanitize="$checks" \
        -Iwolkaraforever/WoW wolkaraforever/WoW/AddonInstallQueue.m \
        wolkaraforever/WoW/tests/test_addon_install_queue.m -framework Foundation -o "$build/test-${checks%%,*}"
    "$build/test-${checks%%,*}"
done
