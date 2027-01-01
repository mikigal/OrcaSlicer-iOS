#!/usr/bin/env bash
# Builds the core for macOS and runs its tests. Arguments go to Catch2:
#
#   ios/scripts/core/test.sh
#   ios/scripts/core/test.sh "[presets]"
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
"$ios_dir/scripts/core/build.sh" macosx
"$ios_dir/build/macosx/core/Core/tests/core-tests" "$@"
