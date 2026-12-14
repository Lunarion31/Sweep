#!/bin/bash
# Builds Sweep.app (menu bar + window app) with the `sweep` CLI inside it.
# Universal (Apple silicon + Intel). Set ARCHS="arm64" for a faster local build.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(cat VERSION)
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 1)
ARCH_FLAGS=()
for a in ${ARCHS:-arm64 x86_64}; do ARCH_FLAGS+=(--arch "$a"); done
swift build -c release "${ARCH_FLAGS[@]}"
BIN=$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)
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
test -s "$BIN/Vitrum_Vitrum.bundle/Contents/Resources/default.metallib"
ditto "$BIN/Vitrum_Vitrum.bundle" "$APP/Contents/Resources/Vitrum_Vitrum.bundle"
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
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>ATSApplicationFontsPath</key><string>Fonts</string>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>Item</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>None</string>
    <key>LSItemContentTypes</key><array><string>public.item</string><string>public.folder</string><string>com.apple.application-bundle</string></array>
  </dict></array>
  <key>NSServices</key><array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Review with Sweep</string></dict>
      <key>NSMessage</key><string>reviewFiles</string>
      <key>NSSendFileTypes</key><array><string>public.item</string></array>
      <key>NSRequiredContext</key><dict/>
    </dict>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Uninstall with Sweep</string></dict>
      <key>NSMessage</key><string>uninstallApp</string>
      <key>NSSendFileTypes</key><array><string>com.apple.application-bundle</string></array>
      <key>NSRequiredContext</key><dict/>
    </dict>
  </array>
  <key>NSHumanReadableCopyright</key><string>© $(date +%Y) Lunarion31. GPL-3.0.</string>
</dict></plist>
PLIST
# Local builds use your Apple Development certificate when there is one, so Keychain's
# "Always Allow" and privacy permissions survive rebuilds. Releases set SWEEP_SIGN=- (ad-hoc),
# which keeps the certificate's name and email out of public downloads.
SIGN="${SWEEP_SIGN:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/{print $2; exit}')}"
if [ -n "$SIGN" ] && [ "$SIGN" != "-" ]; then
  codesign --force --deep -s "$SIGN" "$APP"
else
  # Stable designated requirement, so macOS keeps privacy permissions across rebuilds.
  codesign --force --deep -s - -r='designated => identifier "local.sweep"' "$APP"
fi
echo "Built $(pwd)/$APP"
