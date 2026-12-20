#!/bin/bash
# Builds/tests our own input fixture, never an imported application.
# The default is automated; pass --stay for visual inspection.
set -euo pipefail
cd "$(dirname "$0")/../.."
. wolkaraforever/tools/env.sh
. wolkaraforever/tools/simulators.sh
. wolkaraforever/tools/fixtures.sh
# An unchanged prepared tree is reused (prepare.sh), so a second suite does not rebuild it.
WOLKARA_PREPARE_REUSE=1 wolkaraforever/tools/prepare.sh
cd build/platform
# The matrix iPad, or the matrix iPhone with `SIMULATOR=iphone`; anything else is refused.
simulator_use "${SIMULATOR:-ipad}"
simulator_ui_lock test_touch_gamepad_ui
# A first boot on a fresh machine can take minutes, so this step gets longer than the rest.
FIXTURE_STEP_LIMIT=900 fixture_step "boot of $SIM_NAME" xcrun simctl bootstatus "$SIM_ID" -b > /dev/null
APP=build/touch-gamepad-fixture/TouchGamepad.app
mkdir -p "$APP"
# The app's own language tables, as the app ships them: the gamepad's settings panel is
# WolkaraForever's interface even though it is compiled into a compatibility library.
for LANGUAGE in en de; do
    mkdir -p "$APP/$LANGUAGE.lproj"
    cp "launcher/App/$LANGUAGE.lproj/Localizable.strings" "$APP/$LANGUAGE.lproj/"
done
# TouchPlay's saved buttons as the iPad wrote them, for the iPad touch walk stick's checks.
# The older add-on's file (TouchPlay-v1.lua, keys on D, A and S) and the current one (none).
cp tests/fixtures/TouchPlay-v1.lua tests/fixtures/TouchPlay-v1-a22.lua "$APP/"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
fixture_compile xcrun --sdk iphonesimulator clang -target arm64-apple-ios17.0-simulator -isysroot "$SDK" -fobjc-arc -O1 -g \
    -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations \
    translation/AppKit/TouchGamepad.m translation/AppKit/TouchGamepadLayout.m translation/AppKit/TouchHaptics.m \
    translation/AppKit/InterfaceMode.m translation/AppKit/LayoutStore.m translation/AppKit/AKHostLocalization.m \
    translation/AppKit/TouchCamera.m translation/AppKit/ControllerPointer.m translation/AppKit/TouchControllerLog.m translation/AppKit/TouchTrackpad.c \
    translation/AppKit/TouchAreas.m translation/AppKit/TouchContract.m tests/test_touch_gamepad_app.m \
    -framework Foundation -framework UIKit -framework GameController -framework CoreGraphics -framework QuartzCore -o "$APP/TouchGamepadFixture"
cat > "$APP/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>org.tolkara.tests.touch-gamepad</string>
<key>CFBundleExecutable</key><string>TouchGamepadFixture</string>
<key>CFBundleName</key><string>Touch gamepad fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>17.0</string>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationLandscapeLeft</string><string>UIInterfaceOrientationLandscapeRight</string></array>
<key>UIApplicationSceneManifest</key><dict><key>UIApplicationSupportsMultipleScenes</key><false/><key>UISceneConfigurations</key><dict/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP" > /dev/null
fixture_refuse_if_running org.tolkara.tests.touch-gamepad || exit 1
fixture_step "install of $APP" xcrun simctl install "$SIM_ID" "$APP"
if [[ " $* " == *" --stay "* ]]; then
    # Visual inspection is explicit so the documented test command cannot hang.
    xcrun simctl launch --console "$SIM_ID" org.tolkara.tests.touch-gamepad "$@"
