# Sweep

A free Mac cleaner and system monitor: a menu bar app, a main window and a `sweep` command-line tool.

## Build
    ./build.sh        # makes Sweep.app (needs Xcode / Swift 5.9+, macOS 14+)

Drag `Sweep.app` to /Applications. Open it from anywhere with ⌥⌘S.

## What it does
- **Storage breakdown** — Click a category under the disk bar to explore its largest folders. Filter by name, open folders, or use the magnifying glass to reveal an item in Finder. Check items to queue them across categories for this session. Review the queue in Clean Up before holding to move both queued and checked scan items to Trash. Choose **Deselect scanned items** to move only queued items. The **System & other** overview shows APFS volumes and snapshot counts. Browse folders to explore unclassified home files, shared libraries, local tools and temporary data. Volume totals and allocated folder sizes are estimates with different accounting rules. Some storage can’t be attributed to individual files.
- **Compress** — Drop a file or folder onto Compress, or right-click an item and choose **Compress with 7-Zip**. Sweep uses the local 7-Zip executable (install with `brew install sevenzip` if missing) with 7z, solid LZMA2 and level 9. Use **Path inside archive → Start at…** to include parent folders. For example, choose `foo/bar/zip` as the source and select `bar/zip` to keep that structure without including `foo` or other items in `bar`. Choose a destination outside the project, then select **Compress & verify**. Sweep tests the archive before publishing it and never replaces an existing archive. It keeps the original and reports the sizes of both copies on disk. Stop edits first. An integrity test checks the archive itself and does not guarantee a complete project backup. Extract and check the project before discarding any original. Links can depend on external files, and macOS metadata such as extended attributes and resource forks may not survive.
- **Archives** — Search the local history of verified compression jobs, inspect the original and internal paths, compare on-disk sizes at creation, or reveal an archive in Finder. The history begins with this feature. Sweep stores the index in `~/Library/Application Support/Sweep/archives.json`. An unavailable archive stays in the history.
- **Clean Up**: app caches, logs, Xcode DerivedData, simulator caches, package manager caches (Homebrew/npm/pip/Yarn/Cargo/…), editor & AI app caches (only for apps that are closed). Review-only: device support files, Xcode archives, iPhone backups, installers in Downloads, old `node_modules` and Rust `target` folders, local AI models. Only "Safe" items are ticked.
- **Project cleanup** — Clean Up suggests generated project folders when the folder modification date is over 30 days old. A folder counts only when its project file is beside it (or, for Python and CMake, a marker inside it): `node_modules`, Rust and Maven/sbt `target`, Gradle `build`/`.gradle`, `.next`/`.nuxt`/`.svelte-kit`/`.angular`/`.turbo`/`.parcel-cache`, Python virtual environments and `.tox`/`.nox`, SwiftPM `.build`, CocoaPods `Pods`, Unity `Library`, Unreal `Intermediate`/`DerivedDataCache`, Godot `.godot`, Flutter `.dart_tool`/`build`, Elixir `_build`/`deps`, Haskell `.stack-work`/`dist-newstyle`, Zig caches, PHP `vendor`, .NET `bin`/`obj`, Terraform `.terraform` and CMake build folders. Opening a project in Storage Map or the category browser also shows recent folders. Choose **Review** to inspect sizes and queue specific folders. Dismiss the suggestion until the next cleanup scan or turn suggestions off in Settings.
- **Large Files**: browse up to 500 files of 100 MB or more, outside Library and Trash. Click a preview for Quick Look. Select files with the checkbox or filename.
- **Duplicates**: expand a matching group to compare copies and their locations. The oldest copy is kept by default. To change it, mark another copy to keep first.
- **Storage Map**: a proportional treemap and size-ranked list. Click a folder to drill down, use the breadcrumb to go back, or click Other items to find smaller entries in the list. Right-click a file or folder tile or list row and choose **Compress** to create a verified .7z beside it. **Compression options…** opens the full tool.
- **Recently Removed**: restore one item or a session while the files are still in Trash. Holding the permanent deletion button removes all listed Sweep items with a recorded Trash location.
- **Never Touch**: right-click → "Never Touch This", or manage it in Settings. Sweep also blocks removal of a folder containing an excluded path.
- **Menu bar**: free space, "ready to free", memory and CPU.

Safety: works only inside your home folder, never on Desktop/Documents/Library and similar folders themselves, and nothing is deleted outright.

## Smart Removals

Open Settings (⌘,) to manage Smart Removals. Click **Review** in Large Files or an expanded duplicate group for an offline hint based on file type and location. Use Quick Look or Show in Finder to verify the file yourself. Reviews never change your selections.

With Smart Removals on, **Review before Trash** checks the entire Clean Up selection, including manually queued folders and checked scan results. It checks names and locations locally for possible game saves, launcher data, backups and other risks. It stops at a likely save or 50,000 entries per folder. It cannot inspect archives, detect every save or verify cloud backups. Use **Keep** to deselect an item. Check the warnings before holding to move the rest to Trash.

**Ask NVIDIA** is off by default. Turn it on and save a [Nemotron 3 Ultra API key](https://build.nvidia.com/nvidia/nemotron-3-ultra-550b-a55b) in the macOS login Keychain. Remove the saved key in Settings at any time. Disabling the feature retains the key.

Each click on **Ask NVIDIA** sends the displayed metadata to NVIDIA. Queue requests include numbered items, categories, sizes, file or folder type, and local risk labels. Individual file reviews also include approximate ages and duplicate status. The filename is optional for each request and can contain personal information. Sweep sends no file contents or full paths. The model can misidentify files. Verify backups and app dependencies before removing anything.

## CLI
    ln -s "/Applications/Sweep.app/Contents/Resources/sweep" /usr/local/bin/sweep
    sweep scan                 # read-only
    sweep clean --dry-run
    sweep clean                # safe categories only, asks first
    sweep clean node-modules   # review categories only when named
    sweep putback last

## Interface previews

The [preview gallery](Previews/) uses sample data and expanded comparisons. Scan totals and thumbnails depend on local files and access permissions.
