#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-release}
app="$PWD/dist/DevHarbor.app"
if [[ "$mode" == debug ]]; then
    swift build
    bin="$(swift build --show-bin-path)/DevHarbor"
elif [[ "$mode" == release ]]; then
    for arch in arm64 x86_64; do
        swift build -c release --arch "$arch"
    done
    bin="$PWD/.build/DevHarbor-universal"
    lipo -create .build/{arm64,x86_64}-apple-macosx/release/DevHarbor -output "$bin"
else
    echo "Usage: $0 [debug|release]" >&2
    exit 2
fi
mkdir -p "$app/Contents/"{MacOS,Resources}
swift scripts/icon.swift .build/DevHarbor.iconset
iconutil -c icns .build/DevHarbor.iconset -o "$app/Contents/Resources/DevHarbor.icns"
cp Resources/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
executable="$app/Contents/MacOS/DevHarbor"
cp "$bin" "$executable"
# SwiftPM can add its build toolchain as a runtime search path.
while read -r rpath; do
    if [[ "$rpath" == /* && "$rpath" != /usr/lib/swift ]]; then
        install_name_tool -delete_rpath "$rpath" "$executable"
    fi
done < <(otool -arch all -l "$executable" | awk '/cmd LC_RPATH/{getline; getline; sub(/^ *path /,""); sub(/ \(offset [0-9]+\)$/,""); print}' | sort -u)
if otool -arch all -L "$executable" | grep -E '^[[:space:]]+(/Applications/|/Users/|@rpath/)'; then
    echo "Unexpected dependency" >&2
    exit 1
fi
codesign --force --options runtime --entitlements Resources/DevHarbor.entitlements --sign "${CODESIGN_IDENTITY:--}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
lipo -archs "$executable"
echo "$app"
