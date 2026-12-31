#!/bin/bash
# The game's file locks, as another process sees them: released on the way to the background, taken
# again on the way back. Plain, and under the memory, undefined-behaviour and thread checkers.
set -euo pipefail
cd "$(dirname "$0")/../.."
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh
out="$PWD/build/background-locks"
mkdir -p "$out"
cd build/platform
for check in none address,undefined thread; do
    flags=(-O2); [ "$check" = none ] || flags=(-O1 -g "-fsanitize=$check" -fno-sanitize-recover=all)
    xcrun clang -std=gnu11 -Wall -Wextra -Werror "${flags[@]}" -Iruntime runtime/BackgroundLocks.c \
        tests/test_background_locks.c -o "$out/test_background_locks-$check"
    "$out/test_background_locks-$check" "$out"
done
echo "test_background_locks: PASS"
