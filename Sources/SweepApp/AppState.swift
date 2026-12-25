import SwiftUI
import SweepCore

struct Banner: Identifiable {
    let id = UUID()
    let message: String
    let entries: [HistoryEntry]
    var isError = false
    /// An optional link, shown as a button (for announcements).
    var link: (title: String, url: URL)? = nil
}

@MainActor
@Observable
final class AppState {
    var showSettings = false
    var archiveRequest: URL?
    /// Asks the main window to open a tool, from Services, the Dock or the menu bar.
    var route: Route?
    let smart = SmartCleanup()
    let uninstaller = Uninstaller()
    let memoryApps = MemoryApps()

    enum Route: Equatable {
        case smart([URL])
        case uninstall(String?)
    }

    /// Opens files from anywhere: apps go to the uninstaller, everything else to Smart Cleanup.
    func open(_ urls: [URL]) {
        let apps = urls.filter { $0.pathExtension == "app" }
        if apps.count == urls.count, let app = apps.first {
            route = .uninstall(app.path)
        } else if !urls.isEmpty {
            route = .smart(urls)
        }
    }
    let archive = ArchiveJob()
    var archives = ArchiveLibrary()

    // Clean Up
    var categories: [CleanCategory] = []
    var selected: Set<String> = []
    var queue = RemovalQueue()
    var dismissedProjects: Set<String> = []
    var scanning = false
    var scanStatus = ""
    var lastScan: Date?
    var snapshots: [LocalSnapshots.Snapshot] = []
    var snapshotsUnreadable = false
    var thinning = false

    // Large files
    var largeFiles: [FoundFile] = []
    var largeSelected: Set<String> = []
    var largeScanning = false
    var largeStatus = ""
    var largeScanned = false

    // Duplicates
    var dupGroups: [DuplicateGroup] = []
    var dupTrash: Set<String> = []
    var dupScanning = false
    var dupStatus = ""
    var dupScanned = false

    // Shared
    var history: [HistoryEntry] = History.load()
    var neverTouch: [String] = NeverTouch.shared.paths
    var banner: Banner?
    var busy = false

