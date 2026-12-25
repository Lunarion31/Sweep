<div align="center">

# Sweep

**A free, native Mac cleaner and storage monitor.**<br>
See what's using your disk, clear what's safe, and never lose something you meant to keep.

[**Download for Mac**](https://github.com/Lunarion31/Sweep/releases/latest) · macOS 14 or later · Apple silicon and Intel · Free and open source

[![Latest release](https://img.shields.io/github/v/release/Lunarion31/Sweep?label=release)](https://github.com/Lunarion31/Sweep/releases/latest)
[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](LICENSE)

![Sweep's Clean Up screen](Previews/Cleanup.png)

</div>

## Highlights

- **Nothing is deleted outright.** Everything goes to the Trash, and you can put it back from Recently Removed. Time Machine snapshots are the one exception, since macOS can only remove them for good
- **Hold to confirm.** Removal needs a deliberate press and hold, not a stray click.<br><img src="Previews/Hold.gif" width="382" alt="Hold to move to Trash">
- **Works only inside your home folder.** Key folders like Documents, Desktop and Library are protected, and the Never Touch list keeps anything else safe. Time Machine snapshots belong to the whole disk, so thinning them is the exception here too
- **Knows your tools.** Sweep recognizes build folders from about 20 ecosystems and games installed by launchers like Steam.
- **Native and fast.** Built with SwiftUI. There's a menu bar app, a main window, a `sweep` CLI and a global ⌥⌘S shortcut.

## Install

1. Download **Sweep-x.y.z.dmg** from the [latest release](https://github.com/Lunarion31/Sweep/releases/latest).
2. Open it and drag **Sweep** into **Applications**.
3. Open Sweep. Press ⌥⌘S anytime to bring it back.

**If macOS says it can't verify Sweep:** Sweep isn't notarized by Apple yet. Click **Done**, then open **System Settings › Privacy & Security**, scroll down and click **Open Anyway** next to the Sweep message. You only need to do this once.

**Updates:** Sweep checks GitHub once a day and offers new versions with their release notes. Choose **Install and Relaunch**, or use **Sweep › Check for Updates…** anytime. Every update is checked against Sweep's release signature before it's installed. You can turn off daily checks in Settings.

**Optional:** give Sweep Full Disk Access in **System Settings › Privacy & Security** so it can measure protected folders such as iPhone backups.

### Windows and Linux

Sweep for Windows and Linux is a native Rust app with Clean Up, Smart Cleanup, Uninstall Apps, Large Files, Duplicates, Storage Map and Recently Removed.

- **Windows:** download **Sweep-x.y.z-windows-x64.zip**, unzip it and run **Sweep.exe**. Windows may show a SmartScreen warning because Sweep isn't signed: choose **More info › Run anyway**.
- **Debian, Ubuntu and similar:** download **Sweep-x.y.z-linux-x64.deb** and open it, or run `sudo apt install ./Sweep-x.y.z-linux-x64.deb`.
- **Other distributions:** download **Sweep-x.y.z-linux-x64.tar.gz**, unpack it and run `Sweep/sweep`.

Uninstall Apps runs each program's own uninstaller first (on Linux through Flatpak, Snap or your package manager, which asks for your password), then offers to move what it left in AppData or `~/.config`, `~/.cache` and `~/.local/share` to the Trash. The OpenRouter key for Ask an AI and Ask Sweep is kept in Windows Credential Manager or your desktop's keyring. These versions don't update themselves yet; download new releases from GitHub.

To build them: `cd desktop && cargo build --release`. On Linux, install GTK 3, X11/Wayland and D-Bus development packages first (see `.github/workflows/desktop.yml`).

### Build from source

Requires Xcode 26 or later with the Metal toolchain. Sweep includes the Vitrum SwiftUI renderer in `Vendor/Vitrum`. The build script bundles its compiled glass shader with the Mac app.

```bash
git clone https://github.com/Lunarion31/Sweep.git
cd Sweep
scripts/build.sh        # makes Sweep.app
scripts/make-dmg.sh     # makes dist/Sweep-<version>.dmg
```

## Features

### Clean Up
Clean Up finds caches, logs, Xcode DerivedData, simulator caches and package manager caches (Homebrew, npm, pip, Yarn, Cargo). Only items marked **Safe** are ticked by default. The caches of apps that are running are skipped.

These are listed for review but never ticked:
- device support files and Xcode archives
- iPhone backups
- installers in Downloads
- local AI models
- old project folders

When this Mac has local Time Machine snapshots, Clean Up lists them too, and **Hold to thin snapshots** asks macOS to reclaim about 1 GB from them while leaving the backups on your Time Machine drive alone

### Project folders
Sweep suggests generated folders that haven't changed in 30 days. A folder counts only when its project file is beside it, so a random folder named `build` is left alone.

| Ecosystem | Folders |
|---|---|
| Node.js | `node_modules`, `bower_components` |
| Web frameworks | `.next`, `.nuxt`, `.svelte-kit`, `.angular`, `.turbo`, `.parcel-cache` |
| Rust | `target` |
| Python | virtual environments, `.tox`, `.nox` |
| Java & Kotlin | Maven and sbt `target`; Gradle `build` and `.gradle` |
| Swift | SwiftPM `.build`, CocoaPods `Pods` |
| Game engines | Unity `Library`, Unreal `Intermediate` and `DerivedDataCache`, Godot `.godot` |
| Other | Flutter, Elixir, Haskell, Zig, PHP `vendor`, .NET `bin`/`obj`, Terraform, CMake |

### Games and launchers
Sweep recognizes installs managed by Steam, CrossOver, Obelisk, Prism Launcher, Heroic and Whisky. Instead of only offering to delete the folder, Sweep offers **Uninstall in Steam** (or the matching app), so the launcher's library stays in sync. For Steam games, the button opens Steam's own uninstall dialog for that game.

### Storage Map
The Storage Map shows a treemap of your home folder with a size-ranked list. Click a folder to drill in. Right-click to reveal it or add it to Never Touch. On macOS, you can also compress it.

Right-click a file or folder and choose **Ask Sweep** to identify its likely purpose. Review the names, relative paths and file types before clicking **Send to OpenRouter**. The preview skips hidden children and symbolic links and samples large trees. Sweep uses your existing Ask an AI key and never reads file contents for this explanation.

![Storage Map](Previews/Map.png)

### Large Files and Duplicates
**Large Files** lists files of 100 MB or more, along with when you last opened each one, with Quick Look previews.

**Duplicates** finds byte-for-byte identical files. The oldest copy is kept by default, and you can't mark every copy in a group.

| Large Files | Duplicates |
|---|---|
| ![Large Files](Previews/Large.png) | ![Duplicates](Previews/Duplicates.png) |

### Compress and Archives
Drop a file or folder onto Compress to create a verified `.7z` with solid LZMA2 at level 9. This requires 7-Zip:

```bash
brew install sevenzip
```

Each archive is integrity-tested before it's saved. Sweep never overwrites an existing archive, and the original stays where it is. **Archives** keeps a searchable history of every compression job.

### Recently Removed
Recently Removed shows a timeline of everything Sweep moved to the Trash. Restore a single item or a whole session. Hold the delete button to remove Sweep's items from the Trash for good.

![Recently Removed](Previews/History.png)

### Menu bar
The menu bar app shows free space, how much is ready to clear, and memory and CPU use at a glance. Click **Memory** to see the apps using the most memory, helpers and browser tabs included, and quit one right there. Quitting works like the app's own Quit, so it can still ask to save your work.

<img src="Previews/Menu.png" width="431" alt="Menu bar panel">

## Smart Removals

Turn on Smart Removals in Settings (⌘,) to check the selection before it goes to the Trash. **Review before Trash** looks at names and locations on your Mac for likely game saves, launcher data, backups and app settings. Use **Keep** to drop an item from the selection.

**Ask an AI** is optional and off by default. It sends a second-opinion request through [OpenRouter](https://openrouter.ai) using your own [API key](https://openrouter.ai/keys), which is stored in your login Keychain.

The request includes each item's category, size, type and local warnings. File names are included only if you opt in for that request. File contents and full paths are never sent, and you can preview exactly what will be sent first.

## Command line

To use the CLI, link it into your path:

```bash
ln -s /Applications/Sweep.app/Contents/Resources/sweep /usr/local/bin/sweep
```

```bash
sweep scan                 # read-only report
sweep clean --dry-run      # show what would move
sweep clean                # move safe categories to the Trash, asks first
sweep clean node-modules   # review categories only when named
sweep history              # what Sweep has removed
sweep putback last         # restore the last item
```

Add `--json` to `scan`, `clean` or `history` for scripting.

## Limits

- Sizes are space actually used on disk, the same as `du`: sparse files and APFS-compressed files count at their real footprint, and a file with several hard links counts once. Volume totals come from APFS, which accounts differently, so some space can't be attributed to individual files.
- Moving something to the Trash can free less than its size. Cloned files share blocks with their copies, a hard-linked file stays on disk while another link exists, and snapshots (such as Time Machine local snapshots) keep deleted data until they expire.
- Without Full Disk Access, some locations (such as iPhone backups) show as *no access*.
- Save detection is based on names and locations. It can't open archives or confirm cloud backups, so check those yourself before removing game data.

## Contributing

Bug reports and ideas are welcome in [Issues](https://github.com/Lunarion31/Sweep/issues). See [CONTRIBUTING.md](CONTRIBUTING.md) to build, test and release, and [CHANGELOG.md](CHANGELOG.md) for what's new.

## License

Sweep is free software under the [GNU General Public License v3.0](LICENSE). The bundled Space Grotesk and JetBrains Mono fonts are under the SIL Open Font License; see [Fonts](Fonts/).
