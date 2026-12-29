#!/bin/zsh
# Builds Display Warmth.app next to this script. With --install, also replaces the copy in ~/Applications and starts it.
set -e
cd "$(dirname "$0")"
APP="build/Display Warmth.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp icon/AppIcon.icns "$APP/Contents/Resources/"
swiftc -O -target arm64-apple-macosx13.0 main.swift Brightness.swift MenuViews.swift -o "$APP/Contents/MacOS/DisplayWarmth" -framework AppKit -framework ColorSync -framework ServiceManagement -framework IOKit
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Display Warmth</string>
  <key>CFBundleDisplayName</key><string>Display Warmth</string>
  <key>CFBundleIdentifier</key><string>local.displaywarmth</string>
  <key>CFBundleExecutable</key><string>DisplayWarmth</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>7</string>
  <key>CFBundleShortVersionString</key><string>1.6</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
[[ "$1" == "--install" ]] || { echo "Built: $PWD/$APP"; exit 0; }
mkdir -p ~/Applications
pkill -x DisplayWarmth || true
for i in {1..50}; do pgrep -x DisplayWarmth >/dev/null || break; sleep 0.1; done  # opening too early fails with error -600
rm -rf ~/Applications/"Display Warmth.app"
cp -R "$APP" ~/Applications/
echo "Installed: ~/Applications/Display Warmth.app"
open ~/Applications/"Display Warmth.app"