    // Keep a successful control visible briefly even when the last item disappears.
    private var confirmation: (source: String, date: Date)?
    func confirmed(_ source: String) -> Date? {
        confirmation?.source == source ? confirmation?.date : nil
    }
    private func confirm(_ source: String) {
        let now = Date()
        confirmation = (source, now)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            if self?.confirmation?.date == now { self?.confirmation = nil }
        }
    }

    // Disk breakdown (particle bar)
    var slices: [String: Int64] = [:]
    var partialGroups: Set<String> = []
    var groupEntries: [String: [FolderEntry]] = [:]
    var slicesDone: Set<String> = []
    var measuring = false
    var measuringPath = ""
    var hovered: String?
    let field = ParticleField()
    private var lastPathUpdate = Date.distantPast

    // Monitor
    var disk = DiskInfo.current()
    var memory = MemoryInfo.current()
    var cpu: Double = 0
    private let cpuMonitor = CPUMonitor()
    @ObservationIgnored private var timer: Timer?

    init() {
        _ = cpuMonitor.sample()
        liveStats(false)
    }

    deinit { timer?.invalidate() }

    /// Memory and CPU are only shown in the menu bar panel, so they're sampled every 2 s while it's open.
    /// Otherwise only free disk space is checked, every 30 s.
    func liveStats(_ live: Bool) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: live ? 2 : 30, repeats: true) { [weak self] _ in
            Task { @MainActor in live ? self?.refreshStats() : self?.refreshDisk() }
        }
        timer?.tolerance = live ? 0.2 : 5
    }

    func refreshDisk() {
        let current = DiskInfo.current()
        if disk != current { disk = current }
    }

    func refreshStats() {
        refreshDisk()
        let mem = MemoryInfo.current()
        if mem.used != memory.used || mem.total != memory.total { memory = mem }
        let load = cpuMonitor.sample()
        if abs(load - cpu) >= 0.005 { cpu = load }
    }

    // MARK: Breakdown

    var breakdownDone: Bool { slicesDone.count == Breakdown.groups.count }
    var otherBytes: Int64 { max(0, disk.used - slices.values.reduce(0, +)) }

    /// Segments in bar order; "System & other" appears once everything else is measured.
    var segments: [BarSegment] {
        var list = Breakdown.groups.map { BarSegment(id: $0.id, bytes: slices[$0.id] ?? 0) }
        if breakdownDone { list.append(BarSegment(id: Breakdown.otherID, bytes: otherBytes)) }
        return list
    }

    func bytes(for groupID: String) -> Int64 { groupID == Breakdown.otherID ? otherBytes : (slices[groupID] ?? 0) }

    func measureBreakdown() {
        guard !measuring else { return }
        measuring = true
        slices = [:]
        slicesDone = []
        groupEntries = [:]
        partialGroups = []
        Task.detached(priority: .userInitiated) {
            // Together they would only slow each other down, and the list takes a fraction of the time.
            while await self.scanning { try? await Task.sleep(for: .milliseconds(20)) }
            Breakdown.measure(onEntries: { id, rows in
                DispatchQueue.main.async { self.groupEntries[id] = rows }
            }, onPartial: { id in
                DispatchQueue.main.async { self.partialGroups.insert(id) }
            }) { id, bytes, path, finished in
                DispatchQueue.main.async {
                    if (self.slices[id] ?? 0) < bytes || finished { self.slices[id] = bytes }
                    if finished { self.slicesDone.insert(id) }
                    if !path.isEmpty, Date().timeIntervalSince(self.lastPathUpdate) > 0.08 {
                        self.measuringPath = path
                        self.lastPathUpdate = Date()
                    }
                }
            }
            await MainActor.run { self.measuring = false; self.measuringPath = "" }
        }
    }

    /// Particles fly off the slices the removed items came from; the space moves into Trash.
    private func animateMoveToTrash(_ entries: [HistoryEntry], groupFor: (String) -> String) {
        if !entries.isEmpty { groupEntries.removeAll() }
        var perGroup: [String: Int64] = [:]
        for e in entries { perGroup[groupFor(e.originalPath), default: 0] += e.size }
        for (g, freed) in perGroup where g != "trash" {
            let have = bytes(for: g)
            if have > 0 { field.dissolve(g, fraction: Double(freed) / Double(have)) }
            if g != Breakdown.otherID { slices[g] = max(0, have - freed) }
        }
        if !slices.isEmpty { slices["trash", default: 0] += perGroup.values.reduce(0, +) }
    }

    func groupForPath(_ path: String) -> String {
        Breakdown.groupID(forPath: path)
    }

    // MARK: Clean Up

    var allItems: [CleanItem] { categories.flatMap(\.items) }
    var cleanupSelection: [(String, Int64)] {
        let scanned = allItems.filter { selected.contains($0.path) && !queue.overlaps($0.path) }
        return scanned.map { ($0.path, $0.size) } + queue.items.map { ($0.path, $0.size) }
    }
    var selectedTotal: Int64 { cleanupSelection.reduce(0) { $0 + $1.1 } }

    func enqueue(_ item: FolderEntry) {
        guard !busy else { return }
        queue.add(item)
        // A manually chosen child must never cause an entire preselected cache to move.
        selected = selected.filter { !queue.overlaps($0) }
    }
    var safeTotal: Int64 { categories.filter { $0.safety == .safe }.reduce(0) { $0 + $1.total } }

    func scan() {
        guard !scanning else { return }
        scanning = true
        scanStatus = "Starting…"
        loadSnapshots()
        Task.detached(priority: .userInitiated) {
            let cats = Scanner.scan { name in Task { @MainActor in self.scanStatus = "Checked \(name)" } }
            await MainActor.run {
                self.dismissedProjects.removeAll()
                self.categories = cats
                self.selected = Set(cats.filter { $0.safety == .safe }.flatMap { $0.items.map(\.path) }.filter { !self.queue.overlaps($0) })
                self.lastScan = Date()
                self.scanning = false
            }
        }
    }

    var showsSnapshots: Bool { !snapshots.isEmpty || snapshotsUnreadable || confirmed("Snapshots") != nil }

    func loadSnapshots() {
        guard !thinning else { return }
        Task {
            let found = await Task.detached(priority: .utility) { try? LocalSnapshots.list() }.value
            if !thinning { show(found) }
        }
    }

    func thinSnapshots() {
        guard !busy, !thinning, !snapshots.isEmpty else { return }
        busy = true
        thinning = true
        let confirmed = snapshots
        Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { try LocalSnapshots.thin(confirmed: confirmed) }.value
                switch result {
                case .thinned(let removed, let remaining):
                    show(remaining)
                    if removed > 0 { confirm("Snapshots") }
                case .changed(let current): show(current)
                case .unverified: show(nil)
                }
                banner = Banner(message: Self.message(result), entries: [], isError: result == .unverified)
                thinning = false
            } catch {
                banner = Banner(message: error.localizedDescription, entries: [], isError: true)
                thinning = false
                loadSnapshots()
            }
            busy = false
            refreshDisk()
        }
    }

    private func show(_ found: [LocalSnapshots.Snapshot]?) {
        snapshots = found ?? []
        snapshotsUnreadable = found == nil
    }

    static func message(_ result: LocalSnapshots.ThinResult) -> String {
        switch result {
        case .thinned(removed: 0, let remaining):
            remaining.isEmpty ? "There are no Time Machine snapshots left to thin" : "macOS kept every Time Machine snapshot"
        case .thinned(let removed, _): "Removed \(removed) Time Machine \(removed == 1 ? "snapshot" : "snapshots")"
        case .changed: "New snapshots appeared, so check the list and hold again"
        case .unverified: "Thinning finished, but the remaining snapshots couldn’t be read"
        }
    }

    func cleanSelected() {
        guard !scanning else { return }
        trash(cleanupSelection, source: "Clean Up")
    }

    // MARK: Large files / duplicates

    func scanLarge() {
        guard !largeScanning else { return }
        largeStatus = "Reading your home folder…"
        largeScanning = true
        Task.detached(priority: .userInitiated) {
            let files = LargeFiles.find { n in Task { @MainActor in self.largeStatus = "Scanned \(n.formatted()) files" } }
            await MainActor.run {
                self.largeFiles = files
                self.largeSelected = []
                self.largeScanning = false
                self.largeScanned = true
            }
        }
    }

    func scanDuplicates() {
        guard !dupScanning else { return }
        dupStatus = "Reading your home folder…"
        dupScanning = true
        Task.detached(priority: .userInitiated) {
            let groups = Duplicates.find { s in Task { @MainActor in self.dupStatus = s } }
            await MainActor.run {
                self.dupGroups = groups
                self.dupTrash = Set(groups.flatMap { $0.files.dropFirst().map(\.path) })
                self.dupScanning = false
                self.dupScanned = true
            }
        }
    }

    /// Toggle a duplicate; never lets every copy in a group be marked.
    func toggleDuplicate(_ path: String, in group: DuplicateGroup) {
        if dupTrash.contains(path) {
            dupTrash.remove(path)
        } else {
            let others = group.files.filter { $0.path != path && !dupTrash.contains($0.path) }
            if !others.isEmpty { dupTrash.insert(path) }
        }
    }

    // MARK: Trash / Put Back

    func trash(_ items: [(String, Int64)], source: String) {
        guard !items.isEmpty, !busy else { return }
        busy = true
        Task.detached(priority: .userInitiated) {
            let r = Remover.trash(items.map { (path: $0.0, size: $0.1) }, source: source)
            await self.finish(r, source: source)
        }
    }

    /// Moves an app to the Trash, then its related files, but only once the app itself is gone,
    /// so a blocked uninstall never leaves an app without its settings.
    func uninstall(_ app: InstalledApp, size: Int64, related: [(String, Int64)]) {
        guard !busy else { return }
        busy = true
        uninstaller.blocked = nil
        Task.detached(priority: .userInitiated) {
            var r = Remover.trash([(path: app.path, size: size)], source: "Uninstaller")
            if r.removed.isEmpty, let entry = await Self.recycle(app.path, size: size) {
                // Finder-backed recycling can succeed where a direct move is refused.
                History.add([entry])
                r = Remover.Result()
                r.removed = [entry]
            }
            if r.removed.isEmpty {
                await MainActor.run {
                    self.busy = false
                    self.uninstaller.blocked = app.name
                }
                return
            }
            let rest = Remover.trash(related.map { (path: $0.0, size: $0.1) }, source: "Uninstaller")
            r.removed += rest.removed
            r.failed += rest.failed
            await self.finish(r, source: "Uninstaller")
        }
    }

    @MainActor private static func recycle(_ path: String, size: Int64) async -> HistoryEntry? {
        guard let moved = try? await NSWorkspace.shared.recycle([URL(fileURLWithPath: path)]),
              let to = moved.values.first else { return nil }
        return HistoryEntry(id: UUID(), date: Date(), originalPath: path, trashPath: to.path, size: size, source: "Uninstaller")
    }

    private func finish(_ r: Remover.Result, source: String) {
                self.busy = false
                if !r.removed.isEmpty && r.failed.isEmpty { self.confirm(source) }
                self.animateMoveToTrash(r.removed, groupFor: self.groupForPath)
                self.forget(Set(r.removed.map(\.originalPath)))
                self.history = History.load()
                self.refreshStats()
                var msg = "Moved \(FS.format(r.freed)) to the Trash"
                if !r.failed.isEmpty { msg += " · \(r.failed.count) couldn’t be moved (in use or no permission)" }
                self.banner = Banner(message: msg, entries: r.removed, isError: r.removed.isEmpty)
    }

    /// Drop removed paths (and anything inside them) from every list.
    private func forget(_ paths: Set<String>) {
        queue.forget(paths)
        smart.forget(paths)
        uninstaller.forget(paths)
        func gone(_ p: String) -> Bool { paths.contains(p) || paths.contains { p.hasPrefix($0 + "/") } }
        categories = categories.map { var c = $0; c.items.removeAll { gone($0.path) }; return c }
        selected = selected.filter { !gone($0) }
        largeFiles.removeAll { gone($0.path) }
        largeSelected = largeSelected.filter { !gone($0) }
        dupGroups = dupGroups.compactMap { g in
            let files = g.files.filter { !gone($0.path) }
            return files.count > 1 ? DuplicateGroup(id: g.id, size: g.size, files: files) : nil
        }
        dupTrash.formIntersection(dupGroups.flatMap { $0.files.map(\.path) })
        for group in dupGroups where group.files.allSatisfy({ dupTrash.contains($0.path) }) {
            if let first = group.files.first { dupTrash.remove(first.path) }
        }
    }

    /// Entries Sweep put in the Trash that are still there.
    var trashedBySweep: [HistoryEntry] { history.filter { $0.trashPath != nil } }

    /// Permanently delete what Sweep put in the Trash.
    func purge(_ entries: [HistoryEntry], fromToast: Bool = false) {
        guard !entries.isEmpty, !busy else { return }
        busy = true
        Task.detached(priority: .userInitiated) {
            let r = Remover.purge(entries)
            await MainActor.run {
                self.busy = false
                self.groupEntries["trash"] = nil
                let trash = self.slices["trash"] ?? 0
                if r.freed > 0 && trash > 0 {
                    self.field.dissolve("trash", fraction: Double(r.freed) / Double(trash))
                    self.slices["trash"] = max(0, trash - r.freed)
                }
                self.history = History.load()
                self.refreshStats()
                if r.failed == 0 && r.freed > 0 { self.confirm(fromToast ? "Toast" : "History") }
                self.banner = Banner(message: r.failed == 0 ? "Permanently deleted \(FS.format(r.freed))"
                                                         : "Deleted \(FS.format(r.freed)) · \(r.failed) couldn’t be deleted",
                                     entries: [], isError: r.failed > 0 && r.freed == 0)
            }
        }
    }

    func putBack(_ entries: [HistoryEntry]) {
        var errors: [String] = []
        var restored: [HistoryEntry] = []
        for e in entries {
            do { try Remover.putBack(e); restored.append(e) } catch { errors.append(error.localizedDescription) }
        }
        history = History.load()
        refreshStats()
        let ok = entries.count - errors.count
        if ok > 0 { groupEntries.removeAll() }
        if ok > 0, slices["trash"] != nil {
            for e in restored {
                let g = groupForPath(e.originalPath)
                if g != Breakdown.otherID { slices[g, default: 0] += e.size }
                slices["trash"] = max(0, (slices["trash"] ?? 0) - e.size)
            }
        }
        banner = errors.isEmpty
            ? Banner(message: "Put back \(ok) item\(ok == 1 ? "" : "s")", entries: [])
            : Banner(message: "Put back \(ok) of \(entries.count). \(errors.first!)", entries: [], isError: true)
    }

    // MARK: Never Touch

    func neverTouch(_ path: String) {
        NeverTouch.shared.add(path)
        neverTouch = NeverTouch.shared.paths
        forget([path])
        // A selected directory can contain the newly excluded item.
        selected = selected.filter { !path.hasPrefix($0 + "/") }
        categories = categories.map { category in
            var updated = category
            updated.items.removeAll { path.hasPrefix($0.path + "/") }
            return updated
        }
    }

    func allowAgain(_ path: String) {
        NeverTouch.shared.remove(path)
        neverTouch = NeverTouch.shared.paths
    }
}
