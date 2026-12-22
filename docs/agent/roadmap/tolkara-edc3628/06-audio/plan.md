# Activity 06 — Audio reconciliation

## Owner and isolation

One subagent in a vendor-merge worktree. Own only audio patches, `wolkaraforever/CoreAudio/`,
`wolkaraforever/Voice/`, and their tests. Do not modify AppKit/touch, runtime, launcher, or
packaging.

## Objective

Integrate Tolkara’s changed CoreAudio/AudioToolbox lifetime behavior while maintaining
WolkaraForever’s local output-device model and exactly one audio-session owner.

## Required reconciliation

- Rebuild `0005-coreaudio-keep-session`, `0016-audiotoolbox-keep-session`,
  `0037-gate-recurring-diagnostics`, and `0065-audio-answer-the-hal-from-a-model` against the
  changed upstream `Hardware.m` and `Output.m`.
- Retain `AudioSessionCoordinator` as the only production mutator of category, mode, active state,
  and preferred input. No adapted platform file or patch may acquire a second ownership path.
- Preserve resumable interruption, dictation, push-to-talk, and game-output-device behavior.
- Incorporate upstream callback-lifetime fixes where compatible; add focused regression coverage
  for every merged lifecycle edge.

## Tests

Run audio simulator, voice, audio-hardware/model tests, callback-lifetime tests, and the layer
gate’s audio-session-owner check. Perform physical microphone/game-audio validation only after
the simulator suite passes and report it separately.

## Exit criteria

All owned patches apply forward/reverse; no second session mutator exists; focused audio and voice
tests pass; physical evidence is either recorded or explicitly marked not run.
