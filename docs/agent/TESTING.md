# Testing

> Verified: 2026-11-21 · Source: `8375cbb` · Proof: project test wrappers and simulator policy

Run the narrowest owning test first. `check_layers.sh` validates layer assembly; `check_docs.sh` validates documentation; source tests validate source behavior; simulator tests validate the project's UIKit fixtures. None substitutes for physical-device behavior.

Run product QA locally before pushing. Record the tested head SHA, devices and modes,
commands, results and risks in the PR's Verification section. Automatic CI checks
repository integrity and summary completeness on `xcode-27`. It does not execute product
tests or independently establish that the reported QA ran. Manual validation requires
an explicit request.

`validate.sh --group simulator-full` is the complete deterministic simulator sweep for **one** matrix device. Run both commands serially on the same clean candidate, without changing the reviewed screenshots:

```sh
SIMULATOR=iphone wolkaraforever/tools/validate.sh --group simulator-full
SIMULATOR=ipad wolkaraforever/tools/validate.sh --group simulator-full
```

The report names the commit and selected simulator. Each lane includes voice and controller input, touch controls and gamepad (lifecycle and explicit input), TouchPlay wiring, audio, content sizing, background pacing, enrolment reference, translation, Battery Saver, Add-on Hub fixtures, and launcher assertions plus all reviewed screenshot comparisons. A deterministic row reporting skipped work fails the lane; the Add-on Hub must also print its completed fixture verdict. Its explicitly requested live-provider smoke test is separate: it is not a prerequisite, does not substitute for the deterministic suite, and is not a claim about provider availability. For a simulator-only run, do not pass `--device`; the simulator sweep refuses it.

