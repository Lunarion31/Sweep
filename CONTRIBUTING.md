# Contributing

Thanks for helping make Sweep better.

## Build and test

```bash
ARCHS=arm64 scripts/build.sh   # faster single-architecture build
swift test
```

## Ground rules

- **Safety first.** Sweep moves things to the Trash and never deletes outright, works only inside the home folder, and respects Never Touch. Thinning Time Machine snapshots is the only exception, always behind press and hold. Changes must keep that true, with tests.
- **New cleanup rules are review-only** unless the files are caches an app rebuilds on its own.
- **Recognize folders by their project files**, not by name alone.

## Releasing

Releases are signed for the in-app updater with an Ed25519 key in `~/.config/sweep/update-key` (create one with `swift scripts/update-key.swift new` and put the printed public key in `Sources/SweepCore/Updater.swift`). Keep a backup of that file somewhere safe: without it, installed copies can't verify new versions.

1. Bump `VERSION` and add a section to `CHANGELOG.md`.
2. Commit, then run `scripts/release.sh`. It runs the tests, builds the DMG, tags the version and publishes the GitHub release.
