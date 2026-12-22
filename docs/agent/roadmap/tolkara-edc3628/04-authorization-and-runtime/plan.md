# Activity 04 — Authorization and runtime reconciliation

## Owner and isolation

One subagent in a worktree based on the vendor merge. Own patches touching `authorization/` and
`runtime/`, plus their focused tests. Do not modify shell UI, Touch, audio, profiles, packaging,
or another activity’s files.

## Objective

Port WolkaraForever security and startup contracts onto Tolkara’s new dynamic pairing, process,
and split-code-pool implementation without weakening execution-mode boundaries.

## Required reconciliation

- Rebuild patches `0006`, `0007`, `0020`, `0043`, `0056`, and `0071` against changed local-service,
  tunnel, packet-probe, and debugger-session code. Preserve retry bounds, enrolment references,
  user-readable blocked states, route reporting, and binary zero-verification.
- Rebuild runtime patches `0038`, `0039`, `0050`, `0053`, `0061`, `0066-network-health`, and `0073`
  against new `NativeGuest` process slots and split low-address pools.
- Preserve these non-negotiable checks: guest entry only after executable arena preparation and
  debugger detachment; external JIT requires its enabler; local-signing remains locally derived;
  network health remains opt-in and bounded; diagnostics remain off the play path by default.
- Review upstream dynamic Remote Pairing port discovery and app-group usage. Adopt it only with
  correct product-facing entitlement/plist work assigned to Activity 07.

## Tests

Run authorization handoff, local service retry, enrolment-reference simulator, External JIT
diagnostics, native-memory/arena tests, network-health, and the focused upstream tests changed by
the reconciled patches. Name simulator device for every simulator result.

## Exit criteria

Every owned patch applies forward and reverse; security invariants are covered; focused tests pass;
and the handoff identifies any required Activity 07 configuration change.
