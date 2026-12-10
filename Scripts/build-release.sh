#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

bash Scripts/prepare-engine.sh
stage=$(mktemp -d "$PWD/build/release.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
release="$stage/Turnline-release"
archive="$release/Turnline.xcarchive"
mkdir -p "$release" "$stage/ipa/Payload"

xcodebuild archive -project Turnline.xcodeproj -scheme Turnline -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' -archivePath "$archive" \
    -derivedDataPath "$PWD/.build/Release" "CURRENT_PROJECT_VERSION=${BUILD_NUMBER:-1}" \
    SKIP_INSTALL=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= \
    TURNLINE_EXTRA_FLAGS=-Wl,-no_adhoc_codesign

app="$archive/Products/Applications/Turnline.app"
test "$(xcrun lipo -archs "$app/Turnline")" = arm64
xcrun vtool -show-build "$app/Turnline"
if [[ -d $app/_CodeSignature || -f $app/embedded.mobileprovision ]] || \
    xcrun otool -l "$app/Turnline" | awk '$1 == "cmd" && $2 == "LC_CODE_SIGNATURE" { found=1 } END { exit !found }'; then
    echo 'Expected an unsigned Release app.' >&2
    exit 1
fi

ditto "$app" "$stage/ipa/Payload/Turnline.app"
ditto -c -k --keepParent "$stage/ipa/Payload" "$release/Turnline-unsigned.ipa"
unzip -tq "$release/Turnline-unsigned.ipa"
(cd "$release" && shasum -a 256 Turnline-unsigned.ipa > Turnline-unsigned.ipa.sha256)
ditto -c -k --keepParent "$release" "$stage/Turnline-release.zip"
unzip -tq "$stage/Turnline-release.zip"
mv "$release/Turnline-unsigned.ipa" "$release/Turnline-unsigned.ipa.sha256" "$stage/Turnline-release.zip" build/
(cd build && shasum -a 256 Turnline-release.zip > Turnline-release.zip.sha256)
