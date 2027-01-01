#!/bin/bash
# Brings the texts of the code into App/Resources/Localizable.xcstrings. Xcode does this when it builds, xcodebuild does
# not. Build first. New texts then need translations, which a unit test demands; unused ones go or are marked as stale.
#
#   sync_texts.sh [--check]
#
# --check changes nothing and fails when a text is missing in the catalog.
source "$(dirname "$0")/common.sh"

catalog="$IOS_DIR/App/Resources/Localizable.xcstrings"
target="$catalog"
if [[ "${1:-}" == "--check" ]]; then
    folder=$(mktemp -d)
    trap 'rm -rf "$folder"' EXIT
    target="$folder/Localizable.xcstrings"
    cp "$catalog" "$target"
elif (($#)); then
    die "unknown option: $1"
fi

# The compiler lists the texts of every source file. Lists of deleted files stay behind.
args=()
while IFS= read -r list; do
    [[ -f "$(jq -r .source "$list")" ]] && args+=(--stringsdata "$list")
done < <(find "$DERIVED_DATA/Build/Intermediates.noindex/SlicerApp.build/Debug-iphonesimulator/SlicerApp.build" -name '*.stringsdata')
((${#args[@]})) || die "There is no build yet. Run build.sh first."
xcrun xcstringstool sync "$target" "${args[@]}"

if [[ "$target" != "$catalog" ]]; then
    missing=$(jq -rn --slurpfile old "$catalog" --slurpfile new "$target" '($new[0].strings | keys) - ($old[0].strings | keys) | .[] | @json')
    [[ -z "$missing" ]] || die "Localizable.xcstrings lacks these texts, run sync_texts.sh and translate them:"$'\n'"$missing"
fi
