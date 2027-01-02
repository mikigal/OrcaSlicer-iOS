#!/bin/bash
# Tests the app's real clients against the pretended printer of Bambu Lab, OctoPrint and Moonraker of the core lane, which run on
# this Mac. No real printer is reached. Fails when a print was started, because the app must not do that yet.
#
#   test-printer.sh [--small|--ipad] [mock options for the printer of Bambu Lab, for example --fault full]
source "$(dirname "$0")/common.sh"

flag=()
[[ "${1:-}" == "--small" || "${1:-}" == "--ipad" ]] && { flag=("$1"); shift; }
port=18883 files=10990 video=10322 serial=00M09A123456789 code=12345678
log="$BUILD_DIR/mock-printer.log"
mkdir -p "$BUILD_DIR"
folder="$(mktemp -d)"
"$IOS_DIR/Printers/mock/bambu_mock.py" --mqtt-port $port --ftps-port $files --video-port $video --serial $serial --code $code --announce --name "Mock Garage" "$@" >"$log" 2>&1 &
mock=$!
trap 'kill $mock ${announcement:-} 2>/dev/null || true; exec 3>&- 4>&-; rm -rf "$folder"' EXIT
for _ in $(seq 50); do
    nc -z 127.0.0.1 $port 2>/dev/null && break
    kill -0 $mock 2>/dev/null || die "the pretended printer did not start, see $log"
    perl -e 'select undef, undef, undef, 0.2'
done

# The print hosts take commands from their input and end when it closes.
host() { # name, options, descriptor
    mkfifo "$folder/$1"
    python3 -B "$IOS_DIR/Printers/mock/hosts/mock.py" "$1" "$2" <"$folder/$1" >"$BUILD_DIR/mock-$1.log" 2>&1 3>&- 4>&- &
    eval "exec $3>\"$folder/$1\""
    for _ in $(seq 50); do
        [[ -s "$BUILD_DIR/mock-$1.log" ]] && break
        perl -e 'select undef, undef, undef, 0.2'
    done
    found="$(jq -r .port "$BUILD_DIR/mock-$1.log")" || die "the pretended $1 did not start, see $BUILD_DIR/mock-$1.log"
    hosts="${hosts:+$hosts,}$1=$found"
}
hosts=""
host octoprint '{"key": "abc"}' 3
host moonraker '{}' 4
# As OctoPrint does it, on this Mac only. The address leads nowhere; the app only has to find it.
dns-sd -i lo0 -R 'OctoPrint instance "Mock Workshop"' _octoprint._tcp local. 5000 >/dev/null 2>&1 3>&- 4>&- &
announcement=$!

status=0
TEST_RUNNER_SLICER_MOCK_PRINTER="$port,$files,$serial,$code,$video" TEST_RUNNER_SLICER_MOCK_HOSTS="$hosts" \
    "$APP_SCRIPTS_DIR/test.sh" "${flag[@]+"${flag[@]}"}" -- -only-testing:SlicerAppUITests/RealConnectionUITests || status=$?
note "What the printer saw: $log"
echo record >&3
echo record >&4
perl -e 'select undef, undef, undef, 1'
for name in octoprint moonraker; do
    seen="$(tail -1 "$BUILD_DIR/mock-$name.log" | jq -c '{files: (.files | keys? // .), started, problems}')"
    note "$name: $seen"
    [[ "$(jq -c '[.started, .problems]' <<<"$seen")" == '[null,[]]' && "$(jq '.files | length' <<<"$seen")" -gt 0 ]] || status=1
done
exit $status
