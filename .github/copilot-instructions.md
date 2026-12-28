# Documentation instructions

Before changing a tracked file, read `docs/agent/README.md`, the applicable catalog entry, and the owning operational document. Refresh `docs/agent/` after every tracked-file change with `python3 wolkaraforever/tools/generate_agent_docs.py`. Update the applicable standalone user guide for user-visible changes. Do not make user documentation depend on agent documentation.

Never edit `platform/` directly. Keep generated reports, logs, captures, credentials, device identifiers, and compatibility observations out of Git. Keep reviewed source fixtures and UI baselines tracked.

Complete product QA locally before pushing. Fill in the PR Verification section with the
current head SHA, devices/modes, commands/results and risks. Automatic CI checks repository
and release integrity on `xcode-27`. Run manual validation only when explicitly requested.
Use `check_ci_metadata.py release` before publishing a source release.

Never run a raw device-layer command: no `xcrun simctl`, no `xcrun devicectl`, no `simctl`, no `devicectl`, no `killall`, no `pkill` against simulator, WebKit, SpringBoard or CoreSimulator processes, and no shutting down, erasing, rebooting or force-restarting anything that was not started by the run. Simulator and device work goes through `wolkaraforever/tools/` only, and "read-only" is not an exemption. If a script hangs, report it and stop; do not repair it by hand.

Never enroll, re-enroll or forget the developer-service pairing, and never do USB enrollment: do not run `tools/enroll.sh`, do not launch the app with `--prepare-authorization-import`, `--import-authorization-enrollment`, `--expected-device`, `--expected-enrollment-fingerprint` or `--forget-authorization-enrollment`, and do not edit or clear the Keychain enrollment, its marker or its reference. The enrollment is one-time device state; `install.sh` and `after_install.sh` never touch it. Leave the latest `origin/main` build installed and verified on the device.

Releases never carry an IPA: never attach a `.ipa` (or any other build artifact) to a GitHub release, and never dispatch or recreate an IPA release workflow. Users who want the unsigned External JIT package build their own from source.
