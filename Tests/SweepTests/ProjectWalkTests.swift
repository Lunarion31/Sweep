import XCTest
@testable import SweepCore

/// The search for old project folders runs in parallel. It must find what one walk from top to bottom finds, in that order.
final class ProjectWalkTests: XCTestCase {
    /// The walk Sweep used before it was split up.
    private func oneThreadWalk(of home: URL, before cutoff: Date) -> [ProjectFolder: [URL]] {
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
            guard ProjectFolder.names.contains(name) else {
                if hidden { entries.skipDescendants() }
                continue
            }
            if ProjectFolder.generatedAncestors.contains(name) { entries.skipDescendants() }
            guard let kind = ProjectFolder.identify(url) else { continue }
            entries.skipDescendants()
            guard let modified = try? url.resourceValues(forKeys: keys).contentModificationDate,
                  modified < cutoff else { continue }
            found[kind, default: []].append(url)
        }
        return found
    }

    func testFindsWhatOneWalkFinds() throws {
        let fm = FileManager.default
        var random = SeededRandom(state: 42)
        var total = 0
        for round in 0..<12 {
            let home = fm.temporaryDirectory.appendingPathComponent("sweep-walk-" + UUID().uuidString)
            var locked: [String] = []
            defer {
                for path in locked.reversed() { chmod(path, 0o755) }
                try? fm.removeItem(at: home)
            }
            func fill(_ folder: String, level: Int) throws {
                try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
                for name in ["package.json", "Cargo.toml", ".DS_Store", ".gitignore", "build", "a.txt", "z.txt", "~q"] where random.next() % 2 == 0 {
                    fm.createFile(atPath: folder + "/" + name, contents: nil)
                }
                for name in ["link", ".link", "Link.app"] where random.next() % 8 == 0 {
                    try fm.createSymbolicLink(atPath: folder + "/" + name, withDestinationPath: home.path)
                }
                guard level < 9 else { return }
                for name in ["src", "b", "code", "K", "node_modules", "target", ".next", ".venv", ".git", ".hidden", "Tool.app", "Library", "vendor"]
                    where random.next() % (level < 3 ? 4 : 13) == 0 {
                    try fill(folder + "/" + name, level: level + 1)
                    if name == ".venv" { fm.createFile(atPath: folder + "/.venv/pyvenv.cfg", contents: nil) }
                    if random.next() % 12 == 0 { locked.append(folder + "/" + name) }
                }
            }
            try fill(home.path, level: 0)
            for path in locked { chmod(path, 0) }
            let cutoff = Date(timeIntervalSinceNow: 86400)
            let expected = oneThreadWalk(of: home, before: cutoff).mapValues { $0.map(\.path) }
            XCTAssertEqual(ProjectFolder.discover(in: home, before: cutoff).mapValues { $0.map(\.path) }, expected, "round \(round)")
            total += expected.values.reduce(0) { $0 + $1.count }
        }
        XCTAssertGreaterThan(total, 10)
    }

    private struct SeededRandom {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
    }
}
