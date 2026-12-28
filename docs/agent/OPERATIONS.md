# Operations

> Verified: 2026-11-21 · Source: `8375cbb` · Proof: project-owned tool scripts

## CI and release preparation

Complete product QA locally before pushing. Run the relevant focused checks and both
`simulator-full` lanes for a product candidate. Record the exact PR head SHA,
devices and modes, commands and results, and remaining risks in the PR's Verification
section. Update it after changes to the head. Keep generated reports and captures local.
Documentation-only changes can state why device QA does not apply.

Automatic repository checks run on `xcode-27` for PRs and pushes to `main`.
They check documentation, localization, layer and upstream integrity, tracked-file
policy and PR summary completeness. They do not execute product tests or verify the
truth of a QA summary. Reviewers verify the evidence. The separate
`Validate (manual)` workflow and the opt-in native job remain available only on an
explicit request to run them. The native job retains its existing check name for the
main ruleset and is skipped during automatic checks.

Before publishing a source release, fetch `origin/main` and tags, check out the clean
merged candidate, and confirm its tree matches the locally tested PR tree. Prepare
release notes in ignored `build/`, then run

```sh
python3 wolkaraforever/tools/check_ci_metadata.py release \
  --version v1.3.3 --previous v1.3.2 \
  --title 'v1.3.3 - Descriptive title' --notes build/release-notes.md
```

The preflight checks tag uniqueness locally and on `origin`, the changelog change,
descriptive title, release sections, contributor credit and links for PRs in commit
subjects. Review the notes for accuracy and any changes without PR numbers. Publish
only the source tag and notes after CI passes.
The published-release workflow checks the tag, source-only assets and notes again.
Its result arrives after publication, so run the preflight before creating the tag.

Run project-owned device and game operations only through `wolkaraforever/tools/`.

That sentence is a prohibition, not a summary. No `xcrun simctl`, `simctl`, `xctrace`,
`instruments`, `killall` or `pkill` against a simulator, WebKit, SpringBoard or
`com.apple.CoreSimulator.CoreSimulatorService` process, and no shutting down, erasing, rebooting or
restarting anything this run did not start - including "read-only" probes such as `simctl openurl`,
`simctl io screenshot` or `simctl listapps`. A script that hangs is reported with what it printed,
not repaired by hand and not routed around. `AGENTS.md` carries the same rule; it was broken on
2026-11-21 and is recorded here so it cannot be argued away.

Never enroll, re-enroll or forget the developer-service pairing, and never do USB enrollment: no
`tools/enroll.sh`, no `--prepare-authorization-import`, `--import-authorization-enrollment`,
`--expected-device`, `--expected-enrollment-fingerprint` or `--forget-authorization-enrollment`,
and no edit or delete of the Keychain enrollment, its marker or its reference. `install.sh` and
`after_install.sh` never enroll. A pairing failure is reported, not repaired by re-enrolling. The
iPad is always left running the latest `origin/main` build installed by `wolkaraforever/tools/install.sh`.
`check_layers.sh` fails if the layer or the app gains any way to forget or clear the enrollment, and
`tests/test_after_install.sh` proves no execution mode runs `tools/enroll.sh`.

Releases are source tags and release notes only. Never attach an `.ipa` (or any other build
artifact) to a release and never run an IPA release workflow; users who want the unsigned
External JIT package build their own from source with `package_altstore_ipa.sh`/`package_ipa.sh`.
`check_layers.sh` fails if a workflow attaches an IPA to a release.

