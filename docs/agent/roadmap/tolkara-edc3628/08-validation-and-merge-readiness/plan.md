# Activity 08 — Matrix validation and merge readiness

## Owner and isolation

One release-validation subagent on the fully integrated candidate branch. This activity changes no
product behavior. It may add only necessary evidence wording or generated catalog refreshes after
coordinator approval.

## Objective

Prove the combined history-preserving integration is structurally correct, behaviorally stable,
and ready for maintainer review.

## Required execution

1. Verify Git topology: import commit has two parents, `edc3628` is reachable, no force-push or
   rewritten commits occurred, and `platform/` equals `edc3628^{tree}`.
2. Run `check_layers.sh`, `check_agent_docs.sh`, and `check_docs.sh` before expensive tests.
3. Run the complete applicable source/regression sweep, including `test_emulation.sh`, all focused
   suites named by Activities 04–07, and package/installation wrapper coverage. Isolate any broad
   failure to the smallest owner before changing code; do not rerun unchanged failures.
4. Run `check_ui_policy.sh` and required UI/launcher simulator coverage serially on iPhone Duo and
   iPad Pro 13-inch (M5). Do not update baselines unless a reviewed intentional UI difference is
   already approved.
5. Build-only validate developer-service and local-signing routes plus External-JIT diagnostics.
   Do not create, sideload, or publish an IPA.
6. If product behavior touched live launcher, audio, touch, controller, or session behavior, use
   project-owned Device Hub/tools for the physical iPad check after simulators pass. Leave the
   device at normal home screen with the app running.
7. Produce a PR-ready evidence table: command, source SHA, device/mode, pass/fail, and one-line
   failure summary where relevant. Keep raw reports local and untracked.

## Merge criteria

All gates pass; all compatibility-register rows are resolved; each change has an owning commit;
the PR separates vendor import from product reconciliation; and reviewers can trace every adopted
upstream behavior to its test evidence.
