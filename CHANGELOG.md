# Changelog

All notable changes to Sweep are listed here. Versions follow [Semantic Versioning](https://semver.org).

## [1.3.2] - 2026-12-24

- Scans are 3 to 5 times faster: Sweep reads the disk with several threads, so the storage chart is ready in about 23 seconds instead of 77, and Large Files, Duplicates and Smart Cleanup finish in under 20. Thanks to @Soham407
- Large Files and Duplicates no longer offer files inside apps and photo libraries
- Connected iPhones and network drives no longer slow down or count in the storage chart
- Sweep lets you know once that it's now available for Windows and Linux

## [1.3.1] - 2026-12-15

- Click Memory in the menu bar panel to see the apps using the most memory, their helpers and browser tabs included, and quit one right there. Thanks to @Karahann for this, Sweep's first outside contribution

## [1.3.0] - 2026-12-14

- Sweep for Windows and Linux: a native app with Clean Up, Smart Cleanup (with Ask an AI), Uninstall Apps, Large Files, Duplicates, Storage Map and Recently Removed. Download the .zip for Windows, or the .deb or .tar.gz for Linux
- Ask Sweep about any folder in Storage Map, with a preview of exactly what's sent
- Storage Map explains what it can't see, such as apps installed for everyone, macOS and snapshots
- Buttons and the sidebar use the new Vitrum glass
- Settings is easier to scan: every section shares one layout
- Sweep uses almost no CPU while idle

## [1.2.1] - 2026-12-13

- Uninstalling moves the app first and only removes its files once the app is gone. If macOS blocks it, Sweep says so, links to App Management and removes nothing
- An app's page closes once it's uninstalled
- Smart Cleanup scrolls smoothly with hundreds of items, and skips files inside .git and node_modules
- AI notes name the other file instead of saying "item 29"
- Sweep reads your OpenRouter key from Keychain once per launch, so it asks for access far less often

## [1.2.0] - 2026-12-13

- Smart Cleanup sorts Downloads, Desktop, big files and leftovers from removed apps into Looks like trash, You can probably delete, Your call, Looks important and Belongs to an app. Ask an AI to explain each item and say which app it's for
- Uninstall Apps removes an app together with its settings, caches, containers, logs and login items, and finds leftovers from apps you already removed
- Review files or uninstall apps from anywhere: Finder's Services menu, dropping on the Dock icon, the menu bar panel, ⌘O and ⇧⌘U
- Storage Map updates more smoothly, scanning is faster, and the glass look is refreshed

## [1.1.4] - 2026-12-13

- Buttons share one look across the app, on Liquid Glass where available, with solid versions for Reduce Transparency and older macOS

- Sizes now match `du` everywhere: a file with several hard links counts once (this could inflate folders like Spotlight's metadata store several times over), and folder sizes include the folders' own blocks
- One shared disk walker for the storage bar, Storage Map, category browser, Clean Up, Large Files, Duplicates and the CLI, about twice as fast as before
- Duplicates no longer lists hard links to the same file as copies, since removing one frees nothing
- The CLI notes that emptying the Trash can free less than the listed size

## [1.1.3] - 2026-12-13

- Installing an update now quits and relaunches Sweep instead of waiting until you quit it yourself

## [1.1.2] - 2026-12-13

- AI reviews show one row per item with a High, Medium or Low tag instead of raw markdown

## [1.1.1] - 2026-12-13

- Ask an AI uses OpenRouter instead of NVIDIA's API. A key saved in 1.1.0 or earlier carries over.

## [1.1.0] - 2026-12-13

- Sweep updates itself: it checks GitHub daily (or from Sweep › Check for Updates…), shows the release notes, and installs and relaunches with one click
- Updates are verified with an Ed25519 signature before anything is installed
- Copies running 1.0.0 need to download 1.1.0 by hand once; later versions arrive in the app

## [1.0.0] - 2026-12-13

First public release.

- Clean Up for app caches, logs, Xcode and simulator data, and package manager caches, with safe and review-only categories
- Recognizes old build and dependency folders from about 20 ecosystems, confirmed by each project's own files
- Recognizes games and bottles from Steam, CrossOver, Obelisk, Prism Launcher, Heroic and Whisky, with Uninstall in the launcher
- Storage Map, Large Files, Duplicates, Compress with 7-Zip, and Archives history
- Smart Removals: a local check for game saves and backups before anything goes to the Trash, plus an optional AI review
- Recently Removed with Put Back, a menu bar app, the `sweep` CLI and a ⌥⌘S shortcut