else
    if [[ " $* " != *" --self-test "* && " $* " != *" --self-test-input "* && " $* " != *" --guide-captures "* ]]; then
        set -- --self-test "$@"
    fi
    if [[ " $* " == *" --guide-captures "* ]]; then
        LOG="build/touch-gamepad-fixture/guide.log"
        fixture_launch "$LOG" org.tolkara.tests.touch-gamepad "$@"
        grep -q 'TOUCH_GAMEPAD_GUIDE: PASS' "$LOG"
        screenshots="$(xcrun simctl get_app_container "$SIM_ID" org.tolkara.tests.touch-gamepad data)/Documents"
        [ -s "$screenshots/guide-touch-settings.png" ] || { echo "touch gamepad guide capture is missing" >&2; exit 1; }
        echo "screenshots: $screenshots"
        exit 0
    fi
    # Exercise all four product interfaces; the ordinary mobile case is not the Duo
    # layout, and the iPad touch case also has its own TouchPlay contract.
    for MODE in "" "--mobile-interface" "--mobile-interface iosduo" "--mobile-interface ipadtouch"; do
        LOG="build/touch-gamepad-fixture/self-test$(echo "${MODE:+ $MODE}" | tr -c 'A-Za-z0-9\n' '-').log"
        # simctl may report success even when the app aborts an assertion, so the log decides.
        fixture_launch "$LOG" org.tolkara.tests.touch-gamepad "$@" $MODE
        grep -Eq 'TOUCH_GAMEPAD_(LIFECYCLE|INPUT)_PASS:' "$LOG"
        # The self-test ends through the process's real exit(); the crash guard's handler must have
        # run (it is what makes a quit from the game a clean exit).
        if [[ " $* " == *" --self-test "* ]]; then grep -q 'TOUCH_CRASH_GUARD_EXIT_PASS:' "$LOG"; fi
    done
    # The reviewed look of the on-screen controller, after the lifecycle run (not after the input
    # run, so one suite run draws it once): one launch for iPadOS and one for iOS, each drawing the
    # controller at rest and its settings panel, and in iOS the floating arrangement at rest and
    # with the camera stick held. iOS on Duo and iPad touch are not launched: on both matrix devices
    # they drew pictures byte-identical to iOS's (2026-12-08), so they added launches and no
    # coverage. `UI_BASELINE_MODE=check` (the default) compares the
    # pictures with the reviewed ones, `record` replaces them (only through
    # record_ui_baselines.sh), `off` draws nothing.
    baseline_mode=${UI_BASELINE_MODE:-check}
    case "$baseline_mode" in check|record|off) ;; *) echo "invalid UI_BASELINE_MODE: $baseline_mode" >&2; exit 2;; esac
    if [[ " $* " == *" --self-test "* && "$baseline_mode" != off ]]; then
        states=()
        for MODE in "" "--mobile-interface"; do
            LOG="build/touch-gamepad-fixture/capture$(echo "${MODE:+ $MODE}" | tr -c 'A-Za-z0-9\n' '-').log"
            fixture_launch "$LOG" org.tolkara.tests.touch-gamepad --capture-baselines $MODE
            line=$(grep -m1 'TOUCH_GAMEPAD_CAPTURE_PASS:' "$LOG") || {
                echo "the gamepad capture${MODE:+ ($MODE)} gave no verdict; last lines:" >&2; tail -8 "$LOG" >&2; exit 1; }
            read -r -a drawn <<< "${line#*TOUCH_GAMEPAD_CAPTURE_PASS: }"
            states+=("${drawn[@]}")
        done
        screenshots="$(xcrun simctl get_app_container "$SIM_ID" org.tolkara.tests.touch-gamepad data)/Documents"
        # Named after the device that drew them, as the launcher's are (test_wow_launcher_ui.sh).
        case "$SIM_NAME" in
            "iPhone Duo"*) baseline_device=iphone-duo;;
            "iPad Pro 13-inch"*) baseline_device=ipad-pro-13-m5;;
            *) echo "unexpected matrix device: $SIM_NAME" >&2; exit 2;;
        esac
        baseline="${ROOT}/wolkaraforever/Touch/tests/ui-baselines/gamepad/$baseline_device"
        if [ "$baseline_mode" = record ]; then
            mkdir -p "$baseline"
            for state in "${states[@]}"; do cp "$screenshots/$state" "$baseline/$state"; done
        else
            comparator=build/touch-gamepad-fixture/compare_ui_baselines
            xcrun swiftc -O "$ROOT/wolkaraforever/tools/compare_ui_baselines.swift" -framework CoreGraphics -framework ImageIO -o "$comparator"
            "$comparator" "$baseline" "$screenshots" "${states[@]}"
        fi
        echo "gamepad screenshots: $screenshots (${#states[@]} states)"
    fi
fi
