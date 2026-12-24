import Foundation

/// A generated folder is recognized only when its project proves it: a manifest beside it
/// (`package.json`, `*.csproj`, `ProjectSettings/ProjectVersion.txt`) or a marker inside it (`pyvenv.cfg`).
public struct FolderPattern: Sendable {
    public let names: [String]
    public let manifests: [String]
    public let marker: String?

    init(_ names: [String], beside manifests: [String] = [], inside marker: String? = nil) {
        self.names = names
        self.manifests = manifests
        self.marker = marker
    }
}

/// Generated folders are review candidates only, even when the project has a manifest.
public enum ProjectFolder: String, CaseIterable, Sendable {
    case node, cargo, web, python, jvm, apple, engine, other

    public var categoryID: String {
        switch self {
        case .node: "node-modules"
        case .cargo: "cargo-target"
        case .web: "web-build-caches"
        case .python: "python-envs"
        case .jvm: "jvm-builds"
        case .apple: "swift-builds"
        case .engine: "game-engine-caches"
        case .other: "other-builds"
        }
    }

    public var name: String {
        switch self {
        case .node: "Old node_modules folders"
        case .cargo: "Old Rust build folders"
        case .web: "Old web framework caches"
        case .python: "Old Python environments"
        case .jvm: "Old Java & Kotlin builds"
        case .apple: "Old Swift & CocoaPods builds"
        case .engine: "Old game engine caches"
        case .other: "Other old build folders"
        }
    }

    /// Short plural label for suggestions.
    public var label: String {
        switch self {
        case .node: "Node.js dependencies"
        case .cargo: "Rust builds"
        case .web: "Web framework caches"
        case .python: "Python environments"
        case .jvm: "Java & Kotlin builds"
        case .apple: "Swift builds"
        case .engine: "Game engine caches"
        case .other: "Build folders"
        }
    }

    public var why: String {
        switch self {
        case .node: "Check that you can reinstall these dependencies before removing them."
        case .cargo: "Cargo can rebuild these files. Check for binaries you still use before removing them."
        case .web: "Next.js, Nuxt, SvelteKit, Angular, Turbo and Parcel rebuild these on the next run."
        case .python: "Recreate the environment from requirements or pyproject. Packages installed by hand are lost."
        case .jvm: "Maven, Gradle and sbt rebuild these. Check for built jars you still use."
        case .apple: "SwiftPM and CocoaPods fetch and rebuild these. Check Pods for local edits first."
        case .engine: "Unity, Unreal and Godot rebuild these. Reopening a big project can take a long time."
        case .other: "Flutter, Elixir, Haskell, Zig, PHP, .NET, CMake and Terraform rebuild or refetch these."
        }
    }

