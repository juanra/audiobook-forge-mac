#!/bin/bash
# Builds the app signed with Developer ID, has Apple notarize it and leaves a
# zip that opens on any Mac. It never touches the installed app.
#
#   scripts/release.sh <new output folder>
#
# Signing and notarizing use the Apple Developer account signed in to Xcode, so
# there is no certificate or password to keep here.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
out=${1:?usage: scripts/release.sh <new output folder>}
if [[ -e $out ]]; then
    echo "$out already exists; give a new folder." >&2
    exit 1
fi
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$root"

archive="$out/AudiobookForge.xcarchive"
xcodebuild -quiet -project AudiobookForge.xcodeproj -scheme AudiobookForge \
    -configuration Release -derivedDataPath "$out/derived" \
    -archivePath "$archive" archive
xcodebuild -quiet -exportArchive -archivePath "$archive" \
    -exportOptionsPlist scripts/ExportOptions.plist -exportPath "$out/upload" \
    -allowProvisioningUpdates

# Apple usually answers in a minute or two. Anything but "still processing" is final.
log="$out/notarized.log"
deadline=$((SECONDS + 1800))
until xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$out/app" >"$log" 2>&1; do
    if ! grep -q "is processing and not ready" "$log" || ((SECONDS > deadline)); then
        cat "$log" >&2
        exit 1
    fi
    sleep 10
done

app="$out/app/Audiobook Forge.app"
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
spctl -a -vv "$app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
zip="$out/Audiobook-Forge-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
shasum -a 256 "$zip"
