# Activity 01 — Baseline and compatibility register

## Owner and isolation

One evidence-only subagent. Create a dedicated worktree from `origin/main`; do not modify tracked
source, `platform/`, patches, overlays, or generated baselines. Its only tracked output is the
compatibility register committed under this activity directory if the coordinator requests it.

## Objective

Establish the exact pre-import behavior and turn every upstream/layer overlap into a reviewable
decision before implementation begins. The baseline prevents a later green test from masking a
lost WolkaraForever behavior.

## Inputs

- Base: `origin/main` at the work start.
- Old engine: vendored `00a8501` tree.
- New engine: Tolkara `edc3628`.
- Existing product contracts: `docs/agent/PRODUCT_BEHAVIOR.md`, `SECURITY_AND_POLICY.md`,
  `TESTING.md`, and `IPAD_TOUCH.md`.

## Implementation steps

1. Fetch `origin` and `upstream`; verify the candidate SHA is exactly `edc3628` and record both
   old and new platform tree SHAs.
2. Produce three machine-readable inventories: upstream changed paths, changed overlay targets,
   and patch targets intersecting upstream changes.
3. Create a register row for each of the six overlay collisions and each affected patch family.
   Every row must name old behavior, upstream behavior, product decision, implementation owner,
   focused test, simulator requirement, and physical-iPad requirement where applicable.
4. Run the current structural/docs gates and the narrow suites that own all colliding behavior.
   Record command, source SHA, named simulator, pass/fail, and failing test names only.
5. Flag any baseline failure as a blocker; do not normalize it against the upgrade.

## Required decisions

- `TouchCamera.h` changes from layer `add` to an upstream-owned path: choose merged replacement
  API or prove Wolkara’s API remains the only required contract.
- Shell `main.m`, `Integrated-Info.plist`, TouchControls, and touch fixture: enumerate exactly
  which upstream sections are adopted versus retained.
- Native runtime, authorization, audio, profile, and packaging overlaps: name the invariant that
  may not regress.

## Exit criteria

The register covers all collisions; baseline evidence is complete; no implementation has begun;
and the coordinator can assign Activities 04–07 without scope ambiguity.
