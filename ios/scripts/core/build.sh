#!/usr/bin/env bash
# Builds the slicing engine and our core into ios/build/<platform>/core.
#
#   ios/scripts/core/build.sh               macosx
#   ios/scripts/core/build.sh iphoneos      one or more of: macosx, iphonesimulator, iphoneos
#   TARGET=libslic3r ios/scripts/core/build.sh ...
#
# Needs the libraries from build-deps.sh. Logs are in ios/build/<platform>/core.log.
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
platforms=("$@")
[ ${#platforms[@]} -gt 0 ] || platforms=(macosx)

cores="$(sysctl -n hw.ncpu)"
jobs="${JOBS:-$(( cores / ${#platforms[@]} > 0 ? cores / ${#platforms[@]} : 1 ))}"

build() {
    cmake -S "$ios_dir" -B "$ios_dir/build/$1/core" -G Ninja -DCMAKE_TOOLCHAIN_FILE="$ios_dir/cmake/$1.cmake" \
            -DSLICER_UPSTREAM_TESTS="${UPSTREAM_TESTS:-OFF}" \
        && cmake --build "$ios_dir/build/$1/core" --target "${TARGET:-all}" -- -k 0 -j "$jobs"
}

pids=()
for platform in "${platforms[@]}"; do
    [ -f "$ios_dir/cmake/$platform.cmake" ] || { echo "Unknown platform: $platform" >&2; exit 2; }
    [ -d "$ios_dir/build/$platform/prefix/lib" ] || { echo "$platform: run build-deps.sh first" >&2; exit 1; }
    build "$platform" > "$ios_dir/build/$platform/core.log" 2>&1 &
    pids+=($!)
done

status=0
for i in "${!pids[@]}"; do
    platform="${platforms[$i]}"
    if wait "${pids[$i]}"; then
        echo "$platform: ok"
    else
        echo "$platform: FAILED, see ios/build/$platform/core.log" >&2
        grep -E "error:|CMake Error|Undefined symbols" "$ios_dir/build/$platform/core.log" | sort -u | head -20 >&2 || true
        status=1
    fi
done
exit $status
