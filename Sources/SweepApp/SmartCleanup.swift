import SwiftUI
import SweepCore

/// Smart Cleanup's state, kept on AppState so it survives switching tools.
@Observable @MainActor
final class SmartCleanup {
    var items: [TriageItem] = [] { didSet { regroup() } }
    /// Items by verdict, rebuilt only when the list changes, not on every redraw.
    private(set) var grouped: [(verdict: Verdict, items: [TriageItem], total: Int64)] = []
    var selected: Set<String> = []
    /// Folders or files to review; empty means the usual places in the home folder.
    var scope: [URL] = []
    var scanning = false
    var scanned = false
    var status = ""
    var asking = false
    var asked = 0
    var total = 0
    var error: String?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var apps: [InstalledApp] = []

    var scopeName: String {
        switch scope.count {
        case 0: "Home folder"
        case 1: scope[0].lastPathComponent
        default: "\(scope.count) items"
        }
    }

    private func regroup() {
        grouped = Verdict.allCases.compactMap { v in
            let list = items.filter { $0.verdict == v }
            return list.isEmpty ? nil : (v, list, list.reduce(0) { $0 + $1.size })
        }
    }

    func toggle(_ path: String) {
        if selected.contains(path) { selected.remove(path) } else { selected.insert(path) }
    }

    func scan(_ urls: [URL]? = nil) {
        if let urls { scope = urls }
        task?.cancel()
        scanning = true; scanned = false; error = nil; asking = false
        items = []; selected = []
        status = "Looking at \(scopeName)…"
        let scope = self.scope
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let apps = AppLeftovers.installed()
            var names: [String: String] = [:]
            for app in apps {
                names[app.name.lowercased().replacingOccurrences(of: " ", with: "")] = app.name
                names[app.name.lowercased()] = app.name
            }
            let links = FS.LinkTracker()
            var found: [TriageItem] = []
            if scope.isEmpty {
                for folder in Triage.pileFolders { found += Triage.items(in: Paths.h(folder), links: links) }
                let piles = Triage.pileFolders.map { Paths.h($0).path + "/" }
                let big = LargeFiles.find(minSize: 50_000_000, limit: 200)
                    .filter { f in !piles.contains { f.path.hasPrefix($0) } && !f.path.contains("/Library/")
                        && !f.path.contains("/.git/") && !f.path.contains("/node_modules/") }
                found += big.map { TriageItem(path: $0.path, size: $0.size, isFolder: false, modified: $0.modified, opened: $0.opened) }
                // Data left behind by apps you removed.
                let orphans = AppLeftovers.orphans(installed: apps, isInstalled: { id in
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
                }, minSize: 5 << 20)
                found += orphans.map {
                    TriageItem(path: $0.path, size: $0.size, isFolder: true, modified: nil, opened: nil, verdict: .belongs,
                               note: "\($0.kind) from an app that's no longer installed.", app: $0.owner)
                }
            } else {
                for url in scope {
                    var dir: ObjCBool = false
                    FileManager.default.fileExists(atPath: url.path, isDirectory: &dir)
                    if dir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path) {
                        found += Triage.items(in: url, links: links) { Task.isCancelled }
                    } else if let item = Triage.item(url, links: links) {
                        found.append(item)
                    }
                }
            }
            if Task.isCancelled { return }
            let excluded = NeverTouch.shared
            let triaged = found.filter { !excluded.isExcluded($0.path) }
                .map { $0.verdict == .belongs ? $0 : Triage.guess($0, apps: names) }
                .sorted { $0.size > $1.size }
            await MainActor.run {
                guard let self else { return }
                self.apps = apps
                self.items = Array(triaged.prefix(400))
                self.selected = Set(self.items.filter { $0.verdict == .trash }.map(\.path))
                self.scanning = false
                self.scanned = true
            }
        }
    }

    /// Sends the list to the AI in batches and replaces each rule-based verdict with its answer.
    func ask(names: Bool) {
        guard !asking, !items.isEmpty else { return }
        asking = true; error = nil
        let batches = stride(from: 0, to: items.count, by: 35).map { Array(items[$0..<min($0 + 35, items.count)]) }
        total = batches.count; asked = 0
        let installed = apps.map(\.name)
        task = Task { [weak self] in
            await withTaskGroup(of: [TriageItem]?.self) { group in
                var next = 0
                func add() {
                    guard next < batches.count else { return }
                    let batch = batches[next]; next += 1
                    group.addTask {
                        do {
                            let reply = try await AIReview.complete(
                                system: Triage.prompt,
                                facts: Triage.payload(batch, names: names, installed: names ? installed : []),
                                paths: batch.map(\.path), maxTokens: 2200)
                            return Triage.apply(reply, to: batch)
                        } catch {
                            await MainActor.run { self?.error = error.localizedDescription }
                            return nil
                        }
                    }
                }
                for _ in 0..<3 { add() }
                for await result in group {
                    guard let self else { return }
                    self.asked += 1
                    if let result { self.merge(result) }
                    if self.error != nil && result == nil { group.cancelAll(); break }
                    add()
                }
            }
            self?.asking = false
        }
    }

    private func merge(_ reviewed: [TriageItem]) {
        let byPath = Dictionary(uniqueKeysWithValues: reviewed.map { ($0.path, $0) })
        var list = items
        var picked = selected
        for i in list.indices {
            guard let r = byPath[list[i].path] else { continue }
            // Follow the AI's verdict for selection.
            if r.verdict == .trash { picked.insert(r.path) } else if list[i].verdict == .trash { picked.remove(r.path) }
            list[i] = r
        }
        selected = picked
        items = list
    }

    func stop() { task?.cancel(); asking = false; scanning = false }

    func forget(_ paths: Set<String>) {
        func gone(_ p: String) -> Bool { paths.contains(p) || paths.contains { p.hasPrefix($0 + "/") } }
        items.removeAll { gone($0.path) }
        selected = selected.filter { !gone($0) }
    }
}

