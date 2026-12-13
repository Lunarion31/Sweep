import XCTest
@testable import SweepCore
@testable import SweepApp

final class ProjectFolderTests: XCTestCase {
    func testRecognitionAndScanScope() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func folder(_ path: String, manifest: String? = nil) throws -> URL {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            if let manifest {
                try Data().write(to: url.deletingLastPathComponent().appendingPathComponent(manifest))
            }
            return url
        }
        let rust = try folder("server/target", manifest: "Cargo.toml")
        let dependencies = try folder("client/node_modules", manifest: "package.json")
        let nested = try folder("client/node_modules/lib/node_modules", manifest: "package.json")
        let hidden = try folder(".hidden/target", manifest: "Cargo.toml")
        let recent = try folder("active/target", manifest: "Cargo.toml")
        let link = recent.deletingLastPathComponent().appendingPathComponent("node_modules")
        try Data().write(to: link.deletingLastPathComponent().appendingPathComponent("package.json"))
        try fm.createSymbolicLink(at: link, withDestinationURL: dependencies)
        XCTAssertNil(ProjectFolder.identify(link))
        XCTAssertNil(ProjectFolder.identify(try folder("unrelated/target")))
        XCTAssertNil(ProjectFolder.identify(try folder("unrelated/node_modules")))
        XCTAssertNil(ProjectFolder.identify(nested))
        XCTAssertEqual(ProjectFolder.identify(recent), .cargo)
        for url in [rust, dependencies, nested, hidden] {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -40 * 86400)], ofItemAtPath: url.path)
        }
        let found = ProjectFolder.discover(in: root, before: Date(timeIntervalSinceNow: -30 * 86400))
        XCTAssertEqual(found[.cargo]?.map { $0.resolvingSymlinksInPath().path }, [rust.resolvingSymlinksInPath().path])
        XCTAssertEqual(found[.node]?.map { $0.resolvingSymlinksInPath().path }, [dependencies.resolvingSymlinksInPath().path])
    }

    func testMoreEcosystems() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        func make(_ folder: String, files: [String]) throws -> URL {
            let url = root.appendingPathComponent(folder)
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            for file in files {
                let f = url.deletingLastPathComponent().appendingPathComponent(file)
                try fm.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: f)
            }
            return url
        }
        let cases: [(String, [String], ProjectFolder?)] = [
            ("web/.next", ["package.json"], .web),
            ("py/.venv", [".venv/pyvenv.cfg"], .python),
            ("py2/env", [], nil),
            ("java/target", ["pom.xml"], .jvm),
            ("kt/build", ["build.gradle.kts"], .jvm),
            ("swift/.build", ["Package.swift"], .apple),
            ("ios/Pods", ["Podfile"], .apple),
            ("game/Library", ["ProjectSettings/ProjectVersion.txt"], .engine),
            ("ue/Intermediate", ["Shooter.uproject"], .engine),
            ("flutter/.dart_tool", ["pubspec.yaml"], .other),
            ("dotnet/obj", ["App.csproj"], .other),
            ("cmake/build", ["build/CMakeCache.txt"], .other),
            ("plain/build", [], nil),
            ("docs/Library", [], nil),
            ("web/node_modules/pkg/.next", ["web/node_modules/pkg/package.json"].map { _ in "package.json" }, nil),
        ]
        for (folder, files, expected) in cases {
            let url = try make(folder, files: files)
            XCTAssertEqual(ProjectFolder.identify(url), expected, folder)
        }
        let old = Date(timeIntervalSinceNow: -40 * 86400)
        for (folder, _, expected) in cases where expected != nil {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: root.appendingPathComponent(folder).path)
        }
        let found = ProjectFolder.discover(in: root, before: Date(timeIntervalSinceNow: -30 * 86400))
        XCTAssertEqual(found.values.reduce(0) { $0 + $1.count }, cases.filter { $0.2 != nil }.count)
    }

    func testProjectRulesRequireReview() {
        for kind in ProjectFolder.allCases {
            XCTAssertEqual(Rules.all.first { $0.id == kind.categoryID }?.safety, .review)
        }
    }

    func testSuggestionSuppression() async {
        await MainActor.run {
            let state = AppState()
            let item = FolderEntry(path: Paths.h("ProjectFixture/server/target").path, size: 123, isDirectory: true, modified: nil)
            XCTAssertTrue(state.canSuggest(item))
            state.dismissedProjects.insert(item.path)
            XCTAssertFalse(state.canSuggest(item))
            state.dismissedProjects.removeAll()
            state.selected.insert(item.path)
            XCTAssertFalse(state.canSuggest(item))
            state.selected.removeAll()
            state.enqueue(item)
            XCTAssertEqual(state.queue.items, [item])
            XCTAssertFalse(state.canSuggest(item))
        }
    }
}

final class LauncherTests: XCTestCase {
    func testRecognizesLauncherInstalls() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let support = home.appendingPathComponent("Library/Application Support")
        let steamapps = support.appendingPathComponent("Steam/steamapps")
        try fm.createDirectory(at: steamapps.appendingPathComponent("common/Balatro/Contents"), withIntermediateDirectories: true)
        try """
        "AppState"
        {
        \t"appid"\t\t"2379780"
        \t"name"\t\t"Balatro"
        \t"installdir"\t\t"Balatro"
        }
        """.write(to: steamapps.appendingPathComponent("appmanifest_2379780.acf"), atomically: true, encoding: .utf8)
        func id(_ rel: String) -> ManagedInstall? { ManagedInstall.identify(home.appendingPathComponent(rel).path, home: home) }

        let game = try XCTUnwrap(id("Library/Application Support/Steam/steamapps/common/Balatro/Contents"))
        XCTAssertEqual(game.launcher, .steam)
        XCTAssertEqual(game.title, "Balatro")
        XCTAssertEqual(game.uninstallURL?.absoluteString, "steam://uninstall/2379780")
        XCTAssertTrue(game.root.hasSuffix("/steamapps/common/Balatro"))
        XCTAssertNil(id("Library/Application Support/Steam/steamapps/common/Leftover")?.uninstallURL)
        XCTAssertNil(id("Library/Application Support/Steam/steamapps/common"))
        XCTAssertNil(id("Library/Application Support/Steam/steamapps/workshop"))

        let bottled = try XCTUnwrap(id("Library/Application Support/CrossOver/Bottles/Steam/drive_c/Program Files (x86)/Steam/steamapps/common/Risk of Rain 2"))
        XCTAssertEqual(bottled.launcher, .crossover)
        XCTAssertEqual(bottled.title, "Risk of Rain 2")
        XCTAssertEqual(id("Library/Application Support/CrossOver/Bottles/Steam")?.title, "Steam bottle")
        XCTAssertNil(id("Library/Application Support/CrossOver/Bottles"))

        XCTAssertEqual(id("Library/Application Support/com.zagrios.obelisk/Games/Steam/steam-548430-windows/x")?.title, "Steam app 548430")
        XCTAssertEqual(id("Library/Application Support/PrismLauncher/instances/1.21.11/saves")?.launcher, .prism)
        XCTAssertNil(id("Library/Application Support/PrismLauncher/instances"))
        XCTAssertNil(id("Documents/Games/Balatro"))
    }
}
