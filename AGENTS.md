# Repository Guidelines

## Repository governance

- `main` is the integration branch. Work on one short-lived, single-purpose branch and open a
  pull request; do not force-push a shared branch.
- Rebase on current `main`, require review, resolve every conversation, and run the relevant
  checks before merge.
- Never run or rerun a manual GitHub Actions workflow or job unless the user directly requests that run.
  A local validation, install, merge, or release request is not that authorization.
- Squash ordinary pull requests. A merge commit is reserved for an intentional integration
  branch. Do not mix upstream ingestion, product behavior, documentation-only work, and
  formatting cleanup in one pull request.
- A change carries its narrowest relevant test and documentation when behavior changes. Report
  the command, source SHA, device/mode (when applicable), and result in the PR; generated
  validation output is local-only and never committed.
- Complete product QA locally before pushing. Fill in the PR Verification section with the
  current head SHA, devices/modes, commands/results and risks. Update it when the head changes.
  Automatic CI checks repository integrity on `xcode-27`; product tests remain opt-in
  manual workflows. Reviewers verify the accuracy of the QA summary.
- Before a source release, run the `check_ci_metadata.py release` preflight on the clean
  merged candidate. Follow the title, PR links and contributor format in the operations guide.
- `platform/`, execution/security code, device tools, release automation, and repository
  policy require maintainer review. See `.github/CODEOWNERS`.

## Never touch the device layer by hand (standing rule, 2026-11-21)

Every line below was already violated on this machine, and each violation is why the rule is
written here instead of left to judgement. These are prohibitions, not preferences.

- **No raw `xcrun simctl`, `xcrun devicectl`, `simctl`, `devicectl`, `xctrace` or `instruments`.**
  Simulator and device work goes through `wolkaraforever/tools/` - `simulators.sh`, `pilot.sh`,
  `install.sh`, `launch.sh`, `run.sh`, `validate.sh`, `check_ui_policy.sh` and the `test_*.sh`
  suites - and never through the commands those scripts call internals of. "Read-only" is not an
  exemption: opening a page in a simulator's Safari, taking a screenshot, listing apps or reading
  a lock state is an operation on the user's device layer like any other.
- **Never kill, restart, reset or boot anything you did not start.** No `killall` of
  `com.apple.CoreSimulator.CoreSimulatorService`, no `pkill` of simulator, WebKit, SpringBoard or
  `devicectl` processes, no `simctl shutdown`/`erase`/`boot`, no simulator reboot, no `kill -9` of
  a hung Apple service. If one of those is the remedy, that is the user's decision and their hands.
- **A hang is reported, never repaired.** If a project script wedges, prints nothing, or leaves
  the terminal silent, stop and say which script, what it printed and what the last command was.
  Do not substitute `ps`, `pkill`, probes or experiments to unstick it, and do not route around it.
- **No invented execution mechanisms.** Shell work stays in the terminal, in the project's own
  scripts. No VS Code tasks, no `create_and_run_task`, no ad-hoc daemons, no wrappers invented for
  the occasion.
- **Do not reinterpret a rule you were given.** "Never run anything on my root volume" bans the
  behaviour; redirecting `TMPDIR` to another disk does not make the behaviour acceptable.
- **Do not escalate after breaking something.** Damage done by a stray command is not a licence
  for a bigger command. Report the breakage and stop.

## Never enroll, re-enroll or forget the developer service (standing rule, 2026-12-21)

The one-time developer-service enrollment is device state in the app's device-only Keychain (with
its marker and reference in the app's UserDefaults). It is not part of an install, and no agent
creates, replaces, forgets or deletes it. These are prohibitions, not preferences.

- **No USB enrollment.** Never run `tools/enroll.sh` (in `platform/` or the prepared tree) and
  never launch the app with `--prepare-authorization-import`, `--import-authorization-enrollment`,
  `--expected-device`, `--expected-enrollment-fingerprint` or
  `--forget-authorization-enrollment`. `install.sh`, `after_install.sh` and no other project
  script enrolls a device or removes an enrollment.
- **Never edit or clear the stored enrollment.** Do not delete the Keychain record, the
  `TKEnrolledDeviceIdentifier` marker or the enrollment reference.
- **A pairing failure is reported, never "fixed" by re-enrolling.** Read
  `Documents/local-game-setup.txt` and the app log, report the exact failure and stop.
