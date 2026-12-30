# Build and run WolkaraForever

> Verified: 2026-11-21 · Source: `8375cbb`

This guide covers the mechanisms behind a WolkaraForever build: how the tree is assembled, the
three ways the runtime can execute an application, and the commands that build, install, run,
and package the app. Read [Install WolkaraForever](INSTALLATION.md) first if you only want the
supported install path.

Every command below runs from the repository root. The engine is vendored at `platform/` and is
never edited by hand; `wolkaraforever/tools/` is the layer that prepares and drives it.

## How a build is assembled

`wolkaraforever/tools/prepare.sh` produces `build/platform/`:

1. `git archive HEAD:platform` exports the vendored engine as committed, so `platform/` stays
   byte-identical to upstream.
2. `wolkaraforever/tools/apply.sh` applies `wolkaraforever/patches/*.patch` and then copies the
   layer's files into the paths the engine's own build expects (`wolkaraforever/overlay.map`).
3. The engine's project generator runs **after** the overlay, so layer files that arrive with
   the overlay are compiled rather than silently resolved to nil at runtime.

The simulator suites that build their own fixture app (the touch, voice, controller, launcher
pages and add-on hub suites) run `prepare.sh` with `WOLKARA_PREPARE_REUSE=1`, which keeps an existing
`build/platform/` when nothing it is made from has changed (the committed `platform/`, every file
of ours outside it, the local signing values and the generator's environment), so a second suite
does not rebuild an identical tree. Builds, installs and packages never set it and always start
from a fresh tree.

`build/platform/` is ignored output and can be deleted at any time. Because the layer half comes
from the working tree, `prepare.sh` says so out loud when the tree is dirty; `validate.sh` refuses
to produce evidence on a dirty tree.

A command sequence, therefore, is always "prepare, then run the engine's own script on the
prepared tree". The wrappers in `wolkaraforever/tools/` do exactly that, which is why the engine
scripts under `build/platform/tools/` are never called directly for a normal build.

## Updating the vendored Tolkara source (maintainers)

`wolkaraforever/tools/update_tolkara.sh --check` fetches the configured Tolkara branch and
reports the tip, vendor trees, reachability, and changed-file summary without changing the
checkout. For an approved import, use a clean, dedicated integration branch and pass the
reviewed commit explicitly: `wolkaraforever/tools/update_tolkara.sh --commit <approved-SHA>`.
It refuses dirty checkouts, a different upstream tip, or a tip that moves before commit.
`check_layers.sh` verifies the committed vendor pin independently of the fetched upstream tip;
fetching newer upstream does not change the selected engine or its validation target.

The import is a normal two-parent commit: the first parent is the prior product commit, the
second is the actual Tolkara commit. The importer verifies that only `platform/` changed and its
Git tree is exactly the second parent's root tree. The merge records the upstream commit and
tree for verification; do not squash it. Reconcile patches and overlays separately and run the
layer and behavior gates before integrating it into a release. The importer does not build,
install, or publish anything.

## Execution modes

The runtime can start an application's code in one of three ways. The mode is a device-side
choice stored by the app; a build can preselect it with `TOLKARA_MODE` in `local.env`, and a
development launch can override it for one run with `--execution-mode=`.

| Mode | What it needs | Where the code executes |
| --- | --- | --- |
| Developer service | Developer Mode, plus the one-time enrollment already stored on the iPad (never created, replaced or forgotten by an install or an agent) | The developer service's arena; the service detaches before any application code runs |
| Local signing | A page container derived from the application's code pages, signed with your own developer identity on a Mac, copied to the app's `Documents/LocalSigning/` | A signed page container (`SignedImage`) |
| External JIT | A JIT enabler that attaches at launch, prepares memory, and detaches again | The `DebuggerArena`; the runtime refuses guest entry while anything is still attached |

Before starting the game, Developer service proves that every byte of its reserved arena is zero.
It reads each region back over the debug wire in hex-encoded chunks and rejects any nonzero byte;
only after all of them pass does it write one zero byte at the start of each 16 KiB page and read
that back. A short, nonzero, or failed read stops preparation before the first page write.

Which build offers which mode:

| Build | Developer service | Local signing | External JIT |
| --- | --- | --- | --- |
| `Tolkara` (the app `install.sh` builds) | Yes | Yes | Shown as unavailable: not included in this build |
| `TolkaraDiagnostics` (the unsigned `.ipa`) | Shown as unavailable | Yes | Yes |

A launch starts the game the way the build was made: `install.sh` builds `Tolkara`, which starts
through the **Developer service**, and the unsigned package is built with **External JIT**
preselected. The route is stored on first use, so later launches do not ask, and the shipped home page
has no chooser. `TOLKARA_MODE` in `local.env` is what a build carries; a development launch can
override it for one run with `--execution-mode=`. The chooser and the library's **Execution Mode**
button belong to the development screens (`TolkaraDiagnostics` with a non-plain launch), not to the
app a user installs.

Each mode's own setup, and what to do when it is not ready, is in
[Install WolkaraForever](INSTALLATION.md) and in
[Use WolkaraForever](USING_WOLKARAFOREVER.md). Two limits are worth knowing before choosing:

- Local signing needs a container that matches the executable. A container built from the
  on-disk code is valid only for an application that does not rewrite its own code at launch;
  where it does, the container must come from a capture of the final code pages
  (`TOLKARA_CAPTURE`), which the tooling cannot produce for every application. A container that
  does not match stops the launch before more application code runs, and
  `Documents/native-guest.log` says why (`[signed-image] FATAL …`).
- External JIT needs the enabler at every launch and refuses guest entry while any debugger
  remains attached. It is a diagnostics route, not the supported integrated one.

## Build and install the app

```sh
cp local.env.example local.env     # once: DEVELOPMENT_TEAM, TOLKARA_BUNDLE_ID
wolkaraforever/tools/install.sh
```

`install.sh` runs six numbered stages and stops on the first failure:

0. **Guard** — refuses to install while the app or the game is running. Replacing the app
   underneath a live client corrupted its update index once; `--replace-running` stops it
   cleanly first, and `--force-kill` is the explicit escalation that is never implied.
1. **Prepare** — `wolkaraforever/tools/prepare.sh`.
2. **Build** — the engine's own `install.sh` on the prepared tree, which builds and signs our
   code only, then installs it. The wrapper relays a periodic line from the platform build log
   while Xcode works; it never kills a slow build. `--build-only` stops here and never touches
   the device, so a compile error costs nothing; with no iPad attached it builds for the generic
   iOS destination.
3. **After the install** — decided by `TOLKARA_MODE`
   (`wolkaraforever/tools/after_install.sh`): Developer service does not enroll (its one-time
   enrollment is device state that no install, script or agent creates, replaces or forgets);
   Local signing checks that the page container for this build's executable is on the device;
   External JIT does nothing, because its enabler acts at launch.
4. **Verify** — the device is asked to list the bundle.
5. **Return to the launcher** — the app is relaunched plainly, so an install never leaves a
   development status screen up.

Every build this toolchain produces carries this Mac's public trust roots, because the game
validates Battle.net's certificate against them and refuses every login without them
(`BLZ51900003`). `install.sh` and the `.ipa` packaging both refuse `TOLKARA_SYSTEM_ROOTS=NO`.

Installing replaces the app under the same bundle ID and keeps its data, so updating is the same
command again with the same `local.env`.

## Run it

```sh
wolkaraforever/tools/launch.sh              # the launcher, so its own checks run
wolkaraforever/tools/launch.sh --restart    # stop a running session cleanly first
wolkaraforever/tools/pilot.sh state         # what the device is doing right now
wolkaraforever/tools/pilot.sh cycle         # state, install, launch, wait, view
wolkaraforever/tools/device_log.sh          # Documents/native-guest.log
```

`launch.sh` refuses to launch while the app is already running rather than replacing the process,
and it records the newest client error file before launching so the run can be judged afterwards.
`--restart` sends SIGTERM and waits 20 seconds, then escalates to SIGKILL and waits again, so a
session that does not act on SIGTERM still closes its stores first where it can.

`pilot.sh` is the scripted version of the same loop and is deliberately willing to refuse:
`state`, `stop`, `install`, `launch`, `game`, `wait`, `view`, `crash`, `log`, `leave`, `return`,
`restore`, `selftest`, `controls`, `cycle`. Every command that launches records baselines first, so
"did it fail?" is answered by comparison — a new file in `Documents/World of Warcraft/_forever_/Errors/`
or a new crash report means the launch failed.

## Run in the simulator

```sh
wolkaraforever/tools/run.sh sim                       # loader diagnostics
SIMULATOR=iphone wolkaraforever/tools/run.sh sim
TOLKARA_MODE=local-signing wolkaraforever/tools/run.sh sim
wolkaraforever/tools/run.sh device                    # the same loop on the iPad
```

`run.sh` prepares the tree and runs the engine's own run script, which builds the
`TolkaraDiagnostics` scheme, installs it, launches it, and captures console and crash logs.
Simulator runs resolve the device through `wolkaraforever/tools/simulators.sh`, so only the two
matrix simulators are accepted; `SIMULATOR=` cannot widen the matrix.

The engine's run script accepts an empty, `developer-service`, or `local-signing` `TOLKARA_MODE`.
External JIT is never passed to it: that route needs an enabler, not a simulator.

For a clean background-pacing test, the maintainer can opt in to an erase of one
already shut-down matrix simulator by passing its exact UDID:

```sh
wolkaraforever/tools/test_background_pacing_sim.sh --reset-simulator "<matrix-UDID>"
```

This erases all apps, data and settings on the selected simulator. The script
refuses aliases, non-matrix simulators and simulators that are not shut down.
It builds the fixture before erasing, runs it after boot, and shuts down the
simulator it started. Without the flag it does not erase. Run suites serially.

Steam is not part of WolkaraForever. Steam Cloud synchronization,
`--steam-cloud-sync`, Steam download profiles and Steam profile packaging are
disabled; the product packages and exposes only the Forever profile.

## Build in Xcode

```sh
wolkaraforever/tools/open_xcode.sh          # prepare, generate, open build/platform/Tolkara.xcodeproj
wolkaraforever/tools/generate.sh            # generate only
```

For a support investigation of host lifecycle or memory-warning failures, add
`--host-lifetime-diagnostics` to the Xcode scheme's launch arguments. It writes the opt-in,
host-only `host-lifetime-diagnostics.log` in Documents; it does not inspect guest memory or alter
execution. Remove the argument after collecting the requested log.

The project is generated disposable output — `generate.sh` rewrites it, so keep personal settings
in `local.env`. An Xcode build of the `Tolkara` scheme carries the generic compatibility libraries
(the same as `NATIVE_GUEST_SHIMS=GENERIC`), and its scheme starts the app without Xcode's
debugger, which must not stay attached to a game.

## Build the unsigned External JIT IPA

```sh
wolkaraforever/tools/package_altstore_ipa.sh            # verify, then build/ipa/wolkaraforever-unsigned.ipa
wolkaraforever/tools/package_ipa.sh [output.ipa]        # the engine's own packaging script
wolkaraforever/tools/verify_ipa.sh <ipa> [report]       # check one before it is sideloaded
```

The `.ipa` is `TolkaraDiagnostics`, built generic (one adapter per translated framework, no
particular application), unsigned, and with External JIT preselected. Only our own code goes in:
no application code, no signing team, no provisioning profile. It carries everything a source
build carries, including this Mac's public root certificates: the game validates Battle.net's
certificate against macOS's system roots, so a package without them cannot log in in any mode.
`package_ipa.sh` requires the source-build roots and `verify_ipa.sh` refuses a package with no root
list. The package includes only the released Forever profile, never local development profiles. Your
sideloading tool — or a JIT enabler it installs — signs the app with your own Apple ID and
provides the memory that External JIT needs.

`package_altstore_ipa.sh` refuses a dirty source tree and verifies the result before reporting
success; its default output is `build/ipa/wolkaraforever-unsigned.ipa`. The package is yours to
build locally: a release carries source only and never an `.ipa`, and nothing is built or published
for a tag. Both wrappers resolve a relative output path from the repository root, so
`build/ipa/wolkaraforever-unsigned.ipa` survives the next `prepare.sh`. `package_ipa.sh` on its own
keeps the engine packager's default name, `Tolkara-unsigned.ipa`, in the repository root.

The app inside is `TolkaraDiagnostics.app` with External JIT preselected, and it appears on the
device as **Tolkara**. [Install the unsigned External JIT app](SIDELOADING.md) is the page a user
follows once they have the package: what the build can and cannot do, signing with their own Apple
ID, the JIT enabler each launch needs, and the failures worth recognising.

## Test devices

| Device | Kind | Requirement |
| --- | --- | --- |
| iPhone Duo | simulator | required for every change |
| iPad Pro 13-inch (M5) | simulator | required for every change |
| iPad Pro 12.9-inch (5th generation) | physical iPad | welcome, recorded, never a release blocker |

`wolkaraforever/tools/setup_simulators.sh --apply` creates at most those two simulators and never
deletes one. Do not create a simulator, and do not substitute a nearby device: a suite that cannot
find its matrix device fails and says so. A simulator result is not evidence about physical Metal,
authorization, or performance; say which device ran when you report a result.

## Run the suites

`wolkaraforever/tools/test_host_presentation_sim.sh` builds the unsigned generic simulator app,
checks its compatibility adapters, builder public roots and Forever-only profile, and
exercises its actual startup/progress, failure diagnostics and closing windows. It uses a
simulator-only self-test that returns before normal library or guest preparation. The public
startup page uses an empty temporary library and refuses provider updates. The fixture checks
English/default text with the countdown exit and German/largest text with the Close action;
each process must report its assertions and the shipping cleanup notification. It is included
in `validate.sh --group simulator-full`. It does not sign, package or run on a physical device.
For these two presentation checks alone, select `--group simulator-presentation` with
`SIMULATOR=iphone` or `SIMULATOR=ipad`; the same explicit `--clean-simulator <original-UUID>`
option is supported. A focused pass does not replace the complete matrix.
For repeated checks on a frozen source tree, `WOLKARA_PREPARE_REUSE=1` retains a prepared tree
only when its source and configuration fingerprint matches. Use one preparing consumer at a time.
`--group simulator-translation-addons` also supports that explicit clean-slot option for
isolating an adapter or offline Add-on Hub failure on an original matrix device.

`wolkaraforever/tools/validate.sh` runs local suites and writes an ignored report. Use
`--group mac` for host checks and `SIMULATOR=iphone` or `SIMULATOR=ipad` with
`--group simulator-full` for every deterministic simulator row on one matrix device. Run
preparing consumers serially. `--full` includes slow suites; `--device` is a separate physical
operation and cannot be combined with `simulator-full`.

For explicitly authorized clean runs, add `--clean-simulator <original-UUID>`. This erases the
selected simulator before each fixture, refuses an already running or leased slot, and verifies
shutdown afterward. Startup failure blocks later rows. Erase or boot failure retains the
lifecycle lease without assuming ownership; failed cleanup also retains it. Do not remove
leases, substitute another slot or reset an inherited session to bypass a refusal;
report the blocker for owner recovery. A timeout retains the lease and leaves possibly running
work untouched.

For a known abandoned legacy lifecycle lease, inspect its original refusal with
`wolkaraforever/tools/recover_simulator_lease.sh --inspect logs/<original-guard.log>`.
The explicit `--quarantine-legacy` mode preserves that empty legacy directory after verifying
the same original slot is Shutdown. An old UI lease is also preserved only when its recorded
owner process is confirmed gone. Active or unverifiable owners, managed lifecycle leases,
newer records and symlink leases are refused. No simulator lifecycle operation is performed. A normal validation run
continues to refuse existing leases; never remove one by hand.

Add `--progress --out logs/validation/<unique-name>.md` for a durable timeline. Read it with
`wolkaraforever/tools/validate.sh --status logs/validation/<unique-name>.md`. The timeline keeps
suite labels and verdicts, not subprocess output. An unfinished timeline is not a pass. Each
progress-enabled attempt requires a new output path. The timeline starts before simulator
discovery. Discovery and clean lifecycle steps use the existing fixture deadlines (normally
300 seconds; boot readiness 900 seconds) and name the operation before waiting. A discovery
timeout ends that attempt before erase or boot, even if the delayed query later returns.
Ctrl-C interrupts a run started in its terminal; the interrupted verdict is not shutdown proof.

`capture_ui_guide.sh --out logs/<capture-directory>` stores guide evidence locally on either
matrix device. Without `--out`, the command updates the tracked iPad guide pictures. Guide
captures do not replace assertion or reviewed-baseline tests.

Never run or rerun a manual GitHub Actions workflow or job unless the user directly requests
that run. A local validation, install, merge or release request does not authorize a manual run.
Normal pull-request and main automation checks repository integrity on `xcode-27`.
Complete product QA locally before pushing and record the candidate SHA, devices, commands,
results and risks in the PR. The separate validation workflow remains manual. Physical iPad
rows are local only. Before publishing a source tag, check the clean merged candidate and
prepared notes with `python3 wolkaraforever/tools/check_ci_metadata.py release`.
Supply `--version`, `--previous`, `--title` and `--notes` with the proposed values.

## Troubleshooting

| Problem | What to do |
| --- | --- |
| `prepare.sh` says the tree is dirty | Expected while developing; commit before producing evidence. |
| `install.sh` refuses to replace the app | Something is running. Stop it from the app, or use `--replace-running`. |
| The build fails and nothing reached the iPad | Rerun with `--build-only` and read `build/platform/logs/install-*.log`. |
| Developer service is "not ready" | The app reports what failed in `Documents/local-game-setup.txt`. Enrollment is one-time device state: never run `tools/enroll.sh` (no USB enrollment) and never edit or clear the enrollment, its marker or its reference. Report the exact failure with the log. |
| The app says a page container is missing | Build with `TOLKARA_MODE=local-signing`, or copy the container for this executable's SHA-256 into `Documents/LocalSigning/`. |
| The app says External JIT is unavailable | That is the `Tolkara` build. External JIT is offered by the unsigned `TolkaraDiagnostics` `.ipa`. |
| A simulator suite fails with `time limit: '…'` | That step (a compile, a boot, an install or a launch) hung, and the suite failed there rather than wait for ever. Nothing is killed: the message gives the hung process's pid, and it is left running for you to deal with (a hang is reported, never repaired). Rerun; a first boot and a compile get 15 minutes (`FIXTURE_COMPILE_LIMIT` for the compile), launching a fixture and checking that it is not already running `FIXTURE_LAUNCH_LIMIT` (300 by default), every other step `FIXTURE_STEP_LIMIT` seconds (300 by default). |
| A simulator suite fails with `fixture: … is already running on this simulator (pid …)` | A copy of that test app is still running, perhaps from a `--stay` session or an earlier run that hit its time limit. The suite leaves a running app alone rather than end it: quit it yourself, then run the suite again. |
| A `devicectl` call hangs | Lock the iPad, unlock it, confirm trust and Developer Mode, then rerun `wolkaraforever/tools/preflight.sh`. |

Read [Compatibility](../COMPATIBILITY.md) for the support boundary, and
[Security](../SECURITY.md) to report a vulnerability.
