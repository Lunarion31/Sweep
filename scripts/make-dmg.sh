#!/bin/bash
# Builds Sweep.app and packages it as dist/Sweep-<version>.dmg with a drag-to-Applications layout.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(cat VERSION)
[ "${SKIP_BUILD:-0}" = 1 ] || scripts/build.sh
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R Sweep.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir -p dist
DMG="dist/Sweep-$VERSION.dmg"
rm -f "$DMG"
hdiutil create -volname "Sweep $VERSION" -srcfolder "$STAGE" -fs HFS+ -format ULFO -ov "$DMG" >/dev/null
codesign --force -s - "$DMG"
(cd dist && shasum -a 256 "Sweep-$VERSION.dmg" | tee "Sweep-$VERSION.dmg.sha256")
if [ -f "$HOME/.config/sweep/update-key" ]; then
  swift scripts/update-key.swift sign "$DMG" > "$DMG.sig"
  echo "Signed $DMG for the updater"
fi
echo "Made $(pwd)/$DMG"
