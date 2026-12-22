# Activity 05 — AppKit, touch, input, and display reconciliation

## Owner and isolation

One subagent in a vendor-merge worktree. Own AppKit/CoreGraphics/AKSupport patches, the six touch
overlay collisions, and their focused fixtures. Do not edit authorization/runtime, audio, profiles,
or packaging.

## Objective

Keep every existing iPad and Duo input contract while incorporating upstream’s newer touch,
camera, pointer, screen-scale, layer, dialog, and controller changes.

## Required reconciliation

1. Compare upstream `TouchCamera.h`, `TouchControls.{h,m}`, and
   `tests/test_touch_controls_app.m` with Wolkara equivalents line by line.
2. Change the generated overlay intent for `TouchCamera.h` through `overlay_map.sh`: it can no
   longer be an `add` once upstream owns the path. Preserve the API used by Wolkara’s camera and
   gamepad fixtures.
3. Merge upstream touch improvements only if all product contracts remain: direct touch,
   TouchPlay world gate, walk stick, camera gestures, pinch exclusion, keyboard, interface mode,
   controller/physical-mouse handoff, background cancellation, and modifier lifetime.
4. Rebuild affected patches `0009`, `0012`, `0013`, `0021`, `0023`, `0024`, `0028`–`0031`,
   `0045`–`0047`, `0054`, `0055`, `0059`, `0063`, `0064`, `0076`, `0077`, and `0079`–`0090`.
5. Keep upstream layer-replacement, pointer acceleration, text input, display scale, and alert
   work where it improves the same contract. Do not discard upstream behavior merely because the
   product overlays the file.

## Tests

Run AppKit content-view, translation simulator, touch-controls UI, touch-gamepad UI, controller
input, touch-contract wiring, mobile add-on, and both required launcher-matrix lanes. Use Device
Hub only after simulator success for live touch/controller claims.

## Exit criteria

Overlay map is regenerated; all owned patches apply; product touch behavior remains fully covered;
both required simulator lanes pass.
