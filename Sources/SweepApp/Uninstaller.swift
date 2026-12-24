import SwiftUI
import SweepCore

/// Uninstall apps together with the files they leave in Library.
@Observable @MainActor
final class Uninstaller {
    struct Row: Identifiable, Hashable {
        var id: String { app.path }
        let app: InstalledApp
        var size: Int64?
        var lastUsed: Date?
    }
    /// The pseudo-app that lists leftovers of apps that are gone.
    static let orphansID = "#orphans"

    var rows: [Row] = []
    var loading = false
    var loaded = false
    var query = ""
    var current: String?
    var leftovers: [Leftover] = []
    var picked: Set<String> = []
    var finding = false
    /// Name of an app macOS wouldn't let Sweep move.
    var blocked: String?
    @ObservationIgnored private var sizing: Task<Void, Never>?
    @ObservationIgnored private var finder: Task<Void, Never>?

    var currentRow: Row? { rows.first { $0.id == current } }
    var filtered: [Row] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? rows : rows.filter { $0.app.name.localizedCaseInsensitiveContains(q) || $0.app.bundleID.localizedCaseInsensitiveContains(q) }
    }

    func load(select path: String? = nil) {
        loading = true
        sizing?.cancel()
        sizing = Task.detached(priority: .userInitiated) { [weak self] in
            let apps = AppLeftovers.installed()
            await MainActor.run {
                guard let self else { return }
                let old = Dictionary(uniqueKeysWithValues: self.rows.map { ($0.id, $0) })
                self.rows = apps.map { Row(app: $0, size: old[$0.path]?.size, lastUsed: old[$0.path]?.lastUsed) }
                self.loading = false; self.loaded = true
                if let path { self.open(path) }
            }
            @Sendable func update(_ app: InstalledApp, _ change: @escaping (inout Row) -> Void) {
                DispatchQueue.main.async {
                    guard let self, let i = self.rows.firstIndex(where: { $0.id == app.path }) else { return }
                    change(&self.rows[i])
                }
            }
            DispatchQueue.concurrentPerform(iterations: apps.count) { i in
                let used = AppLeftovers.lastUsed(apps[i])
                update(apps[i]) { $0.lastUsed = used }
            }
            let sizes = FS.sizes(of: apps.map { URL(fileURLWithPath: $0.path) }, finished: { i, sizes in
                let size = sizes[i]
                update(apps[i]) { $0.size = size }
            })
            guard !Task.isCancelled else { return }
            for (app, size) in zip(apps, sizes) { update(app) { $0.size = size } }
        }
    }

    /// Selects an app (adding it if it lives outside the usual folders) and finds its leftovers.
    func open(_ path: String) {
        if path != Self.orphansID, !rows.contains(where: { $0.id == path }),
           let app = InstalledApp(url: URL(fileURLWithPath: path)) {
            rows.insert(Row(app: app, size: FS.size(of: URL(fileURLWithPath: path))), at: 0)
        }
        current = path
        blocked = nil
        leftovers = []; picked = []
        finding = true
        finder?.cancel()
        let app = rows.first { $0.id == path }?.app
        let installed = rows.map(\.app)
        finder = Task.detached(priority: .userInitiated) { [weak self] in
            let found: [Leftover]
            if let app {
                found = AppLeftovers.leftovers(for: app)
            } else {
                found = AppLeftovers.orphans(installed: installed, isInstalled: { id in
                    NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil
                })
            }
            let allowed = found.filter { !NeverTouch.shared.isExcluded($0.path) }
            await MainActor.run {
                guard let self, self.current == path, !Task.isCancelled else { return }
                self.leftovers = allowed
                self.picked = Set(allowed.map(\.path))
                self.finding = false
            }
        }
    }

    func forget(_ paths: Set<String>) {
        func gone(_ p: String) -> Bool { paths.contains(p) || paths.contains { p.hasPrefix($0 + "/") } }
        leftovers.removeAll { gone($0.path) }
        picked = picked.filter { !gone($0) }
        if let current, gone(current) {
            rows.removeAll { $0.id == current }
            self.current = nil
        }
    }
}

// MARK: - View

