#!/bin/bash
# Runs the UI tests on the three project simulators and exports their screenshots to ios/build/Screenshots/<simulator>/.
#
#   screenshots.sh [extra test.sh arguments, for example -- -only-testing:SlicerAppUITests/AppShellUITests]
source "$(dirname "$0")/common.sh"

args=("$@")
((${#args[@]})) || args=(-- -only-testing:SlicerAppUITests)

status=0
for kind in default small ipad; do
    flag=()
    [[ "$kind" == "default" ]] || flag=("--$kind")
    "$APP_SCRIPTS_DIR/test.sh" "${flag[@]+"${flag[@]}"}" "${args[@]}" || status=$?

    out="$BUILD_DIR/Screenshots/$kind"
    rm -rf "$out"
    mkdir -p "$out"
    xcrun xcresulttool export attachments --path "$BUILD_DIR/TestResults/latest.xcresult" --output-path "$out" >/dev/null
    # xcresulttool names files by UUID. Give screenshots the names from the tests. Failed tests add their own files.
    jq -r '.[].attachments[] | select(.exportedFileName | endswith(".png"))
        | [.exportedFileName, .suggestedHumanReadableName] | @tsv' "$out/manifest.json" |
        while IFS=$'\t' read -r file name; do
            mv "$out/$file" "$out/$(sed -E 's/_[0-9]+_[0-9A-Fa-f-]{36}//' <<<"$name")"
        done
    rm -f "$out/manifest.json"
    # What a failed test leaves behind: videos, element trees, details.
    mkdir -p "$out/failures"
    find "$out" -maxdepth 1 -type f ! -name '*-*.png' -exec mv {} "$out/failures/" \;
    find "$out" -maxdepth 1 -type f -name '????????-????-????-????-????????????*' -exec mv {} "$out/failures/" \;
    rmdir "$out/failures" 2>/dev/null || true
    note "Screenshots: $out"
done
exit $status
