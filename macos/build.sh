#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --jobs 4 --product MeekerArchive
bin="$(swift build -c release --show-bin-path)"
contents=".build/Meeker Archive.app/Contents"
icons=".build/Meeker.iconset"
mkdir -p "$contents/MacOS" "$contents/Resources" "$icons"
cp "$bin/MeekerArchive" "$contents/MacOS/"
cp Info.plist "$contents/"
sourceIcon="../ios/Meeker/Resources/Assets.xcassets/AppIcon.appiconset/icon-default.png"
for size in 16 32 128 256 512; do
    sips -Z "$size" "$sourceIcon" --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -Z "$((size * 2))" "$sourceIcon" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns "$icons" --output "$contents/Resources/Meeker.icns"
plutil -lint "$contents/Info.plist"
plutil -lint Archive.entitlements
codesign --force --sign - --timestamp=none --entitlements Archive.entitlements "${contents%/Contents}"
codesign --verify --strict "${contents%/Contents}"
echo "Built macos/.build/Meeker Archive.app"
