#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
./scripts/build.sh release
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
name="DevHarbor-$version-universal"
lipo dist/DevHarbor.app/Contents/MacOS/DevHarbor -verify_arch arm64 x86_64
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cd dist
ditto -c -k --sequesterRsrc --keepParent DevHarbor.app "$name.zip"
ditto DevHarbor.app "$stage/DevHarbor.app"
ln -s /Applications "$stage/Applications"
hdiutil create -ov -format UDZO -volname DevHarbor -srcfolder "$stage" "$name.dmg"
hdiutil verify "$name.dmg"
unzip -tq "$name.zip"
shasum -a 256 "$name.zip" "$name.dmg" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
