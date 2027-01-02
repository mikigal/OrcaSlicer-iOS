# Shared by the app lane's scripts. Source it; do not run it.
#
# Every script here works only on the simulators this project creates (named below). It never boots, changes or
# deletes any other simulator on the machine.

set -euo pipefail

APP_SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_DIR="$(cd "$APP_SCRIPTS_DIR/../.." && pwd)"
BUILD_DIR="$IOS_DIR/build"
DERIVED_DATA="$BUILD_DIR/DerivedData"
PROJECT="$IOS_DIR/SlicerApp.xcodeproj"
SCHEME="SlicerApp"
APP_NAME="SlicerApp"

# The project's own simulators. Override the device types with these variables if a runtime lacks them.
# SLICER_SIM_SUFFIX gives a second copy of the repository its own simulators, so that both can run tests at once.
SIM_NAME_DEFAULT="SlicerApp iPhone${SLICER_SIM_SUFFIX:+ $SLICER_SIM_SUFFIX}"
SIM_NAME_SMALL="SlicerApp small iPhone${SLICER_SIM_SUFFIX:+ $SLICER_SIM_SUFFIX}"
SIM_NAME_IPAD="SlicerApp iPad${SLICER_SIM_SUFFIX:+ $SLICER_SIM_SUFFIX}"
SIM_DEVICE_DEFAULT="${SLICER_SIM_DEVICE:-com.apple.CoreSimulator.SimDeviceType.iPhone-17}"
SIM_DEVICE_SMALL="${SLICER_SIM_SMALL_DEVICE:-com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation}"
SIM_DEVICE_IPAD="${SLICER_SIM_IPAD_DEVICE:-com.apple.CoreSimulator.SimDeviceType.iPad-Air-11-inch-M4}"

die() { echo "error: $*" >&2; exit 1; }
note() { echo "==> $*" >&2; }

require_tool() {
    command -v "$1" >/dev/null 2>&1 || die "$1 is missing. $2"
}

require_tool xcodebuild "Install Xcode 26 or newer."
require_tool jq "It ships with macOS 15 and newer as /usr/bin/jq."

# The newest installed iOS simulator runtime that supports the device type $1. The newest runtime alone is not enough:
# some contain only the newest iPhones.
sim_runtime() {
    local runtime
    runtime=$(xcrun simctl list runtimes -j | jq -r --arg device "$1" '
        [.runtimes[] | select(.platform == "iOS" and .isAvailable
                              and any(.supportedDeviceTypes[]; .identifier == $device))]
        | sort_by(.version | split(".") | map(tonumber)) | last | .identifier // empty')
    [[ -n "$runtime" ]] || die "No installed iOS runtime supports $1. Run: xcodebuild -downloadPlatform iOS"
    echo "$runtime"
}

# UDID of the project simulator with this exact name, or nothing.
sim_udid_named() {
    xcrun simctl list devices -j | jq -r --arg name "$1" '
        [.devices[][] | select(.name == $name and .isAvailable)] | first | .udid // empty'
}

# Prints the UDID of the chosen project simulator, creating it when missing.
# $1: "default", "small" or "ipad"
sim_ensure() {
    local name device udid
    case "$1" in
        small) name="$SIM_NAME_SMALL"; device="$SIM_DEVICE_SMALL" ;;
        ipad) name="$SIM_NAME_IPAD"; device="$SIM_DEVICE_IPAD" ;;
        *) name="$SIM_NAME_DEFAULT"; device="$SIM_DEVICE_DEFAULT" ;;
    esac

    udid=$(sim_udid_named "$name")
    if [[ -z "$udid" ]]; then
        local runtime
        runtime=$(sim_runtime "$device")
        note "Creating simulator \"$name\" ($device, $runtime)"
        udid=$(xcrun simctl create "$name" "$device" "$runtime")
    fi
    echo "$udid"
}

# Boots a project simulator if needed, waits for it, and gives it a fixed status bar for screenshots.
sim_boot() {
    local udid="$1"
    xcrun simctl bootstatus "$udid" -b >/dev/null
    xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
        --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100
}

# Waits until no other script of ours uses this simulator, and keeps it until the script ends. Two test runs on one
# simulator stop each other's app, which looks like a crash ("signal kill").
# $1: "default", "small" or "ipad"
sim_lock() {
    # One place for all copies of the repository on this machine: they share the simulators.
    local folder="$HOME/Library/Caches/slicer-app-scripts" owner
    local lock="$folder/sim-$1${SLICER_SIM_SUFFIX:+-$SLICER_SIM_SUFFIX}.lock"
    mkdir -p "$folder"
    until (set -o noclobber; echo $$ > "$lock") 2>/dev/null; do
        owner=$(cat "$lock" 2>/dev/null || true)
        if [[ -n "$owner" ]] && ! kill -0 "$owner" 2>/dev/null; then
            rm -f "$lock" # left behind by a script that was killed
            continue
        fi
        [[ "${waiting:-}" == "$owner" ]] || note "The $1 simulator is used by process $owner, waiting"
        waiting="$owner"
        sleep 3
    done
    # shellcheck disable=SC2064
    trap "rm -f '$lock'" EXIT
}

# Parses the options every script shares. Sets SIM_KIND, SIM_FLAG for the other scripts, and leaves the rest in REST_ARGS.
parse_common_args() {
    SIM_KIND="default"
    REST_ARGS=()
    while (($#)); do
        case "$1" in
            --small) SIM_KIND="small" ;;
            --ipad) SIM_KIND="ipad" ;;
            *) REST_ARGS+=("$1") ;;
        esac
        shift
    done
    SIM_FLAG=()
    [[ "$SIM_KIND" == "default" ]] || SIM_FLAG=("--$SIM_KIND")
}

generate_project() {
    require_tool xcodegen "Install it with: brew install xcodegen"
    # The settings screens' data comes from upstream sources. Coverage: ios/build/Generated/settings-report.md
    "$APP_SCRIPTS_DIR/extract_settings.py" --out "$BUILD_DIR/Generated"
    # And their translations. Coverage: ios/build/Generated/translations-report.md
    "$APP_SCRIPTS_DIR/extract_translations.py" --out "$BUILD_DIR/Generated"
    "$APP_SCRIPTS_DIR/filament_colors.py"
    # What the error codes of printers mean.
    "$IOS_DIR/scripts/core/printer_errors.py"
    # Link the real core when it has been built (ios/scripts/core/package.sh); otherwise the app has MockEngine only.
    SLICER_CORE=NO
    [[ -d "$BUILD_DIR/SlicerCore.xcframework" ]] && SLICER_CORE=YES
    export SLICER_CORE
    xcodegen generate --spec "$IOS_DIR/project.yml" --project "$IOS_DIR" --use-cache --quiet
}

# $1: configuration
built_app_path() {
    echo "$DERIVED_DATA/Build/Products/$1-iphonesimulator/$APP_NAME.app"
}

# Runs xcodebuild without its internal "[MT]" log lines, keeping its exit status.
xcodebuild_quiet() {
    local status=0
    xcodebuild "$@" 2> >(grep -v '\[MT\]' >&2) || status=$?
    return $status
}

app_bundle_id() {
    /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Info.plist"
}
