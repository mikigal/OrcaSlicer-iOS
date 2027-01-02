#!/usr/bin/env bash
# Packs the core, the print hosts and every library they need into ios/build/SlicerCore.xcframework, for the Xcode project:
#
#   ios/scripts/core/package.sh                    simulator and device
#   ios/scripts/core/package.sh iphonesimulator    one platform only
#
# Builds the core first. Only the functions of slicer_core.h and printer_hosts.h stay visible, so nothing in the engine can
# clash with the app or keep unused code alive. The app's scripts use the real core as soon as this file exists.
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
    grep -ohE '\b(sc|ph)_[a-z0-9_]+\(' "$ios_dir/Core/include/slicer_core.h" "$ios_dir/Printers/Hosts/include/printer_hosts.h" \
        | tr -d '(' | sort -u | sed 's/^/_/' > "$out/exports.txt"

    # The libraries are the ones slicer-cli is linked with, and the print hosts need no others. GMP is written in assembly,
    # which the linker can only take as a whole. One such file in SlicerCore.o, and nothing in there could be dropped from
    # the app any more.
    local archives=() whole=() archive
    while IFS= read -r archive; do
        [[ "$archive" == /* ]] || archive="$core/$archive"
        case "$archive" in
            */libslicer_core.a) ;;
            */libgmp.a) whole+=("$archive") ;;
            *) archives+=("$archive") ;;
        esac
    done < <(ninja -C "$core" -t commands slicer-cli | tail -1 | tr ' ' '\n' | grep '\.a$' | awk '!seen[$0]++')

    xcrun --sdk "$1" clang++ -target "$target" -r -nostdlib -Wl,-exported_symbols_list,"$out/exports.txt" \
        -Wl,-force_load,"$core/Core/libslicer_core.a" -Wl,-force_load,"$core/Printers/Hosts/libprinter_hosts.a" "${archives[@]}" \
        -o "$out/SlicerCore.o"
    if ! otool -hv "$out/SlicerCore.o" | grep -q SUBSECTIONS_VIA_SYMBOLS; then
        echo "$1: a library with assembly is in SlicerCore.o, so the app would keep code that nobody uses" >&2
        return 1
    fi
    xcrun --sdk "$1" libtool -static -no_warning_for_no_symbols -o "$out/libSlicerCore.a" "$out/SlicerCore.o" "${whole[@]}"
    rm "$out/SlicerCore.o"

    # What stays in an app after the linker has dropped the code that nobody uses.
    local used
    xcrun --sdk "$1" clang++ -target "$target" -dynamiclib -Wl,-dead_strip -Wl,-exported_symbols_list,"$out/exports.txt" \
        -Wl,-force_load,"$out/libSlicerCore.a" -liconv -lz -framework CoreFoundation -framework Foundation -framework ModelIO \
        -framework Security -o "$out/check.dylib"
    used="$(nm -u "$out/check.dylib")"
    rm "$out/check.dylib"
    # Private system calls, for which App Store review can reject the app. ios/deps/boost_user.hpp keeps them out of Boost.
    if grep ulock <<< "$used"; then
        echo "$1: the core uses private system calls; run build-deps.sh again" >&2
        return 1
    fi
    # Apple wants a reason for asking how much space is free. Only Boost's log files do, which the core never writes.
    if grep -E '_f?stat(v?fs)' <<< "$used"; then
        echo "$1: the core asks for the free space of the disk" >&2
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
