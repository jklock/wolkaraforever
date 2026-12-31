#!/bin/bash
# The add-on index: every answer beside the system's, under the memory and thread checkers.
#
#   wolkaraforever/tools/test_addon_index.sh                     # a small tree made for the test
#   wolkaraforever/tools/test_addon_index.sh <Interface/AddOns>  # and a real folder, read only
set -euo pipefail
real=${1:+$(cd "$1" && pwd)}
cd "$(dirname "$0")/../.."
root=$PWD
build="$root/build/addon-index"
mkdir -p "$build"
wolkaraforever/tools/prepare.sh
cd "$root/build/platform"
for check in none address,undefined thread; do
    flags=(-O2); [ "$check" = none ] || flags=(-O1 -g "-fsanitize=$check" -fno-sanitize-recover=all)
    xcrun clang -std=gnu11 -Wall -Wextra -Werror "${flags[@]}" -Iruntime runtime/AddonIndex.c tests/test_addon_index.c \
        -o "$build/test_addon_index-$check"
    tree=$(mktemp -d "$build/tree.XXXXXX")
    "$build/test_addon_index-$check" "$tree"
    rm -rf "$tree"
done
if [ -n "$real" ]; then "$build/test_addon_index-none" --compare "$real"; fi
echo "test_addon_index: PASS"
