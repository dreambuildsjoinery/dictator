#!/bin/bash
# Usage: bash mac/build.sh [full version]. Runs on a Mac with Xcode. Makes out/Dictator.app and out/Dictator-Mac.zip.
set -e
cd "$(dirname "$0")"; OUT=../out; V=${1:-$(cat ../VERSION).0.0}; A=$OUT/Dictator.app
rm -rf "$A"; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$OUT/i.iconset"
for arch in arm64 x86_64; do swiftc -swift-version 5 -O -target $arch-apple-macos14 -o "$OUT/d-$arch" src/*.swift; done
lipo -create "$OUT/d-arm64" "$OUT/d-x86_64" -output "$A/Contents/MacOS/Dictator"; rm "$OUT"/d-*
sed "s/VERSION/$V/" Info.plist > "$A/Contents/Info.plist"
for s in 16 32 128 256 512; do sips -z $s $s icon.png --out "$OUT/i.iconset/icon_${s}x$s.png" >/dev/null; sips -z $((s*2)) $((s*2)) icon.png --out "$OUT/i.iconset/icon_${s}x$s@2x.png" >/dev/null; done
iconutil -c icns "$OUT/i.iconset" -o "$A/Contents/Resources/Dictator.icns"; rm -r "$OUT/i.iconset"
# "-" seals the app without naming a maker. SIGN_AS names a certificate, when there is one.
codesign --force --options runtime --entitlements Dictator.entitlements --sign "${SIGN_AS:--}" "$A"
codesign --verify --deep --strict "$A"
rm -f "$OUT/Dictator-Mac.zip"; ditto -c -k --keepParent "$A" "$OUT/Dictator-Mac.zip"
printf '{"version":"%s","sha256":"%s"}\n' "$V" "$(shasum -a 256 "$OUT/Dictator-Mac.zip" | cut -d' ' -f1)" > "$OUT/version-mac.json"
cat "$OUT/version-mac.json"