- **Leave the latest version installed.** The iPad runs the latest `origin/main` (`v1.0.26` or
  newer) built by `wolkaraforever/tools/install.sh`; verify the installed launcher afterwards and
  never leave a diagnostic, older, or forgotten-enrollment build installed.
- **The gate enforces it.** `wolkaraforever/tools/check_layers.sh` fails if the layer or the app
  gains any way to forget or clear the enrollment, and `tests/test_after_install.sh` proves no
  execution mode runs `tools/enroll.sh`.

## Project Structure & Module Organization

- `platform/runtime/`: Mach-O loading, guest memory, native execution (Developer service arena, Local signing page container `SignedImage`, or External JIT arena `DebuggerArena`), carried libraries (`GuestLink`), runtime stubs (`GuestStubs`), interpreter diagnostics.
- `platform/translation/`: macOS API adapters (AppKit input/windowing, Metal shader handling, audio, Security).
- `platform/authorization/`: Developer service: bundled pairing, transport, tunnel extension and memory-preparation protocol.
- `platform/launcher/`: the iPad app; `platform/management/`: Tolkara Management, the Mac setup app; `platform/profiles/`, `platform/support/`: the application-profile format and shared support code.
- `platform/tests/`: the engine's C, Objective-C, Swift and Python tests; `platform/testguest/`: the synthetic guest fixture.
- `addons/`: the bundled WoW add-on source (`WolkaraRoue`). `profiles/`: product-owned profile data, plus one helper script that merges a Mac add-on folder into the selected game container.
- `wolkaraforever/tools/`: the layer's scripts - prepare, the gate, and the wrappers that run the platform's own build, install, run and test scripts against the prepared tree. The platform's own tools are `platform/tools/` and run inside that tree. `docs/` is user-facing; `docs/agent/` is the operational reference for agents and contributors.
- `platform/`: upstream Tolkara, vendored byte-identical to the committed subtree pin and never edited by hand; `wolkaraforever/`: our layer above it. `upstream/main` may advance beyond that pin. Start at `docs/agent/README.md`.
- `build/` and `logs/` are ignored outputs. Third-party applications and assets are never committed.
  Validation reports, simulator logs, device captures and temporary support bundles exist only to
  decide whether a PR or release may proceed; remove them after that decision with
  `wolkaraforever/tools/clear_validation_reports.sh`. Do not attach or link them from a PR,
  release, changelog, or repository document. Reviewed UI baselines and source fixtures are the
  exception: they are deliberate source assets, not generated validation output.
- `docs/agent/REPOSITORY_MAP.md`: canonical map of engine, layer modules, patches, overlays,
  scripts, tests, and WolkaraForever enhancements. Read it before a cross-cutting change.
- `docs/agent/OPERATIONS.md`: the project-owned tool surface, which tool owns which operation,
  and the rule that device and game operations go through `wolkaraforever/tools/`. Branching,
  review, release and evidence policy live in this file and `docs/agent/TESTING.md`.
- Before every tracked-file change, read the applicable catalog entry. Afterward, refresh the
  catalog with `python3 wolkaraforever/tools/generate_agent_docs.py`, update the applicable
  standalone human guide when behavior changes, and run `check_agent_docs.sh` plus `check_docs.sh`.

## Build, Test, and Development Commands

Requires Xcode, XcodeGen and Python 3. Personal settings (team, bundle ID, device) live in ignored `local.env`; see `local.env.example` and `docs/INSTALLATION.md`.

