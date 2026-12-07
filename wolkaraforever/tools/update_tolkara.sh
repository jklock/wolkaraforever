#!/bin/bash
# Import a pinned Tolkara tip as the second parent of a vendor-only merge.
# No product files, existing commits, or upstream commits are rewritten.
set -euo pipefail
cd "$(dirname "$0")/../.."

usage() {
    cat <<'USAGE'
Usage: update_tolkara.sh --commit SHA [--remote NAME] [--branch NAME]
       update_tolkara.sh --check [--commit SHA] [--remote NAME] [--branch NAME]
--commit accepts an exact commit SHA or unambiguous SHA prefix at the fetched tip.
--check (also --dry-run) fetches and reports without changing HEAD, index or files.
Defaults: upstream/main; override with TOLKARA_REMOTE, TOLKARA_URL and TOLKARA_BRANCH.
Exit 2 refuses the operation or signals an invariant failure; review any pending
merge in the isolated worktree before proceeding. This tool never prepares,
validates, builds, installs or publishes; run the layer gate separately.
USAGE
}
die() { printf 'update_tolkara: %s\n' "$*" >&2; exit 2; }

remote=${TOLKARA_REMOTE:-upstream}
url=${TOLKARA_URL:-https://github.com/tolkara/tolkara.git}
branch=${TOLKARA_BRANCH:-main}
expected=
check=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --check|--dry-run) check=1; shift ;;
        --commit|--remote|--branch)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die "$1 requires a value"
            case "$1" in
                --commit) [ -z "$expected" ] || die "specify --commit only once"; expected=$2 ;;
                --remote) remote=$2 ;;
                --branch) branch=$2 ;;
            esac
            shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1" ;;
    esac
done
[ "$check" = 1 ] || [ -n "$expected" ] || die "an import requires --commit SHA"
if [ -n "$expected" ]; then
    case "$expected" in *[!0-9a-fA-F]*) die "--commit must be a hexadecimal commit SHA";; esac
    [ "${#expected}" -ge 7 ] && [ "${#expected}" -le 64 ] || die "--commit must be a hexadecimal commit SHA"
    expected=$(printf "%s" "$expected" | tr A-F a-f)
fi
case "$remote" in ''|-*) die "invalid remote name";; esac
source_ref="refs/heads/$branch"
tracking_ref="refs/remotes/$remote/$branch"
git check-ref-format "$source_ref" && git check-ref-format "$tracking_ref" || die "invalid upstream ref"

ensure_import_ready() {
    local dirty state
    dirty=$(git status --porcelain --untracked-files=all) || die "cannot inspect worktree status"
    [ -z "$dirty" ] || die "import requires a clean worktree, including untracked files"
    git symbolic-ref -q HEAD >/dev/null || die "import requires a named integration branch"
    for state in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-apply rebase-merge sequencer; do
        [ ! -e "$(git rev-parse --git-path "$state")" ] || die "another Git operation is in progress ($state)"
    done
}
if [ "$check" = 0 ]; then ensure_import_ready; fi
before=$(git rev-parse --verify HEAD)
old_tree=$(git rev-parse --verify 'HEAD:platform') || die "HEAD has no vendored platform tree"
[ "$(git cat-file -t "$old_tree")" = tree ] || die "HEAD:platform is not a tree"

if ! git remote get-url "$remote" >/dev/null 2>&1; then
    git remote add "$remote" "$url" || die "cannot add remote '$remote'"
fi
git fetch --no-tags "$remote" "$source_ref:$tracking_ref" || die "cannot fetch $remote/$branch"
resolved=$(git rev-parse --verify "$tracking_ref^{commit}") || die "cannot resolve $remote/$branch"
if [ -n "$expected" ]; then
    specified=$(git rev-parse --verify "$expected^{commit}" 2>/dev/null) || die "cannot resolve --commit $expected unambiguously"
    [ "$specified" = "$resolved" ] || die "fetched $remote/$branch does not match --commit $expected (found $resolved)"
