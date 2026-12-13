#!/bin/bash
# Builds Sweep.app (menu bar + window app) with the `sweep` CLI inside it.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
BIN=$(swift build -c release --show-bin-path)
mkdir -p .build/Sweep.iconset
swiftc -target "$(uname -m)-apple-macos14.0" Sources/SweepApp/Mark.swift Tools/Icon.swift -o .build/icon-renderer
.build/icon-renderer
iconutil -c icns .build/Sweep.iconset -o .build/Sweep.icns
APP=Sweep.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/SweepApp" "$APP/Contents/MacOS/Sweep"
cp "$BIN/sweep" "$APP/Contents/Resources/sweep"
cp .build/Sweep.icns "$APP/Contents/Resources/"
cp -R Fonts "$APP/Contents/Resources/Fonts"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIconFile</key><string>Sweep.icns</string>
  <key>CFBundleName</key><string>Sweep</string>
  <key>CFBundleDisplayName</key><string>Sweep</string>
  <key>CFBundleIdentifier</key><string>local.sweep</string>
  <key>CFBundleExecutable</key><string>Sweep</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>ATSApplicationFontsPath</key><string>Fonts</string>
</dict></plist>
PLIST
# Stable designated requirement, so macOS keeps privacy permissions across rebuilds.
codesign --force --deep -s - -r='designated => identifier "local.sweep"' "$APP"
echo "Built $(pwd)/$APP"
