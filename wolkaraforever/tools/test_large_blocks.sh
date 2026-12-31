#!/bin/bash
# The game's large blocks: contents, reuse, the system's own free() and the counted footprint,
# plain and under the undefined-behaviour and thread checkers.
set -euo pipefail
cd "$(dirname "$0")/../.."
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh
root=$PWD
out="$root/build/large-blocks"
mkdir -p "$out"
cd build/platform
# ASan replaces malloc itself, and with it the zones this registers one of.
for check in none undefined thread; do
    flags=(-O2); [ "$check" = none ] || flags=(-O1 -g "-fsanitize=$check" -fno-sanitize-recover=all)
    xcrun clang -std=gnu11 -Wall -Wextra -Werror "${flags[@]}" -Iruntime runtime/LargeBlocks.c tests/test_large_blocks.c \
        -o "$out/test_large_blocks-$check"
    "$out/test_large_blocks-$check" "$out"
done
echo "test_large_blocks: PASS"
