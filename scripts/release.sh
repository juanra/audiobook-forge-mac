#!/bin/bash
# Runs the tests, builds the app signed with Developer ID, has Apple notarize it and leaves a
# zip that opens on any Mac, and the appcast.xml with which the copies that are
# out find it. It never touches the installed app and publishes nothing.
#
#   scripts/release.sh <new output folder>
#
# Signing and notarizing use the Apple Developer account signed in to Xcode, so
# there is no certificate or password to keep here. The key that signs the feed
# is in the login keychain, under the account cc.nunez.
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

setting() { sed -n "s/^ *$1: //p" project.yml; }
version=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
repo=https://github.com/juanra/audiobook-forge-mac

notes="$out/Audiobook-Forge-$version.md"
awk -v version="$version" '/^## /{on = ($2 == version); next} on' CHANGELOG.md >"$notes"
if ! grep -q '[^[:space:]]' "$notes"; then
    echo "CHANGELOG.md says nothing about $version." >&2
    exit 1
fi

# Before anything is signed or sent to Apple.
swift test

# The copies that are out compare the build number, so the same one would never arrive.
code=$(curl -sSL -o "$out/published.xml" -w '%{http_code}' "$repo/releases/latest/download/appcast.xml")
case $code in
200)
    last=$(sed -n 's/.*<sparkle:version>\([0-9]*\)<.*/\1/p' "$out/published.xml" | sort -n | tail -1)
    if [[ -z $last ]] || ((build <= last)); then
        echo "Build $build has to be higher than the published one (${last:-unreadable})." >&2
        exit 1
    fi
    ;;
404) echo "Nothing is published yet." ;;
*)
    echo "The published feed could not be read (HTTP $code)." >&2
    exit 1
    ;;
esac

# Without these, fetching Sparkle asks for a password in the middle of the build.
packages=(-onlyUsePackageVersionsFromResolvedFile -packageAuthorizationProvider netrc
    -scmProvider system)
archive="$out/AudiobookForge.xcarchive"
xcodebuild -quiet -project AudiobookForge.xcodeproj -scheme AudiobookForge \
    -configuration Release -derivedDataPath "$out/derived" "${packages[@]}" \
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
# The export signs the programs inside Sparkle again. One left as it came could not install.
sparkle="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
for part in "$sparkle/Autoupdate" "$sparkle/Updater.app" "$sparkle"/XPCServices/*.xpc; do
    if ! codesign -dvv "$part" 2>&1 | grep "^Authority=Developer ID Application" >/dev/null; then
        echo "Not signed with Developer ID: $part" >&2
        exit 1
    fi
done

feed="$out/feed"
mkdir "$feed"
zip="$feed/Audiobook-Forge-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
mv "$notes" "$feed/"
tools="$out/derived/SourcePackages/artifacts/sparkle/Sparkle/bin"
"$tools/generate_appcast" --account cc.nunez \
    --embed-release-notes --link "$repo" \
    --download-url-prefix "$repo/releases/download/v$version/" "$feed"
# Only the latest version is in it, so any signature is the one of this zip.
if ! grep -q 'sparkle:edSignature="' "$feed/appcast.xml"; then
    echo "The zip is not signed in the feed." >&2
    exit 1
fi
# The app refuses a feed that is not signed as a whole.
"$tools/sign_update" --account cc.nunez --verify "$feed/appcast.xml"
shasum -a 256 "$zip"
echo "Upload both: $zip $feed/appcast.xml"
