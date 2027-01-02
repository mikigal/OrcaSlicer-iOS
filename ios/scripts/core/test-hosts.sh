#!/usr/bin/env bash
# Builds the print hosts (ios/Printers/Hosts) for macOS and tests them against the mock servers in ios/Printers/mock/hosts.
# Takes about a minute after the first build. Arguments go to Catch2, and the Swift tests are left out then:
#
#   ios/scripts/core/test-hosts.sh
#   ios/scripts/core/test-hosts.sh "[certificate]"
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
folder="$ios_dir/build/macosx/core/Printers/Hosts/tests"
logs="$ios_dir/build/macosx/printer-hosts"
mkdir -p "$logs"

TARGET=printer-tests "$ios_dir/scripts/core/build.sh" macosx
if [ $# -gt 0 ]; then
    exec "$folder/printer-tests" "$@"
fi
TARGET=printer_hosts_tests "$ios_dir/scripts/core/build.sh" macosx

# Most of the time is waiting for connections, so several parts run at once. Without the order, parts overlap and miss tests.
parts=6
pids=()
for ((i = 0; i < parts; i++)); do
    "$folder/printer-tests" --order decl --shard-count $parts --shard-index $i > "$logs/part-$i.log" 2>&1 &
    pids+=($!)
done
PRINTER_HOSTS_LIBRARIES="$folder" swift test --package-path "$ios_dir/Printers/Hosts" --scratch-path "$logs/swift" > "$logs/swift.log" 2>&1 &
swift=$!

status=0
for ((i = 0; i < parts; i++)); do
    if wait "${pids[$i]}"; then
        tail -2 "$logs/part-$i.log" | grep . || true
    else
        cat "$logs/part-$i.log"
        status=1
    fi
done
if wait "$swift"; then
    tail -1 "$logs/swift.log"
else
    cat "$logs/swift.log"
    status=1
fi
exit $status