    public var patterns: [FolderPattern] {
        switch self {
        case .node:
            [FolderPattern(["node_modules"], beside: ["package.json"]),
             FolderPattern(["bower_components"], beside: ["bower.json"])]
        case .cargo:
            [FolderPattern(["target"], beside: ["Cargo.toml"])]
        case .web:
            [FolderPattern([".next", ".nuxt", ".svelte-kit", ".angular", ".turbo", ".parcel-cache"], beside: ["package.json"])]
        case .python:
            [FolderPattern([".venv", "venv", "env", ".env"], inside: "pyvenv.cfg"),
             FolderPattern([".tox"], beside: ["tox.ini", "pyproject.toml", "setup.cfg"]),
             FolderPattern([".nox"], beside: ["noxfile.py"])]
        case .jvm:
            [FolderPattern(["target"], beside: ["pom.xml", "build.sbt"]),
             FolderPattern(["build", ".gradle"], beside: ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"])]
        case .apple:
            [FolderPattern([".build"], beside: ["Package.swift"]),
             FolderPattern(["Pods"], beside: ["Podfile"])]
        case .engine:
            [FolderPattern(["Library"], beside: ["ProjectSettings/ProjectVersion.txt"]),
             FolderPattern(["Intermediate", "DerivedDataCache"], beside: ["*.uproject"]),
             FolderPattern([".godot"], beside: ["project.godot"])]
        case .other:
            [FolderPattern([".dart_tool", "build"], beside: ["pubspec.yaml"]),
             FolderPattern(["_build", "deps"], beside: ["mix.exs"]),
             FolderPattern([".stack-work"], beside: ["stack.yaml"]),
             FolderPattern(["dist-newstyle"], beside: ["*.cabal", "cabal.project"]),
             FolderPattern(["zig-cache", ".zig-cache", "zig-out"], beside: ["build.zig"]),
             FolderPattern(["vendor"], beside: ["composer.json"]),
             FolderPattern(["obj", "bin"], beside: ["*.csproj", "*.fsproj", "*.vbproj"]),
             FolderPattern([".terraform"], beside: ["*.tf"]),
             FolderPattern(["build", "cmake-build-debug", "cmake-build-release"], inside: "CMakeCache.txt")]
        }
    }

    /// Every folder name any kind can match.
    public static let names: Set<String> = Set(allCases.flatMap { $0.patterns.flatMap(\.names) })

    /// Folders whose contents are themselves generated; nothing inside them is a project.
    static let generatedAncestors: Set<String> = ["node_modules", ".venv", "venv", "Pods", ".build", "vendor",
                                                   "site-packages", ".tox", ".nox", "deps", "_build"]

    public static func identify(_ url: URL) -> ProjectFolder? {
        let name = url.lastPathComponent
        guard names.contains(name) else { return nil }
        let parent = url.deletingLastPathComponent()
        guard parent.pathComponents.allSatisfy({ !generatedAncestors.contains($0) }),
              let folder = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              folder.isDirectory == true, folder.isSymbolicLink != true else { return nil }
        var listing: [String]?
        func siblings() -> [String] {
            if listing == nil { listing = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? [] }
            return listing!
        }
        for kind in allCases {
            for pattern in kind.patterns where pattern.names.contains(name) {
                if let marker = pattern.marker, !isFile(url.appendingPathComponent(marker)) { continue }
                if pattern.manifests.isEmpty { return kind }
                for manifest in pattern.manifests {
                    if manifest.hasPrefix("*.") {
                        let ext = String(manifest.dropFirst(2))
                        if siblings().contains(where: { ($0 as NSString).pathExtension == ext
                            && isFile(parent.appendingPathComponent($0)) }) { return kind }
                    } else if isFile(parent.appendingPathComponent(manifest)) {
                        return kind
                    }
                }
            }
        }
        return nil
    }

    private static func isFile(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return v.isRegularFile == true && v.isSymbolicLink != true
    }

    static func discover(in home: URL, before cutoff: Date) -> [ProjectFolder: [URL]] {
        // Open the first levels one folder at a time, then walk what lies below them in parallel.
        // Take a limited number at a time, so that not every folder of the second level is in memory at once.
        var steps = expand([.open(home.path, level: 0)], deep: false, before: cutoff)[...]
        var found: [ProjectFolder: [URL]] = [:]
        while !steps.isEmpty {
            let second = expand(Array(steps.prefix(64)), deep: false, before: cutoff)
            steps = steps.dropFirst(64)
            for case .found(let kind, let url) in expand(second, deep: true, before: cutoff) { found[kind, default: []].append(url) }
        }
        return found
    }

    /// Part of a walk through the home folder, kept in the order a single walk visits it.
    private enum Step {
        case found(ProjectFolder, URL)
        /// A folder still to be walked. Things in the home folder are at level 1.
        /// A path takes far less memory than a `URL` that holds what the walk looked up about it.
        case open(String, level: Int)
    }

    private static func expand(_ steps: [Step], deep: Bool, before cutoff: Date) -> [Step] {
        var results = [[Step]](repeating: [], count: steps.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: steps.count) { i in
            let result = autoreleasepool {
                if case .open(let folder, let level) = steps[i] { return walk(URL(fileURLWithPath: folder, isDirectory: true), level: level, deep: deep, before: cutoff) }
                return [steps[i]]
            }
            lock.withLock { results[i] = result }
        }
        return results.flatMap { $0 }
    }

    /// Finds old generated folders in `folder`. Unless `deep`, folders to look inside are returned instead of entered.
    private static func walk(_ folder: URL, level: Int, deep: Bool, before cutoff: Date) -> [Step] {
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
            options: deep ? [.skipsPackageDescendants] : [.skipsSubdirectoryDescendants], errorHandler: { _, _ in true }) else { return [] }
        var steps: [Step] = []
        var skipNext = false
        // What looking at an entry leaves behind adds up in a folder with very many.
        while autoreleasepool(invoking: {
            guard let url = entries.nextObject() as? URL else { return false }
            let level = level + entries.level
            let (found, enter) = look(at: url, level: level, before: cutoff)
            if let found { steps.append(.found(found, url)) }
            if !enter { entries.skipDescendants() }
            if deep { return true }
            // After `skipDescendants` on a file, a deep walk skips the next folder beside it. Do the same here.
            guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]),
                  v.isDirectory == true, v.isSymbolicLink != true else { skipNext = skipNext || !enter; return true }
            if enter && !skipNext && v.isPackage != true { steps.append(.open(url.path, level: level)) }
            skipNext = false
            return true
        }) {}
        return steps
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
    private static let skipTop: Set<String> = ["Library", "Applications", "Pictures", "Movies", "Music"]
    private static let skipAlways: Set<String> = [".git", ".hg", ".svn", ".Trash"]

    /// Whether `url` is an old generated folder, and whether to look for more inside it.
    private static func look(at url: URL, level: Int, before cutoff: Date) -> (found: ProjectFolder?, enter: Bool) {
        let name = url.lastPathComponent
        let hidden = name.hasPrefix(".")
        // Top-level hidden folders are tool caches, not projects.
        if level == 1 && (hidden || skipTop.contains(name)) || skipAlways.contains(name) { return (nil, false) }
        guard names.contains(name) else { return (nil, !hidden && level < 7) }
        guard let kind = identify(url) else { return (nil, !generatedAncestors.contains(name) && level < 7) }
        guard let modified = try? url.resourceValues(forKeys: keys).contentModificationDate, modified < cutoff else { return (nil, false) }
        return (kind, false)
    }
}

extension CleanItem {
    public var projectEntry: FolderEntry {
        FolderEntry(path: path, size: size, isDirectory: true, modified: nil)
    }
}