// MARK: - View

struct SmartCleanupView: View {
    @Environment(AppState.self) var state
    @AppStorage("triageNames") private var names = true
    @State private var keySaved = false
    @State private var dropping = false

    private var model: SmartCleanup { state.smart }

    var body: some View {
        Group {
            if model.scanning || !model.scanned {
                ScanStart(kind: .smart,
                          title: model.scanning ? "Looking through your files" : "Find what you can let go",
                          detail: model.scanning ? model.status : "Sweep sorts Downloads, Desktop, big files and leftovers from removed apps. Drop files or folders here to review them instead.",
                          working: model.scanning, button: "Start", action: { model.scan([]) })
            } else if model.items.isEmpty {
                ScanStart(kind: .smart, title: "Nothing to review", detail: "\(model.scopeName) has nothing Sweep can sort.",
                          button: "Scan again", action: { model.scan() })
            } else {
                results
            }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(16).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            model.scan(files)
            return true
        } isTargeted: { dropping = $0 }
        .onAppear { keySaved = (try? ReviewKey.read()) != nil }
    }

    private var results: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Menu {
                    Button("Home folder") { model.scan([]) }
                    Button("Choose…") { choose() }
                } label: {
                    Label(model.scopeName, systemImage: "folder")
                }.menuStyle(.borderlessButton).fixedSize().help("What to review")
                Text("\(model.items.count) items · \(FS.format(model.items.reduce(0) { $0 + $1.size }))")
                    .font(uiFont(12)).foregroundStyle(Theme.text2)
                Spacer()
                if model.asking {
                    ProgressView(value: Double(model.asked), total: Double(max(1, model.total)))
                        .frame(width: 90).tint(Theme.accent)
                    Button("Stop") { model.stop() }
                } else if keySaved {
                    Toggle("Send names", isOn: $names).toggleStyle(.checkbox).font(uiFont(12))
                        .help("Send file names and folders to the AI. Without them it sees only types, sizes and dates.")
                    Button("Ask an AI", systemImage: "sparkles") { model.ask(names: names) }
                        .buttonStyle(.sweep(.primary))
                } else {
                    Button("Set up AI", systemImage: "sparkles") { state.showSettings = true }
                        .help("Add an OpenRouter key in Settings to have an AI sort these.")
                }
                Button("Rescan", systemImage: "arrow.clockwise") { model.scan() }
                    .buttonStyle(.sweep(.icon)).help("Rescan").disabled(model.asking)
            }.padding(.horizontal, 28)
            if let error = model.error {
                Text(error).font(uiFont(12)).foregroundStyle(Theme.review).padding(.horizontal, 28)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScrollView {
                let selected = model.selected
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.grouped, id: \.verdict) { group in
                        let paths = group.items.map(\.path)
                        let count = paths.reduce(0) { selected.contains($1) ? $0 + 1 : $0 }
                        TriageHeader(verdict: group.verdict, count: group.items.count, total: group.total,
                                     on: count == paths.count, mixed: count > 0 && count < paths.count) {
                            if count == paths.count { model.selected.subtract(paths) } else { model.selected.formUnion(paths) }
                        }
                        ForEach(group.items) { item in
                            TriageRow(item: item, color: group.verdict.color, on: selected.contains(item.path),
                                      first: item.id == group.items.first?.id, last: item.id == group.items.last?.id,
                                      toggle: model.toggle)
                                .equatable()
                        }
                    }
                }.padding(.horizontal, 28).padding(.bottom, 110)
            }
        }
        .overlay(alignment: .bottom) { bar }
    }

    private var bar: some View {
        let picked = model.items.filter { model.selected.contains($0.path) }
        let bytes = picked.reduce(0) { $0 + $1.size }
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Counter(bytes: bytes, size: 21)
                Text("\(picked.count) \(picked.count == 1 ? "item" : "items") selected").font(uiFont(12)).foregroundStyle(Theme.text2)
            }
            Spacer()
            HoldButton(title: "Hold to move to Trash", disabled: picked.isEmpty || state.busy || model.asking,
                       completed: state.confirmed("Smart Cleanup")) {
                state.trash(picked.map { ($0.path, $0.size) }, source: "Smart Cleanup")
            }
        }.floatingSelection()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.allowsMultipleSelection = true
        panel.prompt = "Review"
        if panel.runModal() == .OK { model.scan(panel.urls) }
    }
}

