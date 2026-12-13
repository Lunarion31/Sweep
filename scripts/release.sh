#!/bin/bash
# Tags the current VERSION and publishes a GitHub release with the DMG attached.
# Usage: scripts/release.sh   (bump VERSION and CHANGELOG.md first)
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(cat VERSION)
[ -z "$(git status --porcelain)" ] || { echo "Commit your changes first."; exit 1; }
swift test
scripts/make-dmg.sh
NOTES=$(awk "/^## \\[$VERSION\\]/{f=1;next} /^## /{f=0} f" CHANGELOG.md)
git tag -a "v$VERSION" -m "Sweep $VERSION"
git push origin HEAD "v$VERSION"
gh release create "v$VERSION" "dist/Sweep-$VERSION.dmg" "dist/Sweep-$VERSION.dmg.sha256" \
  --title "Sweep $VERSION" --notes "$NOTES"
