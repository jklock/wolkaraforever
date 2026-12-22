# Activity 03 — Vendor merge and structural gate

## Owner and isolation

One integration-owner subagent. This activity starts only after Activity 02 lands on the candidate
branch. It owns the vendor-only merge commit and no layer reconciliation.

## Objective

Create the permanent, additive merge that makes all Tolkara commits through `edc3628` reachable
while changing only `platform/` in the working tree.

## Implementation steps

1. Start from the candidate branch containing Activity 02, with a clean worktree.
2. Fetch and resolve `upstream/main` to `edc3628`; compare its tree with the pre-recorded target.
3. Invoke the new importer once. Do not call `git subtree pull`, perform a manual merge, or edit
   a platform file to resolve a conflict.
4. Inspect the committed diff: non-platform paths must be absent; platform tree must equal
   `edc3628^{tree}` exactly; commit must have current candidate and `edc3628` as parents.
5. Run the vendor identity portion of `check_layers.sh`. Expect layer compatibility failures at
   this point; classify them into Activities 04–07 rather than fixing them here.
6. Commit no repair in this activity. Hand off the exact failed patch/overlay list and platform
   identity evidence.

## Exit criteria

There is one vendor-only merge commit with retained upstream ancestry, no rewritten history, and a
complete structural failure inventory for the reconciliation owners.
