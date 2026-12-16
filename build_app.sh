#!/bin/sh
set -eu
ROOT="$HOME/Автоматизация/dj-copilot"
APP="$ROOT/ZEROUONE Copilot.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>ZEROUONE Copilot</string>
  <key>CFBundleDisplayName</key>
  <string>ZEROUONE Copilot</string>
  <key>CFBundleIdentifier</key>
  <string>local.zerouone.dj-copilot</string>
  <key>CFBundleVersion</key>
  <string>1.0.0</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleExecutable</key>
  <string>ZEROUONE Copilot</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

swiftc -O \
  -framework AppKit -framework SwiftUI -framework Foundation \
  "$ROOT/Sources/main.swift" \
  -o "$APP/Contents/MacOS/ZEROUONE Copilot"
echo "Built: $APP"
