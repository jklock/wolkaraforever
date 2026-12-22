# Activity 02 — History-preserving importer

## Owner and isolation

One tooling subagent in a separate worktree. Own only `wolkaraforever/tools/update_tolkara.sh`,
its focused tests, CI pin consumers if needed, and the matching operational documentation. Do not
import `platform/` in this activity.

## Objective

Replace the current squash importer with a reproducible, additive importer that retains Tolkara’s
actual commit graph as a parent of the vendor merge.

## Required implementation

1. Make `edc3628` an explicit input resolved once after fetch; fail if `upstream/main` moves
   before import commits.
2. Reject any dirty worktree before touching merge state. Remove the unsafe `--allow-dirty`
   route for imports.
3. Replace `git subtree pull --squash` with this scripted sequence:

   ```sh
   git merge -s ours --no-commit "$remote/$branch"
   git restore --source="$resolved_commit" --staged --worktree platform/
   git commit -m "integrate(tolkara): merge upstream $short_sha"
   ```

   The merge strategy preserves the current Wolkara tree while creating the upstream parent; the
   restore replaces only the immutable vendor tree with the verified upstream tree.
4. Write `git-subtree-dir: platform` and `git-subtree-split: <full SHA>` trailers on the import
   commit so existing CI pin extraction continues to work. Add an explicit upstream-tree trailer.
5. After commit, assert two parents, direct reachability of the upstream SHA, and exact equality
   of `HEAD:platform` and `<SHA>^{tree}`. A failed assertion is an error, not a warning.
6. Retain report-only `--check`; show target SHA, target tree, current vendor tree, whether the
   upstream SHA is already reachable, and the changed-file summary.
7. Add a hermetic test fixture with a small local upstream/fork graph. It must prove preservation
   of upstream history, exact platform replacement, unchanged non-platform files, trailer
   discoverability, pin movement refusal, and dirty-tree refusal.

## Constraints

Never use rebase, amend, reset, force push, `--squash`, `--allow-unrelated-histories`, or direct
manual platform edits. If a test leaves a merge in progress, its fixture must be disposable; do
not repair a shared worktree.

## Exit criteria

Focused importer test passes and docs describe the two-parent import. The change is one ordinary
tooling commit, ready to precede the vendor-only merge.
