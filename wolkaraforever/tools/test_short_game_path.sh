#!/bin/bash
# The shorter path given to a game folder that lies too deep, and that an ordinary install is
# left as it was.
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$PWD/build/short-game-path
mkdir -p "$build"
xcrun clang -fobjc-arc -Wall -Wextra -Werror -fsanitize=address,undefined -fno-sanitize-recover=all \
    -Iwolkaraforever/GamePath -framework Foundation \
    wolkaraforever/GamePath/ShortGamePath.m wolkaraforever/GamePath/tests/test_short_game_path.m \
    -o "$build/test_short_game_path"
tree=$(mktemp -d "$build/tree.XXXXXX")
trap 'rm -rf "$tree"' EXIT
"$build/test_short_game_path" "$tree"
# The guest's getcwd is replaced only for a presented folder.
grep -qF '+    if (tk_game_folder_presented()) HOOK("getcwd",tk_presented_getcwd);' wolkaraforever/patches/*-present-short-game-folder.patch
echo "test_short_game_path: PASS"
