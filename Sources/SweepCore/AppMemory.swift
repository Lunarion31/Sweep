import Foundation
import Darwin

/// Memory used by one running app, its helper processes included.
public struct AppMemoryUsage: Identifiable, Equatable, Sendable {
    public var id: pid_t { pid }
    /// The app's own process.
    public let pid: pid_t
    public let name: String
    public let bundlePath: String
    /// Sum of the footprints of every process inside the app's bundle, as in Activity Monitor's Memory column.
    public let bytes: UInt64
}

/// Per-app memory, measured for the current user's processes only.
public enum AppMemory {
    /// A regular app that is running, as NSRunningApplication reports it.
    public struct App: Equatable, Sendable {
        public let pid: pid_t
        public let name: String
        public let bundlePath: String
        public init(pid: pid_t, name: String, bundlePath: String) {
            self.pid = pid; self.name = name; self.bundlePath = bundlePath
        }
    }

    /// One process: its executable, its parent, the app macOS holds responsible for it, and its footprint.
    public struct Process: Equatable, Sendable {
        public let pid: pid_t
        public let parent: pid_t
        /// 0 when unknown. Safari's tabs, for example, run in WebKit processes Safari is responsible for.
        public let responsible: pid_t
        public let path: String
        public let bytes: UInt64
        public init(pid: pid_t, parent: pid_t = 0, responsible: pid_t = 0, path: String, bytes: UInt64) {
            self.pid = pid; self.parent = parent; self.responsible = responsible; self.path = path; self.bytes = bytes
        }
    }

    /// Credits each process to the innermost app whose bundle holds its executable, so Simulator.app
    /// inside Xcode.app counts as Simulator. An app's own pid always counts toward it, even if the
    /// paths differ (a translocated or symlinked copy). A process outside every bundle, such as a
    /// WebKit tab or a shell an app started, goes to the app macOS holds responsible for it; other
    /// processes are left out.
    /// An app's bundle is both its reported path and the bundle its own executable runs from, so its
    /// helpers are found when the two differ.
    /// When several copies of one app run from the same bundle (`open -n`), a helper goes to the copy
    /// responsible for it or descends from; otherwise it goes to the oldest copy (lowest pid).
    public static func attribute(_ processes: [Process], to apps: [App]) -> [AppMemoryUsage] {
        let byPID = Dictionary(apps.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        let parents = Dictionary(processes.map { ($0.pid, $0.parent) }, uniquingKeysWith: { first, _ in first })
        var roots = apps.map { (path: $0.bundlePath, app: $0) }
        for process in processes {
            guard let app = byPID[process.pid], let root = bundle(of: process.path), root != app.bundlePath else { continue }
            roots.append((root, app))
        }
        // Longest bundle path first, so the first match is the innermost app.
        roots.sort { $0.path.count > $1.path.count }
        func owner(of process: Process) -> App? {
            if let app = byPID[process.pid] { return app }
            guard let innermost = roots.first(where: { process.path.hasPrefix($0.path + "/") }) else {
                return byPID[process.responsible]
            }
            let copies = roots.filter { $0.path == innermost.path }.map(\.app)
            guard copies.count > 1 else { return innermost.app }
            if let copy = copies.first(where: { $0.pid == process.responsible }) { return copy }
            let fallback = copies.min { $0.pid < $1.pid } ?? innermost.app
            var ancestor = process.parent, seen: Set<pid_t> = [process.pid]
            while ancestor > 1, seen.insert(ancestor).inserted {
                if let copy = copies.first(where: { $0.pid == ancestor }) { return copy }
                guard let next = parents[ancestor] else { break }
                ancestor = next
            }
            return fallback
        }
        var totals: [pid_t: UInt64] = [:]
        for process in processes {
            guard let app = owner(of: process) else { continue }
            totals[app.pid, default: 0] += process.bytes
        }
        return apps.compactMap { app in
            totals[app.pid].map { AppMemoryUsage(pid: app.pid, name: app.name, bundlePath: app.bundlePath, bytes: $0) }
        }.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The .app bundle an app executable runs from: `/X/Foo.app/Contents/MacOS/Foo` gives `/X/Foo.app`.
    static func bundle(of executable: String) -> String? {
        guard let range = executable.range(of: "/Contents/MacOS/", options: .backwards) else { return nil }
        let root = String(executable[..<range.lowerBound])
        return root.hasSuffix(".app") ? root : nil
    }

    /// macOS's record of which app is responsible for a process, the one Activity Monitor uses.
    /// It isn't public API, so it's looked up at run time; if it's ever gone, this returns 0.
    private static let responsibleFor: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
                                 "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    static func responsible(for pid: pid_t) -> pid_t {
        guard let owner = responsibleFor?(pid), owner > 0, owner != pid else { return 0 }
        return owner
    }

    /// Every process of the current user with its executable path and footprint.
    /// Processes that end or can't be read mid-sweep are skipped. Safe to call off the main thread.
    public static func processes() -> [Process] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.stride))
        }
        guard count > 0 else { return [] }
        let user = getuid()
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        var result: [Process] = []
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == user else { continue }
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            var usage = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard status == 0 else { continue }
            result.append(Process(pid: pid, parent: pid_t(info.pbi_ppid), responsible: responsible(for: pid), path: String(cString: path), bytes: usage.ri_phys_footprint))
        }
        return result
    }
}
