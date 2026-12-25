import AppKit
import XCTest

/// Runs the built `sweep` tool on a generated home folder. Names, safety and items are written out
/// here; sizes come from a plain one-file-at-a-time walk that shares no code with Sweep.
final class ScanFixtureTests: XCTestCase {
    private struct Category: Decodable, Equatable {
        struct Item: Decodable, Equatable { let path: String; let bytes: Int64 }
        let id: String, safety: String, noAccess: Bool, bytes: Int64, items: [Item]
    }

    private let fm = FileManager.default
    private var home: URL!

    override func setUpWithError() throws {
        home = fm.temporaryDirectory.appendingPathComponent("sweep-scan-" + UUID().uuidString).standardizedFileURL
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try run("/bin/chmod", "-R", "u+rwx", home.path)
        try fm.removeItem(at: home)
    }

    @discardableResult
    private func run(_ tool: String, _ args: String..., home: URL? = nil) throws -> Data {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = out
        if let home { p.environment = ProcessInfo.processInfo.environment.merging(["CFFIXED_USER_HOME": home.path]) { $1 } }
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "\(tool) \(args)")
        return data
    }

    private func scan() throws -> [String: Category] {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("sweep")
        let data = try run(tool.path, "scan", "--all", "--items", "--json", home: home)
        return Dictionary(uniqueKeysWithValues: try JSONDecoder().decode([Category].self, from: data).map { ($0.id, $0) })
    }

    @discardableResult
    private func write(_ rel: String, bytes: Int = 5000) throws -> URL {
        let url = home.appendingPathComponent(rel)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    private func files(in rel: String, _ count: Int, nested depth: Int = 3) throws {
        for i in 0..<count {
            let folders = (0..<(i % (depth + 1))).map { "d\(i % ($0 + 2))" }
            try write(([rel] + folders + ["f\(i)"]).joined(separator: "/"), bytes: i * 431 % 20_000)
        }
    }

    private func age(_ rel: String, days: Double) throws {
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -days * 86400)], ofItemAtPath: home.appendingPathComponent(rel).path)
    }

    private struct Inode: Hashable { let dev: Int32, ino: UInt64 }

    private func allocated(_ path: String, counted: inout Set<Inode>) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0, st.st_mode & S_IFMT != S_IFLNK else { return 0 }
        var total = Int64(st.st_blocks) * 512
        guard st.st_mode & S_IFMT == S_IFDIR else {
            return st.st_nlink > 1 && !counted.insert(Inode(dev: st.st_dev, ino: st.st_ino)).inserted ? 0 : total
        }
        for name in (try? fm.contentsOfDirectory(atPath: path)) ?? [] { total += allocated(path + "/" + name, counted: &counted) }
        return total
    }

    private func assert(_ found: Category?, _ safety: String, _ rels: Set<String>, noAccess: Bool = false, counted: inout Set<Inode>,
                        file: StaticString = #filePath, line: UInt = #line) throws {
        let found = try XCTUnwrap(found, file: file, line: line)
        XCTAssertEqual(found.safety, safety, found.id, file: file, line: line)
        XCTAssertEqual(found.noAccess, noAccess, found.id, file: file, line: line)
        XCTAssertEqual(Set(found.items.map(\.path)), Set(rels.map { home.path + "/" + $0 }), found.id, file: file, line: line)
        XCTAssertEqual(found.items.count, rels.count, found.id, file: file, line: line)
        XCTAssertEqual(found.items.map(\.bytes), found.items.map(\.bytes).sorted(by: >), found.id, file: file, line: line)
        XCTAssertEqual(found.bytes, found.items.reduce(0) { $0 + $1.bytes }, found.id, file: file, line: line)
        // A file linked into two items belongs to a review category if any lists it, then to the first category, then to the first item.
        let listing = Set(rels.map { ($0 as NSString).deletingLastPathComponent }).flatMap { parent in
            ((try? fm.contentsOfDirectory(atPath: home.path + "/" + parent)) ?? []).map { parent + "/" + $0 }
        }
        let sizes = Dictionary(uniqueKeysWithValues: found.items.map { ($0.path, $0.bytes) })
        for rel in listing where rels.contains(rel) {
            let path = home.path + "/" + rel
            XCTAssertEqual(sizes[path], allocated(path, counted: &counted), rel, file: file, line: line)
        }
    }

    func testReportsTheSameItemsSizesAndSafety() throws {
        // App caches: many files, an 80-folder path, an app of Apple's, and one on the Never Touch list.
        try files(in: "Library/Caches/zz.sweep.many", 600)
        try write("Library/Caches/zz.sweep.deep" + String(repeating: "/n", count: 80) + "/bottom", bytes: 90_000)
        try files(in: "Library/Caches/com.apple.zz", 3)
        try files(in: "Library/Caches/zz.sweep.never", 3)
        try files(in: "Library/Caches/zz.sweep.partly", 3)
        try write("Library/Application Support/Sweep/never-touch.json", bytes: 0)
        try JSONEncoder().encode(["Library/Caches/zz.sweep.never", "Library/Caches/zz.sweep.partly/f0"].map { home.path + "/" + $0 })
            .write(to: home.appendingPathComponent("Library/Application Support/Sweep/never-touch.json"))
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches/zz.sweep.empty/a/b"), withIntermediateDirectories: true)

        // Files whose length says little about their space on disk.
        let odd = "Library/Caches/zz.sweep.odd"
        let sparse = try FileHandle(forWritingTo: write(odd + "/sparse", bytes: 70_000))
        try sparse.truncate(atOffset: 1 << 28)
        try sparse.close()
        let plain = try write(odd + "/plain", bytes: 400_000)
        try run("/usr/bin/ditto", "--hfsCompression", plain.path, home.path + "/" + odd + "/compressed")
        try Data(repeating: 1, count: 200_000).write(to: URL(fileURLWithPath: write(odd + "/fork").path + "/..namedfork/rsrc"))
        XCTAssertEqual(mkfifo(home.path + "/" + odd + "/pipe", 0o600), 0)

        // Links: hard links inside one item and across two, and symbolic links that lead out.
        for i in 0..<40 {
            let source = try write("Library/Caches/zz.sweep.linkA/f\(i)", bytes: 9000)
            for other in ["Library/Caches/zz.sweep.linkA/again\(i)", "Library/Caches/zz.sweep.linkB/sub/f\(i)"] {
                let target = home.appendingPathComponent(other)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.linkItem(at: source, to: target)
            }
        }
        try fm.createDirectory(at: home.appendingPathComponent("Library/Logs/zz.shared"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent(".ollama/models/blobs"), withIntermediateDirectories: true)
        for i in 0..<20 {
            let source = home.appendingPathComponent("Library/Caches/zz.sweep.linkA/f\(i)")
            for other in ["Library/Logs/zz.shared/f\(i)", ".ollama/models/blobs/shared\(i)"] {
                try fm.linkItem(at: source, to: home.appendingPathComponent(other))
            }
        }
        try write("Library/Logs/zz.shared/own")
        // One file is all that these two hold. The review item keeps it, so the safe one isn't offered.
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches/zz.sweep.onlyShared"), withIntermediateDirectories: true)
        try fm.linkItem(at: write("Downloads/Shared.dmg", bytes: 4096), to: home.appendingPathComponent("Library/Caches/zz.sweep.onlyShared/f"))
        for name in ["linkA", "linkB"] { try write("Library/Caches/zz.sweep.\(name)/own") }
        try fm.createSymbolicLink(atPath: home.path + "/Library/Caches/zz.sweep.linkB/out", withDestinationPath: plain.path)
        try fm.createSymbolicLink(atPath: home.path + "/Library/Caches/zz.sweep.linkB/loop", withDestinationPath: home.path)
        try fm.createSymbolicLink(atPath: home.path + "/Library/Caches/zz.sweep.symlink", withDestinationPath: home.path + "/" + odd)

        // An unreadable folder inside an item, and one that hides a whole category.
        try files(in: "Library/Logs/zz.locked/open", 10)
        try files(in: "Library/Logs/zz.locked/closed", 10)
        try files(in: "Library/Developer/Xcode/Archives/2026", 3)
        try write("Library/Logs/single.log")

        try files(in: ".npm/_cacache/content", 50)
        try files(in: ".cache/uv/wheels", 50)
        try files(in: "Library/Caches/Homebrew", 5)
        try files(in: "Library/Application Support/Windsurf/GPUCache", 5)
        try files(in: ".ollama/models/blobs", 5)
        try write("Downloads/Old.dmg", bytes: 60_000)
        try write("Downloads/holiday.jpg")

        // Projects: old ones count, a fresh one and lookalikes without a manifest don't.
        for name in ["web/old", "web/deep/er/old", "web/fresh"] {
            try write("code/\(name)/package.json")
            try files(in: "code/\(name)/node_modules/pkg", 40)
            try write("code/\(name)/node_modules/pkg/node_modules/inner/package.json")
        }
        try files(in: "code/no-manifest/node_modules/pkg", 5)
        try write("code/rust/Cargo.toml")
        try files(in: "code/rust/target/debug", 40)
        try write("code/py/.venv/pyvenv.cfg")
        try files(in: "code/py/.venv/lib", 40)
        try write("code/a/b/c/d/e/f/g/package.json")
        try files(in: "code/a/b/c/d/e/f/g/node_modules/pkg", 5)
        try write("code/.hidden/package.json")
        try files(in: "code/.hidden/node_modules/pkg", 5)
        try write("Music/tool/package.json")
        try files(in: "Music/tool/node_modules/pkg", 5)
        // Nothing inside an app counts, and neither does a linked folder, however deep they are.
        let skipped = ["Tool.app/Contents/web", "code/Tool.app/web", "code/one/two/three/Tool.app/web", "linked/web"]
        for name in skipped {
            try write("\(name)/package.json")
            try files(in: "\(name)/node_modules/pkg", 5)
            try age("\(name)/node_modules", days: 40)
        }
        try fm.moveItem(at: home.appendingPathComponent("linked"), to: home.appendingPathComponent("Movies"))
        for name in ["linked", "code/linked", "code/one/two/linked"] {
            try fm.createSymbolicLink(atPath: home.path + "/" + name, withDestinationPath: home.path + "/Movies")
        }
        try write("shallow/package.json")
        try files(in: "shallow/node_modules/pkg", 9)
        try age("shallow/node_modules", days: 40)
        for rel in ["web/old/node_modules", "web/deep/er/old/node_modules", "no-manifest/node_modules", "rust/target",
                    "py/.venv", "a/b/c/d/e/f/g/node_modules", ".hidden/node_modules"] { try age("code/" + rel, days: 40) }
        try age("code/web/fresh/node_modules", days: 20)
        try age("Music/tool/node_modules", days: 40)

        try fm.createDirectory(at: home.appendingPathComponent("code/locked"), withIntermediateDirectories: true)

        // Sizes of locked folders can't be read once they're locked, so the walk above sees what Sweep sees.
        for rel in ["Library/Logs/zz.locked/closed", "Library/Developer/Xcode/Archives", "code/locked"] { chmod(home.path + "/" + rel, 0) }

        var report = try scan()
        var counted: Set<Inode> = []
        func check(_ id: String, _ safety: String, _ rels: Set<String>, noAccess: Bool = false, line: UInt = #line) throws {
            try assert(report.removeValue(forKey: id), safety, rels, noAccess: noAccess, counted: &counted, line: line)
        }
        try check("xcode-archives", "review", [], noAccess: true)
        try check("old-installers", "review", ["Downloads/Old.dmg", "Downloads/Shared.dmg"])
        try check("node-modules", "review", ["code/web/old/node_modules", "code/web/deep/er/old/node_modules", "shallow/node_modules"])
        try check("cargo-target", "review", ["code/rust/target"])
        try check("python-envs", "review", ["code/py/.venv"])
        try check("ai-models", "review", [".ollama/models"])
        try check("app-caches", "safe", Set(["many", "deep", "odd", "linkA", "linkB"].map { "Library/Caches/zz.sweep." + $0 }))
        try check("logs", "safe", ["Library/Logs/zz.locked", "Library/Logs/zz.shared", "Library/Logs/single.log"])
        try check("package-caches", "safe", [".npm/_cacache", ".cache/uv", "Library/Caches/Homebrew"])
        let windsurf = NSWorkspace.shared.runningApplications.contains { $0.localizedName?.lowercased().hasPrefix("windsurf") == true }
        try check("editor-caches", "safe", windsurf ? [] : ["Library/Application Support/Windsurf/GPUCache"])
        for (id, category) in report {
            XCTAssertEqual(category.items, [], id)
            XCTAssertFalse(category.noAccess, id)
        }
        XCTAssertEqual(report.count, 9)
    }
}
