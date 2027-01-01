#!/bin/bash
# Runs the app's tests on the project simulator. Results go to ios/build/TestResults.
#
#   test.sh [--small|--ipad] [--quick] [-- extra xcodebuild arguments, for example -only-testing:SlicerAppTests]
#
# --quick runs the unit tests only, without UI tests. Use it before every push.
source "$(dirname "$0")/common.sh"

parse_common_args "$@"
set -- "${REST_ARGS[@]+"${REST_ARGS[@]}"}"
quick=0
extra=()
while (($#)); do
    case "$1" in
        --quick) quick=1 ;;
        --) shift; extra=("$@"); break ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done
((quick)) && extra+=(-skip-testing:SlicerAppUITests)

PYTHONDONTWRITEBYTECODE=1 python3 "$APP_SCRIPTS_DIR/test_extract_settings.py" --quiet
PYTHONDONTWRITEBYTECODE=1 python3 "$APP_SCRIPTS_DIR/test_extract_translations.py" --quiet
generate_project
sim_lock "$SIM_KIND"
udid=$(sim_ensure "$SIM_KIND")
sim_boot "$udid"

results="$BUILD_DIR/TestResults/$(date +%Y%m%d-%H%M%S)-$SIM_KIND.xcresult"
mkdir -p "$(dirname "$results")"
note "Testing on simulator $udid"
status=0
# Parallel testing would clone the simulator, so it stays off.
xcodebuild_quiet test -quiet \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Debug \
    -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$DERIVED_DATA" \
    -parallel-testing-enabled NO \
    -resultBundlePath "$results" \
    "${extra[@]+"${extra[@]}"}" || status=$?
ln -sfn "$results" "$BUILD_DIR/TestResults/latest.xcresult"
xcrun xcresulttool get test-results summary --path "$results" 2>/dev/null | jq -r '
    "\(.result): \(.passedTests) passed, \(.failedTests) failed, \(.skippedTests) skipped of \(.totalTestCount)"' >&2 || true
note "Results: $results"
"$APP_SCRIPTS_DIR/sync_texts.sh" --check || status=1
exit $status
