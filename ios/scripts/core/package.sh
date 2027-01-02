#!/usr/bin/env bash
# Packs the core and every library it needs into ios/build/SlicerCore.xcframework, for the Xcode project:
#
#   ios/scripts/core/package.sh                    simulator and device
#   ios/scripts/core/package.sh iphonesimulator    one platform only
#
# Builds the core first. Only the functions of slicer_core.h stay visible, so nothing in the engine can clash with the
# app or keep unused code alive. The app's scripts use the real core as soon as this file exists.
set -euo pipefail

ios_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
platforms=("$@")
[ ${#platforms[@]} -gt 0 ] || platforms=(iphonesimulator iphoneos)
output="$ios_dir/build/SlicerCore.xcframework"

"$ios_dir/scripts/core/build.sh" "${platforms[@]}"

pack() {
    local core="$ios_dir/build/$1/core" out="$ios_dir/build/$1/package" target
    case "$1" in
        iphonesimulator) target=arm64-apple-ios26.0-simulator ;;
        iphoneos) target=arm64-apple-ios26.0 ;;
        *) echo "$1 is not a platform of the app" >&2; return 2 ;;
    esac
    rm -rf "$out"
    mkdir -p "$out"
    grep -oE '\bsc_[a-z0-9_]+\(' "$ios_dir/Core/include/slicer_core.h" | tr -d '(' | sort -u | sed 's/^/_/' > "$out/exports.txt"

    # The libraries are the ones slicer-cli is linked with.
    local archives=() archive
    while IFS= read -r archive; do
        [[ "$archive" == /* ]] || archive="$core/$archive"
        [[ "$archive" == */libslicer_core.a ]] || archives+=("$archive")
    done < <(ninja -C "$core" -t commands slicer-cli | tail -1 | tr ' ' '\n' | grep '\.a$' | awk '!seen[$0]++')

    xcrun --sdk "$1" clang++ -target "$target" -r -nostdlib -Wl,-exported_symbols_list,"$out/exports.txt" \
        -Wl,-force_load,"$core/Core/libslicer_core.a" "${archives[@]}" -o "$out/SlicerCore.o"
    xcrun --sdk "$1" libtool -static -o "$out/libSlicerCore.a" "$out/SlicerCore.o"
    rm "$out/SlicerCore.o"

    # Private system calls, for which App Store review can reject the app. ios/deps/boost_user.hpp keeps them out of Boost.
    local undefined
    undefined="$(nm -u "$out/libSlicerCore.a")"
    if grep ulock <<< "$undefined"; then
        echo "$1: the core uses private system calls; run build-deps.sh again" >&2
        return 1
    fi
}

pids=()
arguments=()
for platform in "${platforms[@]}"; do
    pack "$platform" &
    pids+=($!)
    arguments+=(-library "$ios_dir/build/$platform/package/libSlicerCore.a")
done
for pid in "${pids[@]}"; do wait "$pid"; done

rm -rf "$output"
xcodebuild -create-xcframework "${arguments[@]}" -output "$output" > /dev/null
echo "$output"
