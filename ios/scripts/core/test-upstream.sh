#!/usr/bin/env bash
# Builds upstream's own test suites for macOS with our engine and libraries and runs them: libslic3r, fff_print, libnest2d and
# filament_group. Run it after an upgrade, and after a change in ios/deps, ios/compat or ios/CMakeLists.txt.
# Takes about three minutes, and seven more the first time. Arguments go to ctest, and nobody looks at the known failures then:
#
#   ios/scripts/core/test-upstream.sh
#   ios/scripts/core/test-upstream.sh -R "^fff_print: .*brim"
#
# What is left out and why is in ios/Core/tests/upstream/CMakeLists.txt. Tests that are known to fail are in known-failures.txt
# beside it. Any other failure is an error, and so is a test on that list that passes. Logs are in ios/build/macosx/upstream/.
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
logs="$ios_dir/build/macosx/upstream"
mkdir -p "$logs"

UPSTREAM_TESTS=ON TARGET=upstream-tests "$ios_dir/scripts/core/build.sh" macosx

# Some tests leave files behind.
TMPDIR="$(mktemp -d)"
export TMPDIR
trap 'rm -rf "$TMPDIR"' EXIT
# Fills new and freed memory, so that reading it does not work by chance. Upstream does not do that.
export MallocPreScribble=1 MallocScribble=1
# Each test is a process of its own, as in upstream's checks.
run=(ctest --test-dir "$ios_dir/build/macosx/core/Core/tests/upstream" --parallel "${JOBS:-$(sysctl -n hw.ncpu)}"
    --no-tests=error --output-on-failure)
if [ $# -gt 0 ]; then
    "${run[@]}" "$@"
    exit
fi
rm -f "$logs/results.xml"
# Failed tests are in the results. Without results nothing ran.
"${run[@]}" --output-junit "$logs/results.xml" > "$logs/tests.log" 2>&1 || [ -s "$logs/results.xml" ] \
    || { tail -20 "$logs/tests.log" >&2; exit 1; }
"$ios_dir/scripts/core/upstream_results.py" "$logs/results.xml" "$ios_dir/Core/tests/upstream/known-failures.txt"
