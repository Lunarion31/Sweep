#!/bin/bash
# Tags the current VERSION and publishes a GitHub release with the DMG attached.
# Usage: scripts/release.sh   (bump VERSION and CHANGELOG.md first)
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(cat VERSION)
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first."; exit 1; }
[ -f "$HOME/.config/sweep/update-key" ] || { echo "No release key in ~/.config/sweep/update-key; installed copies couldn't update."; exit 1; }
swift test
SWEEP_SIGN=- scripts/make-dmg.sh
NOTES=$(awk "/^## \\[$VERSION\\]/{f=1;next} /^## /{f=0} f" CHANGELOG.md)
git tag -a "v$VERSION" -m "Sweep $VERSION"
git push origin HEAD "v$VERSION"
gh release create "v$VERSION" "dist/Sweep-$VERSION.dmg" "dist/Sweep-$VERSION.dmg.sha256" "dist/Sweep-$VERSION.dmg.sig" \
  --title "Sweep $VERSION" --notes "$NOTES"