The content-view suite also feeds UIKit activation notifications through the actual AppKit
adapter and checks will/did ordering, delegate-before-observer delivery, active-state changes
and duplicate suppression. It also checks that a direct tap without controls moves the pointer
before the click on finger release (the product's retained drag/tap contract), while captured
and indirect pointers receive no duplicate hover event and all button releases are delivered.
`test_host_presentation_sim.sh` builds the unsigned generic shipping Shell with compatibility
adapters and the builder's public roots, verifies its Forever-only profile, and runs its
simulator-only `host-presentation` self-test. That path returns before opening
the user's application library or preparing a guest. An empty temporary library supplies the
public launcher's startup page, with update requests refused and counted as failures.
It checks both Shell startup layouts, real scene/window visibility, progress,
failed-start diagnostics, closing hit testing and countdown advancement, then exercises both
shipping exit paths: English/default text with countdown and German/largest text with Close.
It requires the real host cleanup notification as well as a complete self-test verdict.
This is simulator presentation proof; it does not replace physical interaction or guest startup.
For the narrow check before the full matrix, use
`SIMULATOR=iphone wolkaraforever/tools/validate.sh --group simulator-presentation --clean-simulator <original-UUID>`
(or `SIMULATOR=ipad`). It runs only content/activation and Shell presentation, with the same
original-slot, explicit-reset, cleanup and deterministic-verdict guards as `simulator-full`.
Both rows remain part of the full gate; a focused pass does not replace that gate.
The same clean-slot option is supported for `--group simulator-translation-addons` when
isolating an adapter or offline browser failure. A cold WebKit page has a bounded 60-second
readiness wait, with elapsed time logged; the visible DOM and actual download/install assertions
must still pass. This is fixture readiness, not a relaxation of frame-pacing thresholds.
The Mac `test_code_identity.sh` compiles the actual vendor adapter against a synthetic system
API: missing inputs fail, the original bundle path is forwarded, and system failure/identity
are returned unchanged. It neither opens an application signature nor replaces system validity checks.

The Mac `test_operator_new_privacy.sh` compiles the prepared allocator and the upstream
synthetic allocator tests under UBSan. It refuses a binary importing the removed heap-read
diagnostic, then checks forwarding with `TOLKARA_OPERATOR_NEW_TRACE=1`; no application is
loaded or inspected. This regression also runs in the Mac validation group.

For a matched Mac interpreter diagnostic, run
`python3 wolkaraforever/tools/compare_cpu_probe.py --baseline <commit> --candidate <commit>`
while other validation is idle. It materializes both commits' own layer patches and overlays,
compiles the resulting implementations with identical workloads, warms each, and alternates at
least five sample pairs at Release and sanitizer settings. Reports include exact commits,
compiler, timings and paired variation. Differing workload or reference inputs are refused; layer
patches and overlays that change the timed implementation are included. Generated samples stay
under ignored `build/` and `logs/`; these synthetic loops do not establish game, frame or iPad
performance.

For local verification that requires a fresh simulator before each suite, use
`SIMULATOR=iphone wolkaraforever/tools/validate.sh --group simulator-full --clean-simulator <UUID>`
(or `SIMULATOR=ipad`), passing the explicitly authorized original slot UUID. The option erases
apps, data, and settings before each simulator suite, including each UI policy fixture, then
shuts down the slot and verifies the resulting Shutdown state. Shutdown failure or an
unconfirmed state retains the lifecycle lease and returns failure. A lifecycle refusal or
startup or cleanup failure stops subsequent rows in that lane; they are recorded as not run.
There is no automatic stale lifecycle-lease takeover. A timeout retains the lease without
shutting down possibly running fixture work; report the hang rather than retrying. Erase or
boot failure retains the lease without assuming ownership; a boot-status failure after a
successful boot uses verified owned cleanup. Owner recovery is required for any
retained lease before another attempt.
For an abandoned legacy lease with no ownership data, the supported entry point is
`recover_simulator_lease.sh --inspect logs/<original-guard.log>`. Its explicit
`--quarantine-legacy` mode preserves the old directory in the same temporary directory.
It accepts only the original slot named in a historical lifecycle-refusal log, while that
slot is Shutdown and has an empty lifecycle lease created before that record. A UI lease
can be preserved too only when it contains a plain PID record from before the refusal and
that owner process is confirmed gone. Active or unverifiable UI owners are refused.
It refuses managed/nonempty lifecycle leases and newer or symlink leases. It never changes simulator state and
is not automatic takeover during validation.
It refuses a running or mismatched slot. Resets require an explicit command
option; inherited UI settings cannot enable them. Preserve one preparing consumer at
a time; the simulator lifecycle lease is not a lock for other build-tree users.

Run the live Add-on Hub separately with an approved Core API key made available to the process as `WK_LIVE_API_KEY`:

```sh
SIMULATOR=iphone wolkaraforever/tools/test_addon_hub_live.sh --live-provider
SIMULATOR=ipad wolkaraforever/tools/test_addon_hub_live.sh --live-provider
```

Use the existing simulator only, never the physical device. The live API-install fixture selects a project that permits distribution and verifies the exact file the install flow will select. The browser drives the public Download control independently of the API install, with earlier alerts dismissed first. Live Update All cancellation installs an actual older provider archive in a separate fixture store. A provider refusal, TLS failure, browser challenge, or missing eligible update is not a pass; record the reason and do not bypass HTTPS validation.

To diagnose HTTPS reachability without a credential, run `SIMULATOR=ipad wolkaraforever/tools/test_addon_hub_live.sh --probe-transport` (or `SIMULATOR=iphone` for comparison). It separately reports API transport, a plain HTTPS control, and the same control in WebKit. An HTTP refusal confirms only that TLS connected; it is not an authenticated or end-to-end green result.

The existing `simulator`, `simulator-translation-addons`, and `launcher` groups are subsets intended for focused runs or separate hosted jobs. A green subset is not a full simulator pass. The Mac inventory lists network health, committed-pin provenance and pacing-reset host-stub coverage explicitly. `test_install.sh` is a dispatcher, covered by `tools/tests/test_test_install.sh`; `test_emulation.sh` is a broader wrapper and would rerun rows; and `test_launcher_matrix.sh --check` repeats the launcher assertions and screenshots already driven by `check_ui_policy.sh`.

`test_emulation.sh` prepares the tree and runs `check_layers.sh`, the platform's own sanitizer suite, and then every layer `test_*.sh` except the `*ui.sh` ones, the sweep itself, and the `test_install.sh` dispatcher. A layer suite failing fails the run; otherwise the platform suite's status is what it reports, and `validate.sh` judges that against `known_platform_failures.txt`.

Run one preparing script at a time. Every simulator suite, `check_layers.sh` and `validate.sh` prepare `build/platform` (the simulator suites keep an unchanged tree, but re-create it when anything changed), so two started together can delete each other's tree: the survivor fails with `getcwd: cannot access parent directories` and `ld: open() failed ... build/wow-launcher/compare_ui_baselines`. That is a self-inflicted red, not a product failure, and it is reproduced by pairing `check_layers.sh` with `check_ui_policy.sh` (2026-11-21).

Required simulator matrix: iPhone Duo and iPad Pro 13-inch (M5). The physical iPad Pro 12.9-inch (5th generation) is optional unless a specific claim requires it. Every simulator suite resolves its device through `wolkaraforever/tools/simulators.sh`, which refuses an off-matrix name or UDID.

The background-pacing fixture logs the very first drawable acquisition separately because a fresh
simulator layer can wait inside QuartzCore before any lifecycle event. This is not an app launch or
gameplay benchmark. The fixture verifies QuartzCore still owns the drawable method across install,
background and foreground transitions. The pacing limits remain 190 ms in the measured active and
inactive windows, and 60 ms for the first foreground acquisition.

Report signed-build and physical-device coverage separately from simulator results.
`validate.sh` runs the signed build only with `DEVELOPMENT_TEAM` configured, and it installs
and validates on the physical iPad only with `--device`. Those rows are expected to be
`NOT RUN` in an unconfigured simulator-only run, not failures or proof of missing host
signing. When physical QA is part of the assignment, follow the
[physical iPad runbook](OPERATIONS.md#physical-ipad-qa) and record automated and manual
device evidence separately.

Reviewed UI baselines cover two surfaces, each on both matrix devices: the launcher's pages (`wolkaraforever/WoW/tests/ui-baselines/launcher/`, drawn by `test_wow_launcher_ui.sh`) and the on-screen controller (`wolkaraforever/Touch/tests/ui-baselines/gamepad/`, drawn by `test_touch_gamepad_ui.sh` after its lifecycle run: the controller at rest and its settings panel in iPadOS and iOS, and in iOS the floating sticks at rest and with the camera stick held; iOS on Duo and iPad touch draw the same pictures as iOS, so they are not captured). Both suites take `UI_BASELINE_MODE=check|record|off` (check by default) and compare with `compare_ui_baselines.swift`; `check_ui_policy.sh` runs both on both devices. Use `test_launcher_matrix.sh --check` for the launcher's images alone; it is the launcher half of what `check_ui_policy.sh` runs, with durable transcripts. `record_ui_baselines.sh` requires `UI_BASELINE_RECORD=I_HAVE_APPROVED_THE_UI_CHANGE`. Keep approved baselines and deterministic fixtures tracked; keep reports, captures, logs, and temporary support bundles ignored.

`capture_ui_guide.sh` is the one launcher run that is not a gate: it draws the pages and sheets for
`docs/UI_REFERENCE.md` into `docs/screenshots/ui-*.jpg`, asserts nothing, and compares nothing. A
reviewed baseline that needs to change goes through `record_ui_baselines.sh`, never through it.

Simulator discovery and clean-row lifecycle commands use the existing non-killing fixture
limits (300 seconds by default; boot readiness uses the existing 900-second boot limit).
Progress is initialized before discovery, with a named preflight event. A timed-out query
cannot resume its validator into erase or boot when the query later returns. Interrupt a run
started in its terminal with Ctrl-C; an interrupted timeline does not prove device shutdown.

`validate.sh --progress --out logs/validation/<unique-name>.md` writes a durable timeline
of fixed suite labels and verdicts; it never copies subprocess output or configuration into
that timeline. `validate.sh --status logs/validation/<unique-name>.md` reads it without
starting tests or probing devices. An interrupted or unfinished timeline is not a final verdict.
Use a new path for every progress-enabled attempt. `clear_validation_reports.sh` removes
report Markdown and progress sidecars after the readiness decision.

`capture_ui_guide.sh --out logs/<capture-directory>` keeps guide evidence ignored and accepts
either matrix device; the default tracked guide output remains iPad-only. Neither capture
route changes reviewed test baselines.

## Refresh when

Refresh after a test command, matrix, baseline policy, fixture ownership, or evidence boundary changes.