struct UninstallerView: View {
    @Environment(AppState.self) var state
    private var model: Uninstaller { state.uninstaller }
    @State private var dropping = false

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            VStack(spacing: 8) {
                TextField("Search apps", text: $model.query).textFieldStyle(.roundedBorder).padding(.horizontal, 10)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        orphanRow
                        ForEach(model.filtered) { row in appRow(row) }
                    }.padding(.horizontal, 6).padding(.bottom, 12)
                }
            }
            .frame(width: 280).padding(.top, 2)
            Divider().opacity(0.5)
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.leading, 18)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Theme.color("apps"), style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(16).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let app = urls.first(where: { $0.pathExtension == "app" }) else { return false }
            model.open(app.path)
            return true
        } isTargeted: { dropping = $0 }
        .onAppear { if !model.loaded && !model.loading { model.load() } }
    }

    private var orphanRow: some View {
        let on = model.current == Uninstaller.orphansID
        return Button { model.open(Uninstaller.orphansID) } label: {
            HStack(spacing: 10) {
                Image(systemName: "questionmark.app.dashed").font(.system(size: 20)).foregroundStyle(Theme.text2)
                    .frame(width: 30, height: 30)
                Text("Removed apps").font(uiFont(13, .medium))
                Spacer()
            }.padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.white.opacity(0.1) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help("Leftovers from apps that are no longer installed")
    }

    private func appRow(_ row: Uninstaller.Row) -> some View {
        let on = model.current == row.id
        return Button { model.open(row.id) } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: row.app.path)).resizable().frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.app.name).font(uiFont(13, .medium)).lineLimit(1)
                    Text(row.lastUsed.map { "Opened " + relative($0) } ?? "Never opened")
                        .font(uiFont(10.5)).foregroundStyle(Theme.text3).lineLimit(1)
                }
                Spacer()
                Text(row.size.map(FS.format) ?? "—").font(mono(11)).foregroundStyle(Theme.text2).fixedSize()
            }.padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 9).fill(on ? Color.white.opacity(0.1) : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .contextMenu { PathMenu(path: row.app.path) }
    }

    @ViewBuilder private var detail: some View {
        if model.current == nil {
            ScanStart(kind: .apps, title: "Uninstall apps completely",
                      detail: "Pick an app, or drop one here. Sweep finds its settings, caches and support files too.")
        } else {
            let row = model.currentRow
            let running = row.map { r in NSRunningApplication.runningApplications(withBundleIdentifier: r.app.bundleID) } ?? []
            let managed = row.flatMap { ManagedInstall.identify($0.app.path) }
            let picked = model.leftovers.filter { model.picked.contains($0.path) }
            let total = picked.reduce(0) { $0 + $1.size } + (row?.size ?? 0)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    if let row {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: row.app.path)).resizable().frame(width: 56, height: 56)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.app.name).font(uiFont(20, .semibold))
                            Text([row.app.version.map { "Version " + $0 }, row.size.map(FS.format), row.app.bundleID]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(mono(11)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                        }
                    } else {
                        Text("Leftovers from removed apps").font(uiFont(20, .semibold))
                    }
                    Spacer()
                }
                if !running.isEmpty, let row {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.review)
                        Text("\(row.app.name) is open. Quit it before uninstalling.").font(uiFont(12.5))
                        Spacer()
                        Button("Quit \(row.app.name)") { running.forEach { $0.terminate() } }
                            .buttonStyle(.sweep(size: .small))
                    }.padding(10).background(Theme.review.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                }
                if let name = model.blocked {
                    HStack(spacing: 10) {
                        Image(systemName: "lock.fill").foregroundStyle(Theme.review)
                        Text("macOS didn't let Sweep move \(name). Turn on Sweep under App Management, then try again. Nothing was removed.")
                            .font(uiFont(12.5)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Open Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")!)
                        }.buttonStyle(.sweep(size: .small))
                    }.padding(10).background(Theme.review.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                }
                if let managed {
                    HStack(spacing: 10) {
                        Text("\(managed.launcher.name) manages this. Uninstall it there to keep the launcher in sync.").font(uiFont(12.5))
                        Spacer()
                        LauncherButton(install: managed)
                    }.padding(10).background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                }
                HStack {
                    Text(model.finding ? "Looking for related files…" : model.leftovers.isEmpty ? "No related files found" : "Related files")
                        .font(uiFont(13, .semibold))
                    Spacer()
                    if !model.leftovers.isEmpty {
                        Text(FS.format(model.leftovers.reduce(0) { $0 + $1.size })).font(mono(12)).foregroundStyle(Theme.text2)
                    }
                }
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.leftovers) { item in
                            if item.id != model.leftovers.first?.id { Divider().opacity(0.5) }
                            leftoverRow(item)
                        }
                    }.card(padding: model.leftovers.isEmpty ? 0 : 4)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Counter(bytes: total, size: 21)
                        Text(row == nil ? "\(picked.count) selected" : "App and \(picked.count) related \(picked.count == 1 ? "item" : "items")")
                            .font(uiFont(12)).foregroundStyle(Theme.text2)
                    }
                    Spacer()
                    HoldButton(title: row == nil ? "Hold to move to Trash" : "Hold to uninstall", width: 280,
                               disabled: state.busy || model.finding || !running.isEmpty || (row == nil && picked.isEmpty),
                               completed: state.confirmed("Uninstaller")) {
                        let items = picked.map { ($0.path, $0.size) }
                        if let row {
                            state.uninstall(row.app, size: row.size ?? 0, related: items)
                        } else {
                            state.trash(items, source: "Uninstaller")
                        }
                    }
                }
            }.padding(.horizontal, 24).padding(.bottom, 18)
        }
    }

    private func leftoverRow(_ item: Leftover) -> some View {
        let on = model.picked.contains(item.path)
        return HStack(spacing: 12) {
            Button {
                if on { model.picked.remove(item.path) } else { model.picked.insert(item.path) }
            } label: { Check(on: on, color: Theme.color("apps")) }
                .buttonStyle(.plain).accessibilityLabel("Select " + (item.path as NSString).lastPathComponent)
            Image(nsImage: fileIcon(item.path)).resizable().frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text((item.path as NSString).lastPathComponent).font(uiFont(12.5, .medium)).lineLimit(1).truncationMode(.middle)
                Text(item.kind + (model.current == Uninstaller.orphansID ? item.owner.map { " · " + $0 } ?? "" : ""))
                    .font(uiFont(11)).foregroundStyle(Theme.text2)
            }
            Spacer()
            Text(FS.format(item.size)).font(mono(11.5)).foregroundStyle(Theme.text2)
            Button("Show in Finder", systemImage: "magnifyingglass") { reveal(item.path) }
                .buttonStyle(.sweep(.icon, size: .small))
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .help(shortPath(item.path))
    }
}
