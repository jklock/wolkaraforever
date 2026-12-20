#!/bin/bash
# Keep allocator compatibility without the upstream heap-byte diagnostic.
set -euo pipefail
cd "$(dirname "$0")/../.."
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh
out=build/operator-new-privacy
mkdir -p "$out"
# ASan replaces these same allocation functions; use the upstream UBSan configuration.
xcrun clang++ -std=c++17 -Wall -Wextra -Werror -O1 -g -fsanitize=undefined \
    -Ibuild/platform/runtime build/platform/runtime/GuestOperatorNew.cpp \
    build/platform/tests/test_operator_new.cpp -o "$out/test_operator_new"
nm -u "$out/test_operator_new" > "$out/undefined-symbols.txt"
if grep -Eq '_((mach_)?vm_read(_overwrite)?|backtrace(_symbols)?)$' "$out/undefined-symbols.txt"; then
    echo 'allocator privacy: FAIL: allocator binary still imports heap-inspection diagnostics' >&2
    exit 1
fi
TOLKARA_OPERATOR_NEW_TRACE=1 "$out/test_operator_new" > "$out/run.log" 2>&1
cat "$out/run.log"
if grep -q '\[operator-delete\]' "$out/run.log"; then
    echo 'allocator privacy: FAIL: retired trace option still emits allocation diagnostics' >&2
    exit 1
fi
echo 'allocator privacy: PASS: forwarding preserved with UBSan; heap inspection absent with the retired trace option set'
