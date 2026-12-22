# Tolkara `edc3628` integration

> Approved: 2026-12-07 · Target: `edc362885fbb938d559111cbc9e62ed69f81d14c`

This work package imports the newest Tolkara without rewriting WolkaraForever or Tolkara
history. The current vendor pin is the squashed tree of `00a8501`; `edc3628` is 80 Tolkara
commits ahead. The integration creates an additive two-parent merge whose second parent is
`edc3628`, then restores only `platform/` from that exact commit. `platform/` remains
byte-identical to Tolkara; all product changes remain patches or overlays.

No activity may rebase, amend, reset, force-push, squash-import, or directly edit files below
`platform/`. Each activity runs in its own worktree and produces an ordinary commit or an
evidence-only handoff. Generated reports, logs, captures, credentials, and device identifiers
remain untracked.

## Activity graph

1. [01 — Baseline and compatibility register](01-baseline-and-register/plan.md)
2. [02 — History-preserving importer](02-history-preserving-importer/plan.md)
3. [03 — Vendor merge and structural gate](03-vendor-merge-and-structural-gate/plan.md)
4. [04 — Authorization and runtime reconciliation](04-authorization-and-runtime/plan.md)
5. [05 — AppKit, touch, input, and display reconciliation](05-appkit-touch-input-display/plan.md)
6. [06 — Audio reconciliation](06-audio/plan.md)
7. [07 — Launcher, profiles, packaging, and documentation](07-launcher-profiles-packaging/plan.md)
8. [08 — Matrix validation and merge readiness](08-validation-and-merge-readiness/plan.md)

Activities 04–07 may begin source analysis in parallel after Activity 03 has produced its vendor
merge commit. They must not make competing changes to the same patch, overlay, project file, or
documentation file. Activity 08 starts only after the preceding changes are integrated into one
candidate branch.

## Shared acceptance rules

- Base every worktree on `origin/main`; preserve the untracked `PROJECT_MANAGEMENT.md`.
- Pin the import to `edc3628`; do not silently take a newer `upstream/main`.
- Preserve the user-visible WoW Forever-only boundary and all three execution-mode security
  boundaries.
- Adopt upstream behavior only when it demonstrably improves the same product requirement;
  otherwise retain the WolkaraForever contract and its regression test.
- Run preparation commands serially. Simulator evidence names iPhone Duo and iPad Pro 13-inch
  (M5); physical iPad evidence names the device, iPadOS, client build, and execution mode.
- A merge-ready result requires every listed gate to pass, not merely a successful compile.
