#!/bin/bash
# Exercise the importer exclusively on an isolated local Git graph.
set -euo pipefail
tool=$(cd "$(dirname "$0")/.." && pwd)/update_tolkara.sh
work=$(mktemp -d -t wolkaraforever-import)
trap 'rm -rf "$work"' EXIT
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME="Import Fixture" GIT_AUTHOR_EMAIL="fixture@example.invalid"
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z"
export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"
unset TOLKARA_REMOTE TOLKARA_URL TOLKARA_BRANCH
die() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

upstream="$work/upstream"
git init -q -b main "$upstream"
printf 'before\n' >"$upstream/engine"
printf 'obsolete\n' >"$upstream/obsolete"
git -C "$upstream" add .
git -C "$upstream" commit -qm "initial upstream root"
old=$(git -C "$upstream" rev-parse HEAD)

git -C "$upstream" switch -qc side
printf 'side history\n' >"$upstream/side"
git -C "$upstream" add side
git -C "$upstream" commit -qm "upstream side history"
side=$(git -C "$upstream" rev-parse HEAD)
git -C "$upstream" switch -q main
printf 'after\n' >"$upstream/engine"
chmod +x "$upstream/engine"
git -C "$upstream" rm -q obsolete
mkdir -p "$upstream/a nested path"
ln -s ../engine "$upstream/a nested path/link"
git -C "$upstream" add .
git -C "$upstream" commit -qm "upstream additions, deletion and mode change"
git -C "$upstream" merge -q --no-ff -m "verified upstream side merge" side
target=$(git -C "$upstream" rev-parse HEAD)
tree=$(git -C "$upstream" rev-parse "$target^{tree}")
later=$(printf 'next upstream tip\n' | git -C "$upstream" commit-tree "$tree" -p "$target")

make_product() {
    local destination=$1
    git clone -q "$upstream" "$destination"
    git -C "$destination" remote rename origin upstream
    git -C "$destination" switch -qc product "$old"
    git -C "$destination" rm -q engine obsolete
    git -C "$destination" read-tree -u --prefix=platform/ "$old^{tree}"
    mkdir -p "$destination/wolkaraforever/tools"
    cp "$tool" "$destination/wolkaraforever/tools/update_tolkara.sh"
    printf 'product stable\n' >"$destination/product notes"
    git -C "$destination" add .
    git -C "$destination" commit -qm "product baseline"
}
import() {
    (cd "$product" && ./wolkaraforever/tools/update_tolkara.sh "$@")
}
refuse() {
    local expected_text=$1 rc
    shift
    if import "$@" >"$work/refusal" 2>&1; then die "unexpected success: $*"; else rc=$?; fi
    [ "$rc" -eq 2 ] || { cat "$work/refusal"; die "wrong exit status: $rc"; }
    grep -Fq -- "$expected_text" "$work/refusal" || { cat "$work/refusal"; die "missing refusal reason: $expected_text"; }
    [ "$(git -C "$product" rev-parse HEAD)" = "$before" ] || die "refused command changed HEAD"
}

product="$work/product"
make_product "$product"
before=$(git -C "$product" rev-parse HEAD)
printf 'local untracked file\n' >"$product/local"
import --check --commit "$target" >"$work/check" 2>&1
grep -Fq "upstream commit: $target" "$work/check"
grep -Fq "upstream tree:   $tree" "$work/check"
grep -Fq "platform tree:   $(git -C "$product" rev-parse HEAD:platform)" "$work/check"
grep -Fq "reachable from HEAD: no" "$work/check"
grep -Fq "Changed vendor files:" "$work/check"
[ "$(git -C "$product" rev-parse HEAD)" = "$before" ]
[ "$(git -C "$product" status --porcelain)" = "?? local" ]
refuse "clean worktree" --commit "$target"
rm "$product/local"
printf 'staged product change\n' >"$product/product notes"
git -C "$product" add "product notes"
refuse "clean worktree" --commit "$target"
git -C "$product" restore --source=HEAD --staged --worktree -- "product notes"
refuse "requires --commit"
refuse "unknown option: --allow-dirty" --allow-dirty --commit "$target"
refuse "does not match --commit" --commit "$old"
[ ! -e "$product/.git/MERGE_HEAD" ] || die "refusal started a merge"

import --commit "$(git -C "$upstream" rev-parse --short "$target")" >"$work/import" 2>&1 ||
    { cat "$work/import"; die "pinned import failed"; }
new=$(git -C "$product" rev-parse HEAD)
[ "$(git -C "$product" rev-list --parents -n 1 HEAD)" = "$new $before $target" ]
git -C "$product" merge-base --is-ancestor "$side" HEAD
[ "$(git -C "$product" rev-parse HEAD:platform)" = "$tree" ]
git -C "$product" diff --quiet "$before" HEAD -- . ':!platform'
[ -x "$product/platform/engine" ]
[ ! -e "$product/platform/obsolete" ]
[ "$(readlink "$product/platform/a nested path/link")" = ../engine ]
[ -z "$(git -C "$product" status --porcelain)" ]
pin=$(git -C "$product" log --grep='^git-subtree-dir: platform$' -n 1 --format=%B | sed -n 's/^git-subtree-split: //p')
[ "$pin" = "$target" ] || die "CI cannot discover the target"
git -C "$product" log -1 --format=%B | grep -Fxq "tolkara-upstream-tree: $tree"
import --check >"$work/check" 2>&1
grep -Fq "reachable from HEAD: yes" "$work/check"
import --commit "$target" >"$work/noop" 2>&1
grep -Fq "Already integrated" "$work/noop"
[ "$(git -C "$product" rev-parse HEAD)" = "$new" ]

# Advance the remote source only after the importer has staged its pinned
# merge, without updating the local tracking ref. The fixture is disposable.
product="$work/moved-product"
make_product "$product"
before=$(git -C "$product" rev-parse HEAD)
export FIXTURE_REAL_GIT="$(command -v git)" FIXTURE_UPSTREAM="$upstream" FIXTURE_LATER="$later"
mkdir "$work/shims"
cat >"$work/shims/git" <<'SHIM'
#!/bin/bash
set -e
if [ "$1" = ls-remote ] && [ -e "$("$FIXTURE_REAL_GIT" rev-parse --git-path MERGE_HEAD)" ]; then
    "$FIXTURE_REAL_GIT" -C "$FIXTURE_UPSTREAM" update-ref refs/heads/main "$FIXTURE_LATER"
fi
exec "$FIXTURE_REAL_GIT" "$@"
SHIM
chmod +x "$work/shims/git"
PATH="$work/shims:$PATH" refuse "upstream tip moved before commit" --commit "$target"
[ "$(git -C "$product" rev-parse upstream/main)" = "$target" ]
[ "$(git -C "$upstream" rev-parse main)" = "$later" ]
[ "$(git -C "$product" rev-parse MERGE_HEAD)" = "$target" ]
echo "PASS history-preserving importer: exact parents/tree, side history, CI trailers, clean and moving-pin guards"
