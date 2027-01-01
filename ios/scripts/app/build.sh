#!/bin/bash
# Builds the app for the project simulator.
#
#   build.sh [--small|--ipad] [--release]
source "$(dirname "$0")/common.sh"

parse_common_args "$@"
config="Debug"
for arg in "${REST_ARGS[@]+"${REST_ARGS[@]}"}"; do
    case "$arg" in
        --release) config="Release" ;;
        *) die "unknown option: $arg" ;;
    esac
done

generate_project
udid=$(sim_ensure "$SIM_KIND")
note "Building $SCHEME ($config) for simulator $udid"
xcodebuild_quiet build -quiet \
    -project "$PROJECT" -scheme "$SCHEME" -configuration "$config" \
    -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$DERIVED_DATA"
note "Built $(built_app_path "$config")"
