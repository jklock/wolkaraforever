#!/bin/bash
# Record the reviewed UI baselines - the launcher's pages and the on-screen
# controller. This deliberately refuses accidental updates.
#
#   usage: record_ui_baselines.sh [--clean-simulator <iPhone-UUID> <iPad-UUID>]
#
# The option cleans and boots each named matrix slot through the project's owned
# lifecycle wrapper and verifies Shutdown afterwards. Without it the caller must
# already have booted both matrix simulators.
set -euo pipefail
cd "$(dirname "$0")/../.."

if [ "${UI_BASELINE_RECORD:-}" != "I_HAVE_APPROVED_THE_UI_CHANGE" ]; then
    echo "record_ui_baselines: set UI_BASELINE_RECORD=I_HAVE_APPROVED_THE_UI_CHANGE" >&2
    exit 2
fi

clean_phone=""
clean_ipad=""
case "$#" in
    0) ;;
    3)
        [ "$1" = "--clean-simulator" ] || {
            echo "usage: record_ui_baselines.sh [--clean-simulator <iPhone-UUID> <iPad-UUID>]" >&2
            exit 2
        }
        clean_phone=$2
        clean_ipad=$3
        ;;
    *)
        echo "usage: record_ui_baselines.sh [--clean-simulator <iPhone-UUID> <iPad-UUID>]" >&2
        exit 2
        ;;
esac

if [ -n "$clean_phone" ]; then
    . wolkaraforever/tools/simulators.sh
fi

for simulator in iphone ipad; do
    clean=""
    [ "$simulator" = iphone ] && clean=$clean_phone
    [ "$simulator" = ipad ] && clean=$clean_ipad
    if [ -n "$clean" ]; then
        name=$(simulator_name "$clean") || exit $?
        case "$simulator:$name" in
            "iphone:iPhone Duo"*|"ipad:iPad Pro 13-inch"*) ;;
            *) echo "record_ui_baselines: $clean is $name, not the $simulator matrix slot" >&2; exit 2;;
        esac
        simulator_clean_row "$clean" /bin/bash -c '
            UI_BASELINE_MODE=record wolkaraforever/tools/test_wow_launcher_ui.sh &&
            UI_BASELINE_MODE=record wolkaraforever/tools/test_touch_gamepad_ui.sh'
    else
        SIMULATOR="$simulator" UI_BASELINE_MODE=record wolkaraforever/tools/test_wow_launcher_ui.sh
        SIMULATOR="$simulator" UI_BASELINE_MODE=record wolkaraforever/tools/test_touch_gamepad_ui.sh
    fi
done
