#!/bin/bash
# Makes the app for TestFlight.
#
#   testflight.sh            build the archive without signing and check it; nothing leaves this Mac
#   testflight.sh --upload   sign it, send it to App Store Connect, and tag the commit
#   --packed                 with either: take the packed core as it is. For GitHub, which has just made it
#
# The usual way to send a build is the workflow "iOS TestFlight" on GitHub (.github/workflows/ios-testflight.yml), which runs
# this script. There, testflight-signing.sh provides the certificate, the profile and the key for App Store Connect.
#
# On a Mac, --upload needs DEVELOPMENT_TEAM in ios/App/Config/Local.xcconfig and that team's account in Xcode > Settings >
# Accounts. Xcode may create a certificate and profiles for the team, so ask the owner of the account first.
#
# The licence wants the source of every build that somebody gets. So --upload takes only a commit that is on GitHub, without
# local changes, and tags it. The build number is the number of commits, and App Store Connect takes each only once.
source "$(dirname "$0")/common.sh"

upload=0
packed=0
while (($#)); do
    case "$1" in
        --upload) upload=1 ;;
        --packed) packed=1 ;;
        *) die "unknown option: $1" ;;
    esac
    shift
done

cd "$IOS_DIR"
if ((upload)); then
    [[ -z "$(git status --porcelain)" ]] || die "There are changes that are not committed. The source of the build has to be on GitHub."
    git fetch --quiet origin main
    git merge-base --is-ancestor HEAD origin/main || die "This commit is not on GitHub. Push it first."
fi
build=$(git rev-list --count HEAD)
if ((upload)) && [[ -n "$(git ls-remote --tags origin "refs/tags/testflight-*-$build")" ]]; then
    die "Build $build is in App Store Connect already. Another one needs another commit."
fi

# So that no old engine gets into a release. The simulator's part only where it is in use.
if ((!packed)); then
    note "Packing the core"
    platforms=(iphoneos)
    [[ -d "$BUILD_DIR/iphonesimulator/prefix/lib" ]] && platforms+=(iphonesimulator)
    "$IOS_DIR/scripts/core/package.sh" "${platforms[@]}" >/dev/null
fi
generate_project

settings=$(xcodebuild -showBuildSettings -json -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination "generic/platform=iOS" 2>/dev/null | jq '[.[] | select(.target == "SlicerApp")] | first | .buildSettings')
setting() { jq -r --arg name "$1" '.[$name] // empty' <<<"$settings"; }
version=$(setting MARKETING_VERSION)
team=$(setting DEVELOPMENT_TEAM)
signing=(CODE_SIGNING_ALLOWED=NO)
if ((upload)); then
    [[ -n "$team" ]] || die "DEVELOPMENT_TEAM is missing in ios/App/Config/Local.xcconfig"
    signing=(-allowProvisioningUpdates)
    # Without a key, Xcode uses the account in its settings.
    [[ -z "${ASC_KEY_PATH:-}" ]] || signing+=(-authenticationKeyPath "$ASC_KEY_PATH"
        -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
fi

folder="$BUILD_DIR/TestFlight"
archive="$folder/$APP_NAME-$version-$build.xcarchive"
rm -rf "$archive"
mkdir -p "$folder"
note "Archiving version $version, build $build"
xcodebuild_quiet archive -quiet \
    -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$BUILD_DIR/DerivedDataTestFlight" \
    -archivePath "$archive" \
    CURRENT_PROJECT_VERSION="$build" "${signing[@]}"

# What App Store Connect would refuse, or ask about after every upload.
app="$archive/Products/Applications/$APP_NAME.app"
value() { plutil -extract "$2" raw -o - "$1/Info.plist" 2>/dev/null || true; }
for bundle in "$app" "$app"/Frameworks/*.framework; do
    [[ "$(value "$bundle" CFBundleShortVersionString)" == "$version" && "$(value "$bundle" CFBundleVersion)" == "$build" ]] \
        || die "$(basename "$bundle") does not have version $version ($build)"
done
[[ "$(value "$app" ITSAppUsesNonExemptEncryption)" == "false" ]] || die "The app does not say which encryption it uses"
[[ -d "$app/Frameworks/SlicerEngine.framework/EngineResources" ]] || die "The app has no real engine"
[[ "$(sips -g hasAlpha "$IOS_DIR/App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png")" == *"hasAlpha: no"* ]] \
    || die "The app's icon has an alpha channel"
note "Checked $archive"
((upload)) || exit 0

style="<string>automatic</string>"
if [[ "$(setting CODE_SIGN_STYLE)" == "Manual" ]]; then
    style="<string>manual</string>
	<key>signingCertificate</key>
	<string>Apple Distribution</string>
	<key>provisioningProfiles</key>
	<dict>
		<key>$(setting PRODUCT_BUNDLE_IDENTIFIER)</key>
		<string>$(setting PROVISIONING_PROFILE_SPECIFIER)</string>
	</dict>"
fi
options="$folder/ExportOptions.plist"
cat >"$options" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
	<key>teamID</key>
	<string>$team</string>
	<key>signingStyle</key>
	$style
	<key>manageAppVersionAndBuildNumber</key>
	<false/>
	<key>uploadSymbols</key>
	<true/>
</dict>
</plist>
EOF
note "Sending it to App Store Connect"
xcodebuild_quiet -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" -exportPath "$folder/Export" \
    "${signing[@]}"

tag="testflight-$version-$build"
git tag "$tag"
git push --quiet origin "refs/tags/$tag"
note "Sent version $version ($build) and tagged it as $tag. Apple takes some minutes before it is in TestFlight."
