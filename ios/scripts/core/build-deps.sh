#!/usr/bin/env bash
# Builds the third-party libraries into ios/build/<platform>/prefix.
#
#   ios/scripts/core/build-deps.sh                      all platforms, side by side
#   ios/scripts/core/build-deps.sh macosx               one platform: macosx, iphonesimulator, iphoneos
#   TARGET=dep_TBB ios/scripts/core/build-deps.sh ...   one library
#
# Finished libraries are not built again. Logs are in ios/build/<platform>/deps.log.
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
platforms=("$@")
[ ${#platforms[@]} -gt 0 ] || platforms=(macosx iphonesimulator iphoneos)
cores="$(sysctl -n hw.ncpu)"
jobs="${JOBS:-$(( cores / ${#platforms[@]} > 0 ? cores / ${#platforms[@]} : 1 ))}"
target="${TARGET:-deps}"

for platform in "${platforms[@]}"; do
    [ -f "$ios_dir/cmake/$platform.cmake" ] || { echo "Unknown platform: $platform" >&2; exit 2; }
    mkdir -p "$ios_dir/build/$platform"
    cmake -S "$ios_dir/deps" -B "$ios_dir/build/$platform/deps" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$ios_dir/cmake/$platform.cmake" -DSLICER_JOBS="$jobs" \
        > "$ios_dir/build/$platform/deps-configure.log" 2>&1 \
        || { tail -30 "$ios_dir/build/$platform/deps-configure.log" >&2; exit 1; }
done

# Download once, before the platforms start to share the files.
cmake --build "$ios_dir/build/${platforms[0]}/deps" --target downloads -- -j4 > "$ios_dir/build/downloads.log" 2>&1 \
    || { tail -30 "$ios_dir/build/downloads.log" >&2; exit 1; }

pids=()
for platform in "${platforms[@]}"; do
    # -k 0: build everything that can be built, so one run shows every failure.
    cmake --build "$ios_dir/build/$platform/deps" --target "$target" -- -j1 -k 0 \
        > "$ios_dir/build/$platform/deps.log" 2>&1 &
    pids+=($!)
done

status=0
for i in "${!pids[@]}"; do
    if wait "${pids[$i]}"; then
        echo "${platforms[$i]}: ok"
    else
        echo "${platforms[$i]}: FAILED, see ios/build/${platforms[$i]}/deps.log" >&2
        status=1
    fi
done
exit $status
