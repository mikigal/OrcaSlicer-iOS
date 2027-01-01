#!/bin/bash
# Manages the project's own simulators.
#
#   sim.sh [--small|--ipad] udid       print the UDID, creating the simulator when missing
#   sim.sh [--small|--ipad] boot       boot it and wait until it is ready
#   sim.sh [--small|--ipad] open       boot it and show it in Simulator.app
#   sim.sh [--small|--ipad] shutdown
#   sim.sh [--small|--ipad] erase      erase its contents and settings
#   sim.sh list                        show the project simulators
source "$(dirname "$0")/common.sh"

parse_common_args "$@"
set -- "${REST_ARGS[@]+"${REST_ARGS[@]}"}"
command="${1:-udid}"

if [[ "$command" == "list" ]]; then
    for name in "$SIM_NAME_DEFAULT" "$SIM_NAME_SMALL" "$SIM_NAME_IPAD"; do
        xcrun simctl list devices | grep -F "    $name (" || echo "    $name (not created)"
    done
    exit 0
fi

udid=$(sim_ensure "$SIM_KIND")
case "$command" in
    udid) echo "$udid" ;;
    boot) sim_boot "$udid" ;;
    open) sim_boot "$udid"; open -a Simulator --args -CurrentDeviceUDID "$udid" ;;
    shutdown) xcrun simctl shutdown "$udid" 2>/dev/null || true ;;
    erase) xcrun simctl shutdown "$udid" 2>/dev/null || true; xcrun simctl erase "$udid" ;;
    *) die "unknown command: $command" ;;
esac
