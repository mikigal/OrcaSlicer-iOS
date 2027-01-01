#!/bin/bash
# Builds the app, installs it on the project simulator and launches it.
#
#   run.sh [--small] [--dark] [--open] [--screenshot FILE] [--wait SECONDS] [-- app arguments]
#
# --screenshot waits (2 s by default) and saves a PNG of the simulator screen.
# --open also shows the simulator in Simulator.app.
source "$(dirname "$0")/common.sh"

parse_common_args "$@"
set -- "${REST_ARGS[@]+"${REST_ARGS[@]}"}"
appearance="light"
open_window=0
screenshot=""
wait_seconds=2
app_args=()
while (($#)); do
    case "$1" in
        --dark) appearance="dark" ;;
        --open) open_window=1 ;;
        --screenshot) screenshot="$2"; shift ;;
        --wait) wait_seconds="$2"; shift ;;
        --) shift; app_args=("$@"); break ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done

small_flag=()
[[ "$SIM_KIND" == "small" ]] && small_flag=(--small)
"$APP_SCRIPTS_DIR/build.sh" "${small_flag[@]+"${small_flag[@]}"}"

sim_lock "$SIM_KIND"
udid=$(sim_ensure "$SIM_KIND")
sim_boot "$udid"
((open_window)) && open -a Simulator --args -CurrentDeviceUDID "$udid"

app=$(built_app_path Debug)
bundle_id=$(app_bundle_id "$app")
xcrun simctl install "$udid" "$app"
note "Launching $bundle_id on $udid"
# The app sets its own appearance: `simctl ui appearance` takes effect only after a reboot in the iOS 27.3 simulator.
xcrun simctl launch --terminate-running-process "$udid" "$bundle_id" -appearance "$appearance" "${app_args[@]+"${app_args[@]}"}" >/dev/null

if [[ -n "$screenshot" ]]; then
    sleep "$wait_seconds"
    mkdir -p "$(dirname "$screenshot")"
    xcrun simctl io "$udid" screenshot --type=png "$screenshot" >/dev/null 2>&1
    note "Saved $screenshot"
fi
