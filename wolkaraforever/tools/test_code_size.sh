#!/bin/bash
# Read the code size of synthetic Mach-O files, whole, universal and damaged.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build/code-size
xcrun clang -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=address,undefined \
    -Iwolkaraforever/Shell wolkaraforever/tools/tests/test_code_size.c -o build/code-size/test_code_size
build/code-size/test_code_size build/code-size/sample
