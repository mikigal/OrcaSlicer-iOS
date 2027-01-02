#!/bin/bash
# Tests the app's real client for Bambu Lab's printers against the pretended printer of the core lane, which runs on this Mac.
# No real printer is reached.
#
#   test-printer.sh [--small|--ipad] [mock options, for example --fault full]
source "$(dirname "$0")/common.sh"

flag=()
[[ "${1:-}" == "--small" || "${1:-}" == "--ipad" ]] && { flag=("$1"); shift; }
port=18883 files=10990 serial=00M09A123456789 code=12345678
log="$BUILD_DIR/mock-printer.log"
mkdir -p "$BUILD_DIR"
"$IOS_DIR/Printers/mock/bambu_mock.py" --mqtt-port $port --ftps-port $files --serial $serial --code $code "$@" >"$log" 2>&1 &
mock=$!
trap 'kill $mock 2>/dev/null || true' EXIT
for _ in $(seq 50); do
    nc -z 127.0.0.1 $port 2>/dev/null && break
    kill -0 $mock 2>/dev/null || die "the pretended printer did not start, see $log"
    perl -e 'select undef, undef, undef, 0.2'
done

TEST_RUNNER_SLICER_MOCK_PRINTER="$port,$files,$serial,$code" \
    "$APP_SCRIPTS_DIR/test.sh" "${flag[@]+"${flag[@]}"}" -- -only-testing:SlicerAppUITests/RealConnectionUITests
note "What the printer saw: $log"
