#!/bin/bash
# Exercise the real provenance resolver in disposable Git history, without remotes.
set -euo pipefail
root=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
repo="$work/repo"
git init -q -b main "$repo"
cd "$repo"
git config user.name Fixture
git config user.email fixture@example.invalid
mkdir -p wolkaraforever/tools
cp "$root/wolkaraforever/tools/tolkara_pin.sh" wolkaraforever/tools/
printf 'base\n' > product
git add .
git commit -qm base
base=$(git rev-parse HEAD)
git checkout -q --orphan upstream
# Remove only disposable fixture files.
git rm -qrf .
printf 'engine\n' > engine
git add .
git commit -qm engine
pin=$(git rev-parse HEAD)
tree=$(git rev-parse HEAD^{tree})
git checkout -q main
mkdir platform
git show "$pin:engine" > platform/engine
git add platform
git commit -qm vendor --allow-empty
product=$(git rev-parse HEAD)
# Construct an actual two-parent import with the exact prefix-mapped tree.
root_tree=$(git rev-parse HEAD^{tree})
make_import() {
    printf 'fixture import\n\ngit-subtree-dir: platform\ngit-subtree-split: %s\ntolkara-upstream-tree: %s\n' "$1" "$2" |
        git commit-tree "$root_tree" -p "$product" -p "$3"
}
import=$(make_import "$pin" "$tree" "$pin")
git reset -q --hard "$import"
[ "$(wolkaraforever/tools/tolkara_pin.sh)" = "$pin" ]
# Ref movement must not change the result.
git update-ref refs/remotes/upstream/main "$base"
[ "$(wolkaraforever/tools/tolkara_pin.sh)" = "$pin" ]
git update-ref -d refs/remotes/upstream/main
[ "$(wolkaraforever/tools/tolkara_pin.sh)" = "$pin" ]
refuse() {
    if wolkaraforever/tools/tolkara_pin.sh > "$work/output" 2>&1; then
        echo "FAIL pin resolver accepted $1"; exit 1
    fi
}
# HEAD modifications cannot be justified by a still-valid historical marker.
printf 'changed\n' > platform/engine
git add platform
git commit -qm changed
refuse 'changed platform'
git reset -q --hard "$import"
bad=$(make_import "$pin" "$base" "$pin")
git reset -q --hard "$bad"
refuse 'incorrect recorded tree'
bad=$(make_import "$pin" "$tree" "$base")
git reset -q --hard "$bad"
refuse 'wrong second parent'
bad=$(make_import short "$tree" "$pin")
git reset -q --hard "$bad"
refuse 'malformed pin'
git reset -q --hard "$product"
refuse 'missing provenance'
# Old squash imports carry a pin marker but no history/tree trailer.
printf 'legacy\n\ngit-subtree-dir: platform\ngit-subtree-split: %s\n' "$pin" |
    git commit-tree "$root_tree" -p "$product" > "$work/legacy"
git reset -q --hard "$(cat "$work/legacy")"
[ "$(wolkaraforever/tools/tolkara_pin.sh)" = "$pin" ]
# An intentional integration merge reaches the two-parent import through its second parent,
# while the merge's first parent is the prior product line.
git reset -q --hard "$product"
merge=$(printf 'merge integration branch\n' | git commit-tree "$root_tree" -p "$product" -p "$import")
git reset -q --hard "$merge"
[ "$(wolkaraforever/tools/tolkara_pin.sh)" = "$pin" ]
echo 'TOLKARA PIN PASS: exact tree/parents, moving or missing ref, changed vendor, malformed provenance, legacy squash, merged integration branch'
