# Contributing

Thanks for helping make Sweep better.

## Build and test

```bash
ARCHS=arm64 scripts/build.sh   # faster single-architecture build
swift test
```

## Ground rules

- **Safety first.** Sweep moves things to the Trash and never deletes outright, works only inside the home folder, and respects Never Touch. Changes must keep that true, with tests.
- **New cleanup rules are review-only** unless the files are caches an app rebuilds on its own.
- **Recognize folders by their project files**, not by name alone.

## Releasing

1. Bump `VERSION` and add a section to `CHANGELOG.md`.
2. Commit, then run `scripts/release.sh`. It runs the tests, builds the DMG, tags the version and publishes the GitHub release.