```sh
# Ours: each prepares build/platform, then runs the platform's own script on it.
wolkaraforever/tools/prepare.sh        # platform/ -> build/platform/, patched and overlaid
wolkaraforever/tools/check_layers.sh   # the gate for the whole split
wolkaraforever/tools/update_tolkara.sh --check   # is platform/ the most current Tolkara
wolkaraforever/tools/check_docs.sh     # every fork doc link and image resolves
wolkaraforever/tools/install_prerequisites.sh --check   # Mac prerequisites (report only)
wolkaraforever/tools/device_variables.sh --write        # DEVICE from the attached iPad (USB or network)
wolkaraforever/tools/preflight.sh                       # read-only: is Mac/device/app ready?
wolkaraforever/tools/test_emulation.sh # sanitizer regression suite on the Mac, then ours
wolkaraforever/tools/test_translation_sim.sh   # the UIKit-backed adapters' tests, run in the simulator
wolkaraforever/tools/run.sh sim            # loader diagnostics in the simulator (TolkaraDiagnostics scheme)
SIMULATOR=iphone wolkaraforever/tools/run.sh sim   # the same on the matrix iPhone
TOLKARA_MODE=local-signing wolkaraforever/tools/run.sh sim   # Local signing: first initializer of testguest (or GUEST_EXE) from an ad-hoc page container
wolkaraforever/tools/run.sh device         # the same build-install-launch-collect loop on the iPad
wolkaraforever/tools/install.sh            # build, sign, install, take the mode's own post-install step, return to the launcher
wolkaraforever/tools/install.sh --build-only   # compile and sign only; the device is untouched and no iPad is needed
wolkaraforever/tools/launch.sh             # launch the launcher; refuses while a session is live (--restart stops it first)
wolkaraforever/tools/pilot.sh state|cycle  # device state, and state -> install -> launch -> wait -> view
wolkaraforever/tools/open_xcode.sh         # prepare, generate and open the disposable Xcode project
wolkaraforever/tools/push_game.sh --source "/Applications/World of Warcraft"   # copy the Mac game to the iPad
NATIVE_GUEST_SHIMS=GENERIC wolkaraforever/tools/install.sh   # build for no particular application: one adapter per translation/<Framework>/
wolkaraforever/tools/package_altstore_ipa.sh   # unsigned generic TolkaraDiagnostics .ipa for External JIT, verified (build/ipa/)
wolkaraforever/tools/package_ipa.sh        # the same build through the platform's own packaging script
wolkaraforever/tools/verify_ipa.sh <ipa>   # prove an .ipa is the unsigned External JIT package, with the build's public roots and no signing team, before sideloading
wolkaraforever/tools/make_wolkaraforever_icon.py  # redraw the app icon at every size and appearance (needs Google Chrome)
wolkaraforever/tools/capture_ui_guide.sh  # redraw docs/screenshots/ui-*.jpg from the launcher fixture (matrix iPad)

# The platform's own tools, run inside the prepared tree after prepare.sh.
build/platform/tools/probe_guest.sh "/path/to/Executable"   # inspect an unchanged executable
python3 build/platform/tools/probe_captured_shaders.py   # compile every shader library a game left on the iPad with the iPad's own Metal (no app code runs)
python3 build/platform/tools/build_signed_container.py   # build and sign the Local signing page container for GUEST_EXE
```

Device installs replace the app under the same bundle ID and keep its data. `docs/BUILDING.md` is
the human guide to this surface: the prepare model, which build offers which execution mode, and
what each command does.

## Coding Style & Naming Conventions

Four-space indentation in source files, two spaces in YAML; match surrounding conventions without unrelated reformatting. Preserve module prefixes such as `gm_`, `AK` and `TK`. Tests are named `test_*.{c,m,swift,py}`. Compiler warnings are errors in the regression scripts.

## Testing Guidelines

Standalone native executables and Python `unittest`, with ASan/UBSan where configured. Add focused coverage for memory bounds, malformed modules, protocol failures and adapter behavior. Simulator success does not prove physical Metal or authorization behavior; record device results in `COMPATIBILITY.md`.

Before a pull request is ready, run `wolkaraforever/tools/check_layers.sh` for layer or
platform-facing changes, `wolkaraforever/tools/check_docs.sh` for documentation, and the
focused suite that owns the changed behavior. `validate.sh` writes an ignored local report;
physical claims require the installed build, device, iPadOS, client build, and execution mode.

## Test devices

**The two simulators are the requirement; the iPad is nice to have.** Every change is
measured on both matrix simulators, and a result from any other device is not evidence.
A run on the physical iPad is welcome, recorded when it happens, and never blocks a
release:

1. **iPhone Duo** — simulator. Required.
2. **iPad Pro 13-inch (M5)** — simulator. Required.
3. **iPad Pro 12.9-inch (5th generation)** — the physical iPad, nice to have, reached
   through `wolkaraforever/tools/` (never raw `devicectl`).

