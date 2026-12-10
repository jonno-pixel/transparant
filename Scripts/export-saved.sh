#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

saved=${1:?Supply the path to Turnline-release.zip}
options=${2:-"$HOME/export_options.plist"}
mkdir -p build
stage=$(mktemp -d "$PWD/build/export.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto -x -k "$saved" "$stage"
release="$stage/Turnline-release"
(cd "$release" && shasum -a 256 -c Turnline-unsigned.ipa.sha256)
python3 Scripts/prepare-signing.py "$release/Turnline.xcarchive" "$release/Turnline-unsigned.ipa" "$options" "$stage"

xcodebuild -exportArchive -archivePath "$release/Turnline.xcarchive" \
    -exportPath "$stage/signed" -exportOptionsPlist "$stage/Turnline-export.plist"
set -- "$stage/signed/"*.ipa
if [[ $# != 1 || ! -f $1 ]]; then
    echo 'Expected exactly one exported App Store IPA.' >&2
    exit 1
fi
python3 Scripts/verify-pair.py "$1" "$release/Turnline-unsigned.ipa" | tee "$stage/Turnline-pair.txt"
mv "$1" build/Turnline-AppStore.ipa
mv "$stage/Turnline-pair.txt" build/Turnline-pair.txt
(cd build && shasum -a 256 Turnline-AppStore.ipa > Turnline-AppStore.ipa.sha256)
