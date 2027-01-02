#!/usr/bin/env bash
# Tests the clients for printers on this Mac against pretended printers, and compiles them for the iPhone. Needs only Xcode.
# Arguments go to `swift test`:
#
#   ios/scripts/core/test-printers.sh
#   ios/scripts/core/test-printers.sh --filter PrintTests
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
"$ios_dir/scripts/core/printer_errors.py"
package=(--package-path "$ios_dir/Printers" -j 3)

# The app is compiled for other systems than the tests, with other versions of the same frameworks.
for system in iphoneos:arm64-apple-ios26.0 iphonesimulator:arm64-apple-ios26.0-simulator; do
    sdk="${system%%:*}"
    swift build "${package[@]}" --scratch-path "$ios_dir/build/printers-$sdk" --triple "${system#*:}" --sdk "$(xcrun --sdk "$sdk" --show-sdk-path)"
done
swift test "${package[@]}" --scratch-path "$ios_dir/build/printers" "$@"
