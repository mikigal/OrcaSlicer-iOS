#!/bin/bash
# Prepares a machine of GitHub for "testflight.sh --upload": a keychain with the certificate, the profile, the key for App
# Store Connect, and ios/App/Config/Local.xcconfig. Only for GitHub, because it changes the keychains of the user.
#
# The values come from the secrets of the environment "testflight" in the repository's settings:
#
#   DISTRIBUTION_CERTIFICATE           an "Apple Distribution" certificate with its private key, as .p12 in Base64
#   DISTRIBUTION_CERTIFICATE_PASSWORD  the password of that file
#   PROVISIONING_PROFILE               an "App Store Connect" profile of the app for that certificate, in Base64
#   ASC_KEY                            a team key for App Store Connect with the role App Manager, the text of the .p8
#   ASC_KEY_ID, ASC_ISSUER_ID          its ID and its issuer, for testflight.sh
source "$(dirname "$0")/common.sh"

[[ "${GITHUB_ACTIONS:-}" == "true" ]] || die "This is for GitHub's machines only"
missing=()
for name in DISTRIBUTION_CERTIFICATE DISTRIBUTION_CERTIFICATE_PASSWORD PROVISIONING_PROFILE ASC_KEY ASC_KEY_ID ASC_ISSUER_ID; do
    [[ -n "${!name:-}" ]] || missing+=("$name")
done
((${#missing[@]} == 0)) || die "Secrets are missing in the environment \"testflight\": ${missing[*]}"
umask 077

keychain="$RUNNER_TEMP/signing.keychain-db"
password=$(uuidgen)
certificate="$RUNNER_TEMP/certificate.p12"
base64 --decode <<<"$DISTRIBUTION_CERTIFICATE" >"$certificate"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 21600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$certificate" -k "$keychain" -f pkcs12 -P "$DISTRIBUTION_CERTIFICATE_PASSWORD" -T /usr/bin/codesign >/dev/null
rm "$certificate"
# Without this, codesign asks for the password in a window.
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" login.keychain-db
security find-identity -v -p codesigning "$keychain" | grep -q "Apple Distribution" \
    || die "DISTRIBUTION_CERTIFICATE has no valid Apple Distribution certificate with its private key"

profile="$RUNNER_TEMP/app.mobileprovision"
base64 --decode <<<"$PROVISIONING_PROFILE" >"$profile"
security cms -D -i "$profile" >"$RUNNER_TEMP/profile.plist"
of_profile() { plutil -extract "$1" raw -o - "$RUNNER_TEMP/profile.plist"; }
team=$(of_profile TeamIdentifier.0)
bundle_id=$(sed -n 's/^APP_BUNDLE_ID = //p' "$IOS_DIR/App/Config/Project.xcconfig")
[[ "$(of_profile Entitlements.application-identifier)" == "$team.$bundle_id" ]] || die "PROVISIONING_PROFILE is not for $bundle_id"
[[ "$(of_profile ExpirationDate)" > "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]] || die "PROVISIONING_PROFILE has expired"
profiles="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
mkdir -p "$profiles"
cp "$profile" "$profiles/$(of_profile UUID).mobileprovision"

cat >"$IOS_DIR/App/Config/Local.xcconfig" <<EOF
DEVELOPMENT_TEAM = $team
CODE_SIGN_STYLE = Manual
APP_CODE_SIGN_IDENTITY = Apple Distribution
APP_PROVISIONING_PROFILE = $(of_profile Name)
EOF

printf '%s\n' "$ASC_KEY" >"$RUNNER_TEMP/AuthKey.p8"
echo "ASC_KEY_PATH=$RUNNER_TEMP/AuthKey.p8" >>"$GITHUB_ENV"
note "Ready to sign for $bundle_id; the profile expires on $(of_profile ExpirationDate)"
