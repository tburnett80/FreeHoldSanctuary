#!/usr/bin/env bash
# Builds the release app and uploads it to App Store Connect for TestFlight. Needs a Mac with Xcode.
#
# The TestFlight workflow runs this. From the environment:
#   APPLE_TEAM_ID   the developer team
#   ASC_KEY_ID      the App Store Connect API key's ID
#   ASC_ISSUER_ID   the issuer ID shown with the team's keys
#   ASC_KEY_FILE    path of the downloaded .p8 file
#   BUILD_NUMBER    higher than any build uploaded before for this version
set -euo pipefail

: "${APPLE_TEAM_ID:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_FILE:?}" "${BUILD_NUMBER:?}"

cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Unsigned: the export below signs. Signing here too would make a new development certificate on every CI run.
xcodebuild archive \
    -project FreeHoldSanctuary.xcodeproj -scheme FreeHoldSanctuary -configuration Release \
    -destination 'generic/platform=iOS' -archivePath "$work/app.xcarchive" \
    CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CURRENT_PROJECT_VERSION="$BUILD_NUMBER"

cat > "$work/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key><string>app-store-connect</string>
    <key>destination</key><string>upload</string>
    <key>teamID</key><string>$APPLE_TEAM_ID</string>
    <key>signingStyle</key><string>automatic</string>
    <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

# Signs with Apple's cloud-managed distribution certificate, so no certificate or profile is kept anywhere.
xcodebuild -exportArchive \
    -archivePath "$work/app.xcarchive" -exportOptionsPlist "$work/export.plist" -exportPath "$work/export" \
    -allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_FILE" \
    -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"
