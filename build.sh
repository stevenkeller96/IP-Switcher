#!/bin/bash
# Baut "IP Switcher.app" (Apple Silicon + Intel) nach dist/
set -euo pipefail
cd "$(dirname "$0")"

APP="dist/IP Switcher.app"
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist"

for arch in arm64 x86_64; do
  echo "== swiftc $arch"
  xcrun swiftc -O -parse-as-library \
    -target "$arch-apple-macos13.0" \
    Sources/*.swift -o "dist/IPSwitcher-$arch"
done
lipo -create dist/IPSwitcher-arm64 dist/IPSwitcher-x86_64 -output "$APP/Contents/MacOS/IPSwitcher"
rm dist/IPSwitcher-arm64 dist/IPSwitcher-x86_64

codesign --force --deep --sign - "$APP"
codesign --verify --verbose "$APP"

(cd dist && ditto -c -k --keepParent "IP Switcher.app" "IP-Switcher.zip")
echo "== fertig: dist/IP-Switcher.zip"
