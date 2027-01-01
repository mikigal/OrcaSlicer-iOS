#!/bin/bash
# Measures the toolpath renderer on a real iPhone: builds an optimised app, installs it, runs `-benchmark toolpaths`
# and prints the results. Takes about 3 minutes; keep the phone unlocked and do not touch it.
#
#   benchmark-device.sh --device UDID --team TEAM_ID --bundle-id ID
#
# UDID: xcrun devicectl list devices. TEAM_ID: Xcode > Settings > Accounts; a free account works. Xcode registers the
# phone and the bundle ID with Apple for that account, so use a throwaway ID and get the phone owner's approval first.
# The phone needs Developer Mode, and after the first installation its owner has to trust the account in Settings >
# General > VPN & Device Management.
source "$(dirname "$0")/common.sh"

device="" team="" bundle_id=""
while (($#)); do
    case "$1" in
        --device) device="$2" ;;
        --team) team="$2" ;;
        --bundle-id) bundle_id="$2" ;;
        *) die "unknown option: $1" ;;
    esac
    shift 2
done
[[ -n "$device" && -n "$team" && -n "$bundle_id" ]] || die "--device, --team and --bundle-id are needed; see the top of this script"

generate_project
note "Building for $device"
# Optimised, but with the debug screens.
xcodebuild_quiet build -quiet -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination "id=$device" -derivedDataPath "$BUILD_DIR/DerivedDataDevice" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    DEVELOPMENT_TEAM="$team" APP_BUNDLE_ID="$bundle_id" SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) DEBUG'
xcrun devicectl device install app --device "$device" \
    "$BUILD_DIR/DerivedDataDevice/Build/Products/Release-iphoneos/$APP_NAME.app" >/dev/null

log="$BUILD_DIR/benchmark-device.log"
note "Measuring; the log is $log"
xcrun devicectl device process launch --console --terminate-existing --device "$device" "$bundle_id" \
    -benchmark toolpaths >"$log" 2>&1 &
launcher=$!
# The app stays open when it is done, so stop watching at its last line.
while kill -0 "$launcher" 2>/dev/null && ! grep -q "BENCHMARK finished" "$log"; do sleep 2; done
kill "$launcher" 2>/dev/null || true
grep BENCHMARK "$log" || { cat "$log" >&2; die "The benchmark did not run"; }
grep -q "BENCHMARK finished" "$log" || die "The benchmark stopped early"
