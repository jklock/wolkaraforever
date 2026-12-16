#!/bin/bash
# Exercise the vendor's code-identity adapter without reading any application's signature.
set -euo pipefail
cd "$(dirname "$0")/../.."
mkdir -p build/code-identity
xcrun clang -std=c11 -Wall -Wextra -Werror -O1 -g -fsanitize=address,undefined \
    -Iplatform/translation/AKSupport -framework CoreFoundation \
    platform/translation/Security/CodeIdentity.c wolkaraforever/tools/tests/test_code_identity.c \
    -o build/code-identity/test_code_identity
build/code-identity/test_code_identity
