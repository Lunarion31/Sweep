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
        let skipTop: Set<String> = ["Library", "Applications", "Pictures", "Movies", "Music"]
        let skipAlways: Set<String> = [".git", ".hg", ".svn", ".Trash"]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = FileManager.default.enumerator(at: home, includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants], errorHandler: { _, _ in true }) else { return [:] }
        var found: [ProjectFolder: [URL]] = [:]
        for case let url as URL in entries {
            let name = url.lastPathComponent
            let hidden = name.hasPrefix(".")
            // Top-level hidden folders are tool caches, not projects.
            if entries.level == 1 && (hidden || skipTop.contains(name)) || skipAlways.contains(name) {
                entries.skipDescendants()
                continue
            }
            if entries.level >= 7 { entries.skipDescendants() }
            guard names.contains(name) else {
                if hidden { entries.skipDescendants() }
                continue
            }
            if generatedAncestors.contains(name) { entries.skipDescendants() }
            guard let kind = identify(url) else { continue }
            entries.skipDescendants()
            guard let modified = try? url.resourceValues(forKeys: keys).contentModificationDate,
                  modified < cutoff else { continue }
            found[kind, default: []].append(url)
        }
        return found
    }
}

extension CleanItem {
    public var projectEntry: FolderEntry {
        FolderEntry(path: path, size: size, isDirectory: true, modified: nil)
    }
}
