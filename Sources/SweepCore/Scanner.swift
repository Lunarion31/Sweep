import Foundation
import AppKit

public enum Safety: String, Codable, Sendable { case safe, review }

public struct CleanItem: Identifiable, Hashable, Codable, Sendable {
    public var id: String { path }
    public let path: String
    public let size: Int64
    public var name: String { (path as NSString).lastPathComponent }
}

public struct CleanCategory: Identifiable, Codable, Sendable {
    public let id: String
    public let name: String
    public let why: String
    public let safety: Safety
    public var items: [CleanItem]
    public var noAccess: Bool
    public var total: Int64 { items.reduce(0) { $0 + $1.size } }
}

struct Collected {
    var urls: [URL] = []
    var denied = false
    static func + (a: Collected, b: Collected) -> Collected { Collected(urls: a.urls + b.urls, denied: a.denied || b.denied) }
}

struct ScanContext {
    // Shared by both project rules to avoid walking the home folder twice.
    let projects = ProjectFolder.discover(in: Paths.home, before: Date().addingTimeInterval(-30 * 86400))
    let runningIDs: Set<String>
    let runningNames: Set<String>

    static func current() -> ScanContext {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        return ScanContext(runningIDs: Set(apps.compactMap { $0.bundleIdentifier?.lowercased() }),
                           runningNames: Set(apps.compactMap { $0.localizedName?.lowercased() }))
    }

    /// True if a folder name looks like it belongs to an app that is open right now.
    func isRunning(_ name: String) -> Bool {
        let n = name.lowercased()
        if runningIDs.contains(n) { return true }
        return runningNames.contains { $0 == n || $0.hasPrefix(n + " ") || n.hasPrefix($0) }
    }
}

struct Rule {
    let id: String
    let name: String
    let why: String
    let safety: Safety
    let collect: (ScanContext) -> Collected
}

// MARK: - Collect helpers

private let fm = FileManager.default

private func isDir(_ url: URL) -> Bool {
    var d: ObjCBool = false
    return fm.fileExists(atPath: url.path, isDirectory: &d) && d.boolValue
}

private func kids(_ url: URL, _ filter: (URL) -> Bool = { _ in true }) -> Collected {
    guard isDir(url) else { return Collected() }
    do {
        let list = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])
        return Collected(urls: list.filter { $0.lastPathComponent != ".DS_Store" && filter($0) })
    } catch {
        return Collected(denied: true)
    }
}

private func existing(_ rels: [String]) -> Collected {
    Collected(urls: rels.map(Paths.h).filter { fm.fileExists(atPath: $0.path) })
}

private let packageCacheRels = [
    "Library/Caches/Homebrew", "Library/Caches/pip", "Library/Caches/Yarn", "Library/Caches/pnpm",
    "Library/Caches/CocoaPods", "Library/Caches/go-build", "Library/Caches/org.swift.swiftpm",
    ".npm/_cacache", ".cache/pip", ".cache/yarn", ".gradle/caches", ".cargo/registry/cache",
    ".bun/install/cache", ".cache/uv", "Library/Caches/ms-playwright",
]