extension Verdict {
    var color: Color {
        switch self {
        case .trash: Theme.safe
        case .probably: Color(hex: 0x76BFFF)
        case .yours: Theme.accent
        case .keep: Theme.review
        case .belongs: Theme.color("apps")
        }
    }
}

private struct TriageHeader: View {
    let verdict: Verdict
    let count: Int
    let total: Int64
    let on: Bool
    let mixed: Bool
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: toggle) { Check(on: on, mixed: mixed, color: verdict.color) }
                .buttonStyle(.plain).accessibilityLabel("Select " + verdict.title)
            Circle().fill(verdict.color).frame(width: 7, height: 7)
            Text(verdict.title).font(uiFont(15, .semibold))
            Text("\(count)").font(mono(11)).foregroundStyle(Theme.text3)
            Spacer()
            Text(FS.format(total)).font(mono(12)).foregroundStyle(Theme.text2)
        }.padding(.top, 18).padding(.bottom, 8)
    }
}

/// Icons are looked up once per path; scrolling would otherwise ask Launch Services again for every row.
@MainActor private let iconCache: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>(); c.countLimit = 600; return c
}()
@MainActor private func cachedIcon(_ path: String) -> NSImage {
    if let hit = iconCache.object(forKey: path as NSString) { return hit }
    let icon = fileIcon(path)
    iconCache.setObject(icon, forKey: path as NSString)
    return icon
}

private struct TriageRow: View, Equatable {
    let item: TriageItem
    let color: Color
    let on: Bool
    let first: Bool
    let last: Bool
    let toggle: (String) -> Void

    static func == (a: Self, b: Self) -> Bool {
        a.item == b.item && a.on == b.on && a.first == b.first && a.last == b.last
    }

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: first ? 16 : 0, bottomLeadingRadius: last ? 16 : 0,
                                           bottomTrailingRadius: last ? 16 : 0, topTrailingRadius: first ? 16 : 0,
                                           style: .continuous)
        HStack(spacing: 12) {
            Button { toggle(item.path) } label: { Check(on: on, color: color) }
                .buttonStyle(.plain).accessibilityLabel("Select " + item.name)
            Image(nsImage: cachedIcon(item.path)).resizable().frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).font(uiFont(13, .medium)).lineLimit(1).truncationMode(.middle)
                    if let app = item.app {
                        Text(app).font(mono(9.5, .semibold)).foregroundStyle(Theme.text2)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Color.white.opacity(0.07), in: Capsule())
                    }
                    if item.reviewed {
                        Image(systemName: "sparkles").font(.system(size: 9)).foregroundStyle(Theme.accent)
                            .accessibilityLabel("Sorted by AI")
                    }
                }
                Text(item.note).font(uiFont(11.5)).foregroundStyle(Theme.text2).lineLimit(2)
            }
            Spacer(minLength: 8)
            Text(FS.format(item.size)).font(mono(12)).foregroundStyle(Theme.text2).fixedSize()
            Button("Show " + item.name + " in Finder", systemImage: "magnifyingglass") { reveal(item.path) }
                .buttonStyle(.sweep(.icon, size: .small)).help(shortPath(item.path))
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Theme.card, in: shape)
        .overlay(alignment: .bottom) {
            if !last { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 50) }
        }
        .contentShape(Rectangle())
        .contextMenu { PathMenu(path: item.path) }
    }
}
