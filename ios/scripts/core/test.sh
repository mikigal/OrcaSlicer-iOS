#!/usr/bin/env bash
# Builds the core for macOS and runs its tests. Arguments go to Catch2:
#
#   ios/scripts/core/test.sh
#   ios/scripts/core/test.sh "[presets]"
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
"$ios_dir/scripts/core/build.sh" macosx
tests="$ios_dir/build/macosx/core/Core/tests/core-tests"
if [[ $# -eq 0 ]]; then
    "$tests" "[alone]" # only says something in a process of its own
fi
"$tests" "$@"