private let editorApps: [(folder: String, appName: String)] = [
    ("Code", "Code"), ("Cursor", "Cursor"), ("Windsurf", "Windsurf"), ("Claude", "Claude"),
    ("Slack", "Slack"), ("discord", "Discord"), ("Notion", "Notion"), ("Microsoft Teams", "Microsoft Teams"),
]
private let editorCacheDirs = ["Cache", "CachedData", "Code Cache", "GPUCache", "CachedExtensionVSIXs",
                               "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "Service Worker/CacheStorage", "logs"]

// MARK: - Rules

enum Rules {
    static let all: [Rule] = [
        Rule(id: "app-caches", name: "App caches",
             why: "This skips Apple caches and apps that are still open.",
             safety: .safe) { ctx in
            let pkg = Set(packageCacheRels.filter { $0.hasPrefix("Library/Caches/") }.map { ($0 as NSString).lastPathComponent })
            return kids(Paths.h("Library/Caches")) { u in
                let n = u.lastPathComponent
                return !n.hasPrefix("com.apple.") && !pkg.contains(n) && !ctx.isRunning(n) && n != "local.sweep"
            }
        },
        Rule(id: "logs", name: "Logs",
             why: "Keep these if you’re troubleshooting an app.",
             safety: .safe) { _ in kids(Paths.h("Library/Logs")) },
        Rule(id: "xcode-derived", name: "Xcode build files",
             why: "Xcode will recreate these files the next time you build.",
             safety: .safe) { _ in kids(Paths.h("Library/Developer/Xcode/DerivedData")) },
        Rule(id: "simulator-caches", name: "Simulator caches",
             why: "The next simulator launch may take longer.",
             safety: .safe) { _ in kids(Paths.h("Library/Developer/CoreSimulator/Caches")) },
        Rule(id: "package-caches", name: "Package manager caches",
             why: "Tools like Homebrew and npm may need to download these packages again.",
             safety: .safe) { _ in existing(packageCacheRels) },
        Rule(id: "editor-caches", name: "Editor & AI app caches",
             why: "Only closed apps are included.",
             safety: .safe) { ctx in
            var c = Collected()
            for app in editorApps where !ctx.isRunning(app.appName) {
                c = c + existing(editorCacheDirs.map { "Library/Application Support/\(app.folder)/\($0)" })
            }
            return c
        },
        Rule(id: "device-support", name: "Device support files",
             why: "Xcode uses these files to debug apps on connected devices.",
             safety: .review) { _ in
            ["iOS DeviceSupport", "watchOS DeviceSupport", "tvOS DeviceSupport", "visionOS DeviceSupport"]
                .map { kids(Paths.h("Library/Developer/Xcode/\($0)")) }.reduce(Collected(), +)
        },
        Rule(id: "xcode-archives", name: "Xcode archives",
             why: "You may need these builds to read crash reports from older releases.",
             safety: .review) { _ in kids(Paths.h("Library/Developer/Xcode/Archives")) },
        Rule(id: "ios-backups", name: "iPhone & iPad backups",
             why: "Make sure you have a newer backup you can restore from.",
             safety: .review) { _ in kids(Paths.h("Library/Application Support/MobileSync/Backup")) },
        Rule(id: "old-installers", name: "Installers in Downloads",
             why: "If the app is already installed, you may no longer need its installer.",
             safety: .review) { _ in
            let exts: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]
            return kids(Paths.h("Downloads")) { exts.contains($0.pathExtension.lowercased()) }
        },
    ] + ProjectFolder.allCases.map { kind in
        Rule(id: kind.categoryID, name: kind.name, why: kind.why, safety: .review) { Collected(urls: $0.projects[kind] ?? []) }
    } + [
        Rule(id: "ai-models", name: "Local AI models",
             why: "Check that you can download these models again before removing your local copies.",
             safety: .review) { _ in
            existing([".ollama/models", ".cache/huggingface/hub", ".cache/lm-studio/models", ".lmstudio/models"])
        },
    ]
}

public enum Scanner {
    public static var categoryIDs: [String] { Rules.all.map(\.id) }

    /// Read-only scan. Nothing is changed.
    public static func scan(progress: ((String) -> Void)? = nil) -> [CleanCategory] {
        let ctx = ScanContext.current()
        let rules = Rules.all
        let collected = rules.map { $0.collect(ctx) }
        // A file linked into several items counts for the first. Put review first: removing only the safe copy
        // frees nothing, and an item that holds nothing else must not be preselected.
        let order = rules.indices.filter { rules[$0].safety == .review } + rules.indices.filter { rules[$0].safety == .safe }
        let targets = order.flatMap { i in collected[i].urls.filter(Protection.allowed).map { (rule: i, url: $0) } }
        var unread = rules.indices.map { i in targets.count { $0.rule == i } }
        for (rule, count) in zip(rules, unread) where count == 0 { progress?(rule.name) }
        let lock = NSLock()
        let sizes = FS.sizes(of: targets.map(\.url)) { i in
            let rule = targets[i].rule
            let done = lock.withLock { unread[rule] -= 1; return unread[rule] == 0 }
            if done { progress?(rules[rule].name) }
        }
        var items = [[CleanItem]](repeating: [], count: rules.count)
        // Check again: something may have been added to Never Touch while the sizes were read.
        for (target, size) in zip(targets, sizes) where size > 0 && Protection.allowed(target.url) {
            items[target.rule].append(CleanItem(path: target.url.standardizedFileURL.path, size: size))
        }
        return rules.enumerated().map { i, rule in
            CleanCategory(id: rule.id, name: rule.name, why: rule.why, safety: rule.safety,
                          items: items[i].sorted { $0.size > $1.size }, noAccess: collected[i].denied)
        }
    }
}
