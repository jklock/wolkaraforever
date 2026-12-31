#!/bin/bash
# The game's sound with and without iOS's HAL (patch 0065, WolkaraForeverAudioAvoidHAL), in the matrix simulator:
#   - the CoreAudio adapter's property API and the game's own HAL calls (tests/test_audio_hardware.m, the platform's
#     test with its host): switch on (the default) = answered by the model, 0 calls reach iOS's HAL; switch off = the
#     same answers from iOS's HAL;
#   - a 440 Hz test tone through the game's whole path (tests/test_audio_tone.m: HAL default output -> the HAL output
#     unit -> the AudioToolbox adapter's RemoteIO -> a render callback), both switch states: RemoteIO pulls about a
#     second of tone, and with the switch on neither adapter hands a call to iOS's HAL;
#   - the duplex session model's shared identity and fallback; legacy and modern C API
#     autorelease lifetime; render callback retirement with tracing disabled and enabled;
#   - the sound coming back after something else took the audio session (patch 0105).
# A simulator, not the iPad: the simulator never loads HAL plug-ins into a process, so whether BTAudioHALPlugin is
# gone can only be seen in the game's process on an iPad.
#
#   wolkaraforever/tools/test_audio_sim.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
. wolkaraforever/tools/env.sh
. wolkaraforever/tools/simulators.sh
wolkaraforever/tools/prepare.sh
cd build/platform
# The matrix iPad, or the matrix iPhone with `SIMULATOR=iphone`; anything else is refused.
simulator_use "${SIMULATOR:-ipad}"
xcrun simctl bootstatus "$SIM_ID" -b > /dev/null
OUT=build/audio-fixture
mkdir -p "$OUT"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
CC=(xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -isysroot "$SDK" -fobjc-arc -O1 -g
    -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations -Itranslation/AKSupport)
OFF=(-WolkaraForeverAudioAvoidHAL '<false/>')

# shellcheck disable=SC2046 # the ldflags file is a list of flags
"${CC[@]}" translation/AKSupport/AKSupport.m translation/CoreAudio/*.m tests/test_audio_hardware.m \
    $(cat translation/CoreAudio/ldflags) -framework CoreAudio -o "$OUT/test_audio_hardware"
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_audio_hardware" 2>&1 | tee "$OUT/hardware-on.log"
grep -q "0 calls reached iOS's HAL: PASS" "$OUT/hardware-on.log"
grep -q '\[ak\] audio: HAL model answers the game' "$OUT/hardware-on.log"
if grep -q 'audio: HAL fallback' "$OUT/hardware-on.log"; then echo "a call fell back to iOS's HAL with the switch on" >&2; exit 1; fi
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_audio_hardware" "${OFF[@]}" 2>&1 | tee "$OUT/hardware-off.log"
grep -q "calls handed to iOS's HAL: PASS" "$OUT/hardware-off.log"
grep -q '\[ak\] audio: HAL in use (WolkaraForeverAudioAvoidHAL is off)' "$OUT/hardware-off.log"

# shellcheck disable=SC2046 # the ldflags file is a list of flags
"${CC[@]}" translation/AKSupport/AKSupport.m translation/CoreAudio/*.m translation/AudioToolbox/*.m \
    tests/test_audio_tone.m $(cat translation/CoreAudio/ldflags) -framework CoreAudio -framework AudioToolbox \
    -o "$OUT/test_audio_tone"
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_audio_tone" 2>&1 | tee "$OUT/tone-on.log"
grep -q "0 calls reached iOS's HAL: PASS" "$OUT/tone-on.log"
grep -q '\[ak\] audio: HAL avoided (RemoteIO)' "$OUT/tone-on.log"
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_audio_tone" "${OFF[@]}" 2>&1 | tee "$OUT/tone-off.log"
grep -q "calls handed to iOS's HAL: PASS" "$OUT/tone-off.log"
grep -q '\[ak\] audio: HAL in use (WolkaraForeverAudioAvoidHAL is off)' "$OUT/tone-off.log"
# The imported audio fixtures exercise the product-patched adapters, using the same
# simulator chosen above. Only the session-model fixture needs the generic profile flag,
# to prove it cannot override the product policy.
# shellcheck disable=SC2046
"${CC[@]}" translation/AKSupport/AKSupport.m tests/test_audio_hardware_pool.m \
    $(cat translation/CoreAudio/ldflags) -framework CoreAudio -o "$OUT/test_audio_hardware_pool"
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_audio_hardware_pool" 2>&1 | tee "$OUT/hardware-pool.log"
grep -q '^AUDIO_HARDWARE_POOL_PASS:' "$OUT/hardware-pool.log"

"${CC[@]}" translation/AKSupport/AKSupport.m translation/CoreAudio/Hardware.m translation/AudioToolbox/Output.m \
    tests/test_session_audio.m -framework Foundation -framework AVFAudio -framework AudioToolbox -framework CoreAudio \
    -o "$OUT/test_session_audio"
SIMCTL_CHILD_TOLKARA_SESSION_AUDIO_ONLY=1 xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_session_audio" 2>&1 | tee "$OUT/session-model.log"
grep -q '^AUDIO_SESSION_MODEL_PASS:' "$OUT/session-model.log"

"${CC[@]}" translation/AKSupport/AKSupport.m tests/test_audio_callback_lifetime.m \
    -framework Foundation -framework AudioToolbox -framework AVFAudio -o "$OUT/test_audio_callback_lifetime"
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_audio_callback_lifetime" 2>&1 | tee "$OUT/callback-off.log"
grep -q '^AUDIO_CALLBACK_LIFETIME_PASS:.*(trace off)$' "$OUT/callback-off.log"
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_audio_callback_lifetime" --trace-audio-render 2>&1 | tee "$OUT/callback-on.log"
grep -q '^AUDIO_CALLBACK_LIFETIME_PASS:.*(trace on)$' "$OUT/callback-on.log"

"${CC[@]}" translation/AKSupport/AKSupport.m translation/AudioToolbox/Output.m tests/test_sound_comes_back.m \
    -Wl,-export_dynamic -framework Foundation -framework AudioToolbox -framework AVFAudio -o "$OUT/test_sound_comes_back"
xcrun simctl spawn "$SIM_ID" "$PWD/$OUT/test_sound_comes_back" 2>&1 | tee "$OUT/comes-back.log"
grep -q '^AUDIO_COMES_BACK_PASS:' "$OUT/comes-back.log"
echo "AUDIO_SIM_PASS: HAL model, RemoteIO tone, session policy, callback lifetime and sound after an interruption"