| Task | Command |
| --- | --- |
| Prepare and validate assembly | `prepare.sh`, `apply.sh`, `overlay_map.sh`, `check_layers.sh`, `update_tolkara.sh --check`, `adopt.sh` |
| Configure a Mac or device | `install_prerequisites.sh --check`, `device_variables.sh --write`, `preflight.sh`, `setup_simulators.sh --apply`; `simulators.sh` is the resolution library every simulator suite uses, directly or through `test_wow_launcher_ui.sh` |
| Build and install | `install.sh` (`--build-only` compiles and signs without touching the device), `after_install.sh` (each mode's own step), `generate.sh`, `open_xcode.sh` |
| Run and observe | `run.sh sim\|device`, `launch.sh`, `pilot.sh`, `running_app.sh`, `device_matrix.sh` (the physical-iPad checks a Mac can drive alone) |
| Game data lifecycle | `push_game.sh`, `remove_game.sh` |
| Diagnostics and evidence | `device_log.sh`, `capture_gameplay_log.sh`, `capture_composer_states.sh`, `classify_external_jit.py`, `perf_sweep.py`, `validate.sh` (with `known_platform_failures.txt`) |
| Packaging | `package_ipa.sh`, `package_altstore_ipa.sh`, `verify_ipa.sh`, `verify_external_jit.sh`, `package_addon_zip.py` |
| Launcher UI baselines | `check_ui_policy.sh`, `record_ui_baselines.sh`, `test_launcher_matrix.sh`, `compare_ui_baselines.swift`; `capture_ui_guide.sh` redraws `docs/screenshots/ui-*.jpg` for the user guide (not a gate) |
| Documentation, assets and repository gates | `generate_agent_docs.py`, `check_agent_docs.sh`, `check_docs.sh`, `check_localization.py`, `check_origin.sh`, `make_wolkaraforever_icon.py` |
| Tests | `test_*.sh` beside the tools and `tests/test_*.sh` under them; `test_emulation.sh` runs the sweep |
| Cleanup | `clear_validation_reports.sh` |
| Legacy lifecycle-lease recovery | `recover_simulator_lease.sh --inspect <original-guard-log>`; explicitly quarantine with `--quarantine-legacy <original-guard-log>` only for the abandoned legacy run |
| Shared internals | `env.sh` (reads `local.env`), `xcrun_device_timeout.sh` (a bounded `devicectl` shim) |

Execution mode is decided by `TOLKARA_MODE` (`developer-service`, `local-signing`, or empty, which
leaves a development launch to the mode chooser; a plain launch of the shipped home always resolves
to the route its build carries). `install.sh` and the platform's run script accept the first two;
the mode chooser takes `external-jit` only in the `TolkaraDiagnostics` build, which is what
`package_ipa.sh` produces, and no post-install enrollment happens for it. [Build and run
WolkaraForever](../BUILDING.md) is the human guide.

The layer gate and prepare report resolve the committed subtree pin with `tolkara_pin.sh`,
not the mutable `upstream/main` ref. The resolver verifies vendor-tree identity; modern
two-parent imports also require matching parent and tree provenance. Fetching a newer upstream
ref does not change the checked-out vendor pin.

Never run or rerun a manual GitHub Actions workflow or job without a direct user request for
that run. Local validation, installation, merge and release requests do not imply permission.

For vendor updates, run `update_tolkara.sh --check` to fetch and compare without changing the
checkout. Import only on a clean, named integration branch in a dedicated worktree with
`update_tolkara.sh --commit <approved-SHA>`. It requires that exact upstream tip before the merge
and again before committing. The resulting vendor-only merge has the prior product commit and
actual upstream commit as its respective parents, and `HEAD:platform` equals the upstream root
tree. The `git-subtree-dir` and `git-subtree-split` trailers remain CI-compatible;
`tolkara-upstream-tree` records the exact tree. Run `check_layers.sh` separately, then reconcile
and test the layer in separate commits. Never squash the vendor merge.

Do not use raw device file operations. Do not uninstall or force-stop a user’s running app without explicit coordination. See [Installation](../INSTALLATION.md) for user-run setup.

## Physical iPad QA

Run from the repository root of the **exact candidate**. Before touching the iPad, check
`git status --short` and `git rev-parse HEAD`. Finish any simulator or other build using the
same prepared tree before starting device QA.

1. Inventory with `wolkaraforever/tools/device_variables.sh --list` if the target is unclear.
   Use the documented physical iPad; a paired but sleeping device may not be reachable.
2. Run `wolkaraforever/tools/preflight.sh` in the candidate checkout. Check each result,
   including the signing warning, not just the exit code. The layer tools load the ignored
   root `local.env` of **this checkout**; a fresh worktree does not inherit another checkout's
   file. If absent, first check the established device checkout on this Mac. Reuse its
   verified private device configuration locally without echoing it, overwriting an existing
   candidate config, or changing app identity. If the original file is gone, use the prior
   install or migration record to identify the destination bundle and preserved enrollment
   Keychain group. Cross-check the app and authorization extension against current local Xcode
   provisioning for this iPad. Before writing a private replacement, run `preflight.sh --require-app`
   with the verified settings and require the positive `app installed on the device` line; an
   unreadable catalogue can warn without failing. A provisioning profile that permits a
   wildcard Keychain group does not tell you which group the prior install used. If the identity
   cannot be verified, report what is missing rather than guessing.
   `device_variables.sh --write` populates only `DEVICE`. For first-time setup, follow
   [Installation](../INSTALLATION.md); keep the existing bundle ID and Keychain group for
   an update. A preflight warning about `DEVELOPMENT_TEAM` is still a signing prerequisite.
3. With the iPad available and no live game or update in progress, run the full device report:

   ```sh
   wolkaraforever/tools/validate.sh --full --device --progress --out logs/validation/ipad-device.md
   wolkaraforever/tools/validate.sh --status logs/validationchecks build and signing without
   installing. If no guest executable is configured, use
   `NATIVE_GUEST_SHIMS=GENERIC wolkaraforever/tools/install.sh --build-only` to check the
   generic iOS build. A fallback to the generic destination is not an on-device test.
  

   Choose a fresh report path per SHA and attempt. The first command also runs the normal
   validation rows; it is not a device-only shortcut. The device steps run `pilot.sh cycle`,
   read the log from that launch, then run `device_matrix.sh`. Do not run the matrix a second
   time merely to get its result. `install.sh --build-only` verifies signing only; it leaves
   the device untouched. Do not use a force flag to bypass the live-app/update guards.
4. Read the final report, not just the progress timeline. The matrix lists checks requiring
   human interaction, a controller, a microphone, or a running game separately. Use the
   [UI catalog](UI_CATALOG.md) and [Add-On Manager register](ADDON_MANAGER_ACTION_REGISTER.md)
   for the manual checklist. Record only checks actually observed, confirm with `pilot.sh state`
   and the documented launcher view that the normal launcher is running, and keep raw
   evidence and private identifiers local.

For local guide evidence, run the two matrix simulators sequentially:

```sh
SIMULATOR=ipad wolkaraforever/tools/capture_ui_guide.sh --out logs/validation/guide-ipad
SIMULATOR=iphone wolkaraforever/tools/capture_ui_guide.sh --out logs/validation/guide-iphone
```

`--out` requires a Git-ignored directory below `logs/` or `build/`. With no
arguments the tool regenerates the tracked guide set from the matrix iPad only.
These are fixture captures, not physical-iPad evidence. Keep real-device captures
local, without account, signing, pairing, or device details.

## Refresh when

Refresh after any tool interface, safety guard, command prerequisite, package, or device workflow changes.
