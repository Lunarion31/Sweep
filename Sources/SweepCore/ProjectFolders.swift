import Foundation

/// Generated folders are review candidates only, even when the project has a manifest.
public enum ProjectFolder: String, CaseIterable, Sendable {
    case node = "node_modules"
    case cargo = "target"

    public var categoryID: String { self == .node ? "node-modules" : "cargo-target" }
    var manifest: String { self == .node ? "package.json" : "Cargo.toml" }

    public static func identify(_ url: URL) -> ProjectFolder? {
        guard let kind = Self(rawValue: url.lastPathComponent) else { return nil }
        let parent = url.deletingLastPathComponent()
        guard !parent.pathComponents.contains("node_modules"),
              let folder = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              folder.isDirectory == true, folder.isSymbolicLink != true,
              let file = try? parent.appendingPathComponent(kind.manifest)
                .resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              file.isRegularFile == true, file.isSymbolicLink != true else { return nil }
        return kind
    }

    static func discover(in home: URL, before cutoff: Date) -> [ProjectFolder: [URL]] {
        let skipTop: Set<String> = ["Library", "Applications", "Pictures", "Movies", "Music"]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = FileManager.default.enumerator(at: home, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { return [:] }
        var found: [ProjectFolder: [URL]] = [:]
        for case let url as URL in entries {
            if entries.level == 1 && skipTop.contains(url.lastPathComponent) {
                entries.skipDescendants()
                continue
            }
            if entries.level >= 7 { entries.skipDescendants() }
            guard Self(rawValue: url.lastPathComponent) != nil else { continue }
            if url.lastPathComponent == Self.node.rawValue { entries.skipDescendants() }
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
