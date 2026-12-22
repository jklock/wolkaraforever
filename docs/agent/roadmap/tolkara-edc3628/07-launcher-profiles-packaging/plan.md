# Activity 07 — Launcher, profiles, packaging, and documentation

## Owner and isolation

One subagent in a vendor-merge worktree. Own `wolkaraforever/Shell/`, WoW profile patches,
project/packaging patches, user-facing docs, and generated agent docs. Do not alter runtime,
authorization, audio, or touch implementation files owned elsewhere.

## Objective

Merge upstream launcher/configuration improvements without exposing generic Tolkara product scope
or weakening WolkaraForever’s source-build, roots, and execution-mode policy.

## Required reconciliation

- Semantically merge upstream `launcher/App/main.m` into the Wolkara shell. Keep branded plain
  launch, product diagnostics, external-JIT safety, log behavior, and no generic library/product
  exposure. Adopt controller/JIT/lifecycle changes only when their product behavior is equivalent
  or better.
- Merge `Integrated-Info.plist` and patch `0010-project-layer-needs` with any required app group,
  local-network description, Bonjour service, and GameController linkage. Ensure variables have
  safe documented values in `local.env.example`; do not add credentials or identifiers.
- Reconcile `0036` and `0040` with new `profiles/wow-forever` download/install/profile changes.
  Preserve released `_forever_` semantics and finished-install verification.
- Rebuild packaging/install/test patches `0011`, `0015`, `0025`, `0042`, `0048`, `0058`,
  `0066-ipa`, and `0067`. Retain source-build roots requirements and WoW-only shipping policy.
- Update human docs only where user-visible behavior, setup, permissions, or packaging changes.
  Regenerate agent docs after all tracked-file edits.

## Tests

Run launcher, Forever UI, localization, profile, package verification, install-wrapper, external
JIT diagnostics, and both UI-policy matrix lanes. Do not build or publish an IPA.

## Exit criteria

Configuration is provisionable, product scope remains WoW Forever-only, focused launcher/profile/
packaging checks pass, and docs/catalog gates pass.