Do not create a simulator. `wolkaraforever/tools/setup_simulators.sh --apply` creates at most
those two simulators and never deletes one. Every suite resolves its device through
`wolkaraforever/tools/simulators.sh`, which refuses anything off this list rather than
substituting the nearest iPad or iPhone, so `SIMULATOR=` cannot widen the matrix either.
For explicitly requested physical QA, follow the
[physical iPad runbook](docs/agent/OPERATIONS.md#physical-ipad-qa) on the exact candidate
checkout. Check that checkout's private configuration and run project preflight; an absent
`local.env` in a disposable worktree does not establish that the host or device is unconfigured.
When a result is reported, name which device ran; a fixture pass with no device name is
a sentence nobody can check. A missing iPad run is not a failed run — say "simulators
only" plainly, and never present a simulator result as a physical one. Adding a fourth
device is a decision for the maintainer, not a local convenience.

## Runtime & Security Constraints

No game-code reverse engineering, binary patches, debugger attachment after
entry, input automation or integrity workarounds. That ban is about the
application, not about our own work. Building, running, testing and
automating *this project* is expected and encouraged: the simulator fixtures, the device matrix,
`pilot.sh`, the in-app self-tests in `wolkaraforever/Shell/SelfTest.m`, and any script that helps. What
is forbidden is automating the *application* - bots, trainers, macros that play it, reading or
changing its memory beyond loading it, and workarounds for its integrity, licence or anti-cheat
checks. A test that feeds WolkaraForever's own input router or dictation a synthetic event is our code
testing itself; a macro that presses buttons in the game is not.

## How to work here (standing instruction, 2026-10-17)

Iterate until the work is finished: implemented, built, installed, and tested on the device where
the device is the test. Do not hand back a partial result and do not stop to ask when the answer
is to keep going. Ask only when a decision is genuinely the user's - scope, product behaviour, or
anything that touches their data or their device in a way they must agree to.

Three rules learned the hard way, all of them by being wrong first:

- Never report a finding without having measured it. "The tap delivers nothing" was a check that
  asked 60 milliseconds after the session opened; the tap was fine.
- Never report a fix without the evidence that it works. The check that found the fault is the
  check that has to pass afterwards, on the device.
- For live launcher, add-on, controller, or input UI claims, use Device Hub to exercise the
  installed iPad build. Source tests, simulator fixtures, screenshots, and logs do not replace
  the relevant Device Hub interaction.
- Leave the device in no state other than the normal home screen, with the app running. Any
  operation against the app that leaves anything else up is a failure, whatever its verdict said.
- Use `wolkaraforever/tools/` for every WolkaraForever game install, update, launch, stop,
  log capture, and device check. Do not substitute raw `devicectl` game-file operations: the
  scripts inspect active writes, preserve the game store, and record baselines before verdicts.

The original executable is never modified: it is imported as hash-verified data and never patched or re-signed. Three execution modes exist and each user chooses one. **Developer service** never signs application code: the iPad's developer service prepares memory and detaches before any application code runs. **External JIT** (TolkaraDiagnostics only) never signs application code either: a JIT enabler (the user's sideloading tool, or one such as StikDebug) attaches at launch and prepares memory; the runtime asks it to detach and refuses guest entry while any debugger is attached or the arena is not executable. **Local signing** signs only a page container derived locally from the application's final code pages, with the user's own developer identity; containers and captures stay in ignored build output or on the user's device and are never committed. Otherwise sign only our runtime and helpers. Users build Tolkara themselves; docs present that first. A release is a source tag and release notes only: no workflow, maintainer or agent attaches an IPA (unsigned or otherwise) to a release or publishes a prebuilt app for a tag. Users who want the External JIT `.ipa` package their own from source with `wolkaraforever/tools/package_altstore_ipa.sh` or `package_ipa.sh`; those scripts carry this Mac's public root certificates, because the game validates Battle.net's certificate against them and refuses every login without them (`TOLKARA_SYSTEM_ROOTS=YES`; the packaging and verification scripts refuse a package that omits them), and `verify_ipa.sh` checks the result. Runtime stubs for unresolved imports only where no build-time analysis covered them: in generic builds and for carried libraries' imports; in a build for one executable, that executable's unresolved imports fail. No application-memory inspection beyond loading and verifying the image, no automation or integrity-check workarounds. Keep credentials, signing teams, device identifiers and pairing records out of commits and logs. Never attach an external debugger after guest entry. Do not uninstall the app from a user's device without coordination.
