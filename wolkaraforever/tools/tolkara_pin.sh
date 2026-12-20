#!/bin/bash
# Print the committed vendor pin without reading or moving a remote-tracking ref.
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "tolkara pin: $*" >&2; exit 2; }
# The vendor import is kept on the intentional integration branch; when that branch is merged,
# the import is reached through the merge commit's second parent, not its first-parent line.
marker=$(git log --grep='^git-subtree-dir: platform$' -n 1 --format=%H)
[ -n "$marker" ] || fail 'missing platform subtree provenance'
body=$(git show -s --format=%B "$marker")
pin=$(printf '%s\n' "$body" | sed -n 's/^git-subtree-split: //p')
[[ "$pin" =~ ^[0-9a-f]{40}$ ]] || fail 'expected one full upstream commit SHA'
[ "$(git cat-file -t "$pin" 2>/dev/null)" = commit ] || fail 'pinned upstream commit is unavailable'
tree=$(git rev-parse "$pin^{tree}")
recorded=$(printf '%s\n' "$body" | sed -n 's/^tolkara-upstream-tree: //p')
if [ -n "$recorded" ]; then
    [ "$recorded" = "$tree" ] || fail 'recorded upstream tree does not match pin'
    [ "$(git show -s --format=%P "$marker")" = "$(git rev-parse "$marker^1") $pin" ] || fail 'vendor import must have the pin as its second parent'
    git merge-base --is-ancestor "$pin" HEAD || fail 'pinned upstream history is not reachable'
fi
[ "$(git rev-parse "$marker:platform")" = "$tree" ] || fail 'imported platform tree differs from pin'
[ "$(git rev-parse HEAD:platform)" = "$tree" ] || fail 'platform tree changed after import'
printf '%s\n' "$pin"
