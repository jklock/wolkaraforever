# Complete the pinned Tolkara integration

> Verified: 2026-12-15 · Source: `84bbdad` · Proof: source/history review; acceptance work remains open

## Fixed inputs and acceptance

Continue the dedicated b6aef42 candidate with additive commits. Preserve the original checkpoint,
pre-integration product baseline `17921bb`, earlier `87195a1` checkpoint and contributor history.
The vendor target is `b6aef42988431468d33595fc9bf93c00e84dba4a`; review newer upstream separately.
Do not edit `platform/`, replace simulator slots, change reviewed images or weaken thresholds.

## Ordered work

- [ ] Reconcile the original eight activities against the current candidate, including earlier
  QA commits outside its ancestry. Retain applicable progress/status, preflight, credit,
  documentation and guide-capture behavior; do not import historical generated evidence.
- [ ] Pass pin-provenance and cleanup host regressions, catalog/docs/localization and layer gates.
- [ ] Resolve owner-managed original simulator eligibility through supported operations only.
  There is no automatic abandoned lifecycle-lease recovery. Stop on refusal or hang.
- [ ] Close the behavior register below with tests on the final committed candidate.
- [ ] Pass the Mac group and both original clean simulator-full lanes serially, iPhone then iPad,
  with exact SHA/model/toolchain, complete assertions, unchanged images and verified shutdown.
- [ ] Compare baseline/candidate performance with matched configuration and repeated samples.
  Report variation; standalone interpreter/drawable tests do not establish gameplay performance.
- [ ] Produce a review-ready evidence summary and unresolved-items list. Keep generated reports
  local until the readiness decision, then remove them through the project cleanup tool.

## Behavior register requirements

Each upstream change and intersecting patch/overlay contract needs its previous behavior,
upstream behavior, adoption/preservation decision, implementation commit, owning executable
test and better/equal/worse/unverified result. The original edc3628 register is an input, not
acceptance for b6aef42. Cover the later upstream delta and all downstream-only behavior too.

| Area | Required proof |
| --- | --- |
| Authorization/runtime | Discovery/retry, handoff, failure paths, unchanged three-mode security boundaries |
| AppKit/display | Activation/notification ordering, single text-view implementation, resizing/layer replacement, pointer ownership |
| Input/touch/controller | Duo and interface modes, keyboard F key, cancellation/background transitions, pinch/camera, next-click delivery |
| Audio/voice | Callback retirement, teardown silence, pooled reuse, route changes and dictation |
| Shell/session | Real startup/progress/closing presentation, return classification, responsive bounded shutdown |
| Steam | Disabled in the product: no Steam Cloud sync, no Steam download/profile exposure, packaging rejects Steam profiles; vendor tests remain upstream-only |
| Product/data | Forever-only launcher/profile, downloads/repair/resume, Composer focus, localization/large text, app identity/data preservation |
| Build/install | Product shims/roots, mode routing, unsigned simulator link, wrapper negative tests; signed proof separate |

## Separate authorization gates

Live-provider requests, real Steam transfers, signed builds, physical QA, manual workflows,
merge and publication are separate gates. No IPA is part of this task. Physical claims require
the installed build and the relevant Device Hub interaction after both simulator lanes pass.

Before merge, preserve the required two-parent import on this intentional integration branch:
AGENTS.md reserves merge commits for intentional integration branches, and OPERATIONS.md
requires never squashing or rebasing the vendor merge, so there is no linear-history
conflict. Maintainer code-owner review follows CODEOWNERS; do not change policy or claim
skipped native CI as proof. Open issue dispositions for v1.0.26: #174 fixed (`6614efd`);
#175/#176 integrated (`1e370a0`, `cda9793`); #180 integrated (`6d11b06`); #177, #178 and
#179 closed without code change by maintainer decision. Maintainer sign-off for the v1.0.26
release was given on 2026-12-19.