fi
target_tree=$(git rev-parse --verify "$resolved^{tree}")
short=$(git rev-parse --short "$resolved")
reachable=no
if git merge-base --is-ancestor "$resolved" "$before"; then reachable=yes; fi
printf 'upstream commit: %s\nupstream tree:   %s\nplatform tree:   %s\nupstream commit reachable from HEAD: %s\n' \
    "$resolved" "$target_tree" "$old_tree" "$reachable"
printf 'Changed vendor files:\n'
git --no-pager diff --stat "$old_tree" "$target_tree"
if [ "$check" = 1 ]; then exit 0; fi
if [ "$reachable" = yes ]; then
    [ "$old_tree" = "$target_tree" ] || die "target is already an ancestor but platform/ is not its tree"
    printf 'Already integrated; nothing to commit.\n'
    exit 0
fi
git merge-base "$before" "$resolved" >/dev/null || die "upstream and product histories are unrelated"

ensure_tip_unchanged() {
    local tip live
    tip=$(git rev-parse --verify "$tracking_ref^{commit}") || die "upstream tracking ref disappeared"
    [ "$tip" = "$resolved" ] || die "upstream tracking ref moved; expected $resolved, found $tip"
    live=$(git ls-remote --exit-code --refs "$remote" "$source_ref") || die "cannot recheck upstream tip"
    [ "$live" = "$(printf '%s\t%s' "$resolved" "$source_ref")" ] || die "upstream tip moved before commit"
}

# The upstream root has no platform/ prefix. Form a Git tree with HEAD's
# root entries and the upstream tree in just that slot, then let a scoped
# restore handle deletions, modes, symlinks and additions in the worktree.
tab=$(printf '\t')
replacement=$(
    git ls-tree -z "$before" |
        while IFS= read -r -d '' entry; do
            if [[ "$entry" == *"$tab"platform ]]; then
                printf '040000 tree %s\tplatform\0' "$target_tree"
            else
                printf '%s\0' "$entry"
            fi
        done | git mktree -z
) || die "cannot build prefix-mapped Git tree"
[ "$(git rev-parse "$replacement:platform")" = "$target_tree" ] || die "wrong tree at mapped platform path"
git diff --quiet "$before" "$replacement" -- . ':!platform' || die "mapped Git tree changes non-platform paths"

ensure_import_ready
[ "$(git rev-parse HEAD)" = "$before" ] || die "HEAD changed during import preparation"
ensure_tip_unchanged
git -c rerere.enabled=false merge -s ours --no-ff --no-commit "$resolved" || die "cannot stage the two-parent merge"
[ "$(git rev-parse --verify MERGE_HEAD)" = "$resolved" ] || die "wrong merge parent"
git restore --source="$replacement" --staged --worktree -- platform/ || die "cannot restore the pinned platform tree"
[ "$(git write-tree)" = "$replacement" ] || die "index differs from the verified vendor-only tree"
[ "$(git rev-parse HEAD)" = "$before" ] || die "HEAD changed before import commit"
ensure_tip_unchanged
git commit -m "integrate(tolkara): merge upstream $short" \
    -m "$(printf 'git-subtree-dir: platform\ngit-subtree-split: %s\ntolkara-upstream-tree: %s' "$resolved" "$target_tree")" \
    || die "could not commit vendor merge"

[ "$(git rev-list --parents -n 1 HEAD)" = "$(git rev-parse HEAD) $before $resolved" ] || die "vendor commit has unexpected parents"
git merge-base --is-ancestor "$resolved" HEAD || die "vendor commit did not preserve upstream ancestry"
[ "$(git rev-parse HEAD:platform)" = "$target_tree" ] || die "committed platform tree differs from upstream"
[ "$(git rev-parse 'HEAD^{tree}')" = "$replacement" ] || die "committed root differs from the verified vendor-only tree"
git diff --quiet "$before" HEAD -- . ':!platform' || die "vendor commit changed non-platform paths"
printf 'Verified vendor merge %s (upstream parent %s, platform tree %s)\n' "$(git rev-parse HEAD)" "$resolved" "$target_tree"
