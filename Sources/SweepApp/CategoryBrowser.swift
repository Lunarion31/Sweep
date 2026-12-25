import SwiftUI
import SweepCore

/// Browse one breakdown and stage selections for review in Clean Up.
struct CategoryBrowser: View {
    let group: UsageGroup
    var reviewQueue: () -> Void = {}
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @State private var stack: [URL] = []
    @State private var cache: [URL: Breakdown.Listing] = [:]
    @State private var refreshedRoot: Breakdown.Listing?
    @State private var refreshing = false
    @State private var search = ""

    @State private var showFolders = false
    @State private var system: SystemStorage?
    @State private var systemLoaded = false
    @State private var interim: Breakdown.Listing?
    @State private var generation = UUID()

    private var accent: Color { Theme.color(group.id) }
    private var waiting: Bool {
        stack.isEmpty && state.measuring && !state.slicesDone.contains(group.id) && group.id != Breakdown.otherID
    }
    private var listing: Breakdown.Listing? {
        if let folder = stack.last { return cache[folder] }
        return refreshedRoot ?? interim
    }
    private var rows: [FolderEntry]? {
        if !isOther && stack.isEmpty && !refreshing && refreshedRoot == nil { return state.groupEntries[group.id] }
        return listing?.entries
    }
    private var isOther: Bool { stack.isEmpty && group.id == Breakdown.otherID }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: group.symbol).foregroundStyle(accent).font(.system(size: 18))
                Text(group.name).font(uiFont(21, .semibold))
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    cache.removeAll()
                    refreshedRoot = nil
                    if group.id == Breakdown.otherID {
                        interim = nil
                        systemLoaded = false
                        system = nil
                        generation = UUID()
                    }
                    refreshing = true
                }.disabled(rows == nil || (isOther && refreshedRoot == nil))
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if isOther {
                Picker("Storage details", selection: $showFolders) {
                    Text("Overview").tag(false)
                    Text("Browse folders").tag(true)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if isOther && !showFolders {
                SystemReport(info: system, loaded: systemLoaded, total: state.otherBytes,
                             folders: refreshedRoot?.entries.reduce(Int64(0)) { $0 + $1.size },
                             partial: refreshedRoot?.partial ?? false) { showFolders = true }
            } else {
                browser
            }
            if !state.queue.items.isEmpty {
                Divider()
                HStack {
                    Label("\(state.queue.items.count) queued", systemImage: "tray.full")
                    Text(FS.format(state.queue.total)).font(mono(12)).foregroundStyle(Theme.text2)
                    Spacer()
                    Button("Review in Clean Up") { dismiss(); reviewQueue() }.buttonStyle(.sweep(.primary))
                }
            }
        }
        .font(uiFont(12)).padding(22).frame(width: 640, height: 510).sweepControls()
        .background(Theme.bg).tint(accent)
        .onChange(of: stack) { search = "" }
        .task(id: generation) {
            guard group.id == Breakdown.otherID else { return }
            // Browsing a folder meanwhile resets it.
            let token = generation, again = refreshing
            let info = await SystemStorage.inspect()
            guard !Task.isCancelled else { return }
            system = info
            systemLoaded = true
            let result = try? await Breakdown.listing(groupID: group.id, again: again, progress: { update in
                Task { @MainActor in
                    if token == generation && refreshedRoot == nil { interim = update }
                }
            })
            guard !Task.isCancelled else { return }
            refreshedRoot = result
            interim = nil
            refreshing = false
        }
        .task(id: LoadKey(folder: stack.last, waiting: waiting, refreshing: refreshing)) {
            guard !isOther, !waiting, rows == nil else { return }
            let folder = stack.last
            guard let result = try? await Breakdown.listing(groupID: group.id, folder: folder, again: refreshing),
                  !Task.isCancelled else { return }
            if let folder { cache[folder] = result } else { refreshedRoot = result }
            refreshing = false
        }
    }

    @ViewBuilder private var browser: some View {
        if stack.isEmpty && (isOther || ["appData", "documents", "trash"].contains(group.id)) {
            Text(isOther ? "You can browse shared folders here, but only items in your home folder can go in the delete queue." : group.blurb)
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Theme.text2)
        }
        HStack(spacing: 8) {
            if let folder = stack.last {
                Button("Go back", systemImage: "arrow.left") { stack.removeLast() }.buttonStyle(.sweep(.icon, size: .small))
                    .help("Go back").keyboardShortcut("[", modifiers: .command)
                Button(group.name) { stack.removeAll() }.buttonStyle(.sweep(.plain)).foregroundStyle(accent)
                Image(systemName: "chevron.right").foregroundStyle(Theme.text3)
                Text(shortPath(folder.path)).lineLimit(1).truncationMode(.middle).help(folder.path)
            } else {
                Text("Largest first").foregroundStyle(Theme.text2)
            }
            Spacer()
            TextField("Filter by name", text: $search).textFieldStyle(.roundedBorder).frame(width: 158)
        }
        if let rows {
            ProjectSuggestion(entries: rows) {
                dismiss()
                reviewQueue()
            }
            let visible = search.isEmpty ? rows : rows.filter { $0.name.localizedCaseInsensitiveContains(search) }
            let total = rows.reduce(Int64(0)) { $0 + $1.size }
            let partial = listing?.partial ?? state.partialGroups.contains(group.id)
            HStack {
                Text("\(visible.count) of \(rows.count) items").foregroundStyle(Theme.text2)
                Spacer()
                if isOther && refreshedRoot == nil { ProgressView().controlSize(.small) }
                if partial { Text("Limited access").foregroundStyle(Theme.review) }
                if !rows.isEmpty {
                    Text(FS.format(total) + (isOther || partial ? " listed" : "")).font(mono(13, .medium))
                }
            }
            if visible.isEmpty {
                Text(!search.isEmpty ? "No matching items" : partial ? "Some items couldn’t be read. Check Full Disk Access in Settings." : "No items with a known size")
                    .foregroundStyle(Theme.text2).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(visible) { item in
                            row(item, total: total)
                        }
                    }
                }.id(stack.last).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            }
        } else {
            ProgressView(waiting ? "Scanning…" : "Calculating sizes…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct LoadKey: Equatable {
        let folder: URL?
        let waiting: Bool
        let refreshing: Bool
    }

    private func row(_ item: FolderEntry, total: Int64) -> some View {
        let url = URL(fileURLWithPath: item.path)
        let reveal = { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        let covering = state.queue.covering(item.path)
        let queued = covering?.path == item.path
        let eligible = RemovalQueue.eligible(url)
        let managed = ManagedInstall.identify(item.path)
        let hint = queued ? "Remove from delete queue" : covering != nil ? "Included in queued folder · " + (covering?.name ?? "") :
            !eligible ? "Protected or already in Trash" : "Add to delete queue"
        return HStack(spacing: 10) {
            Button {
                if queued { state.queue.remove(item.path) } else { state.enqueue(item) }
            } label: {
                if eligible {
                    Check(on: covering != nil, mixed: covering == nil && state.queue.overlaps(item.path), color: accent)
                        .frame(width: 24, height: 28).contentShape(Rectangle())
                } else {
                    Image(systemName: "lock.fill").foregroundStyle(Theme.text3).frame(width: 24, height: 28)
                }
            }.help(hint).accessibilityLabel(hint + " · " + item.name)
                .disabled(!eligible || state.busy || (covering != nil && !queued))
            Button {
                if item.isDirectory { stack.append(url) } else { reveal() }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                        .font(.system(size: 16)).foregroundStyle(accent).frame(width: 22)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(uiFont(13, .medium)).lineLimit(1).truncationMode(.middle)
                        if stack.isEmpty {
                            Text(shortPath(url.deletingLastPathComponent().path))
                                .font(mono(10)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                        }
                        GeometryReader { g in
                            Capsule().fill(Theme.line).overlay(alignment: .leading) {
                                Capsule().fill(accent).frame(width: max(1, g.size.width * Double(item.size) / Double(max(1, total))))
                            }
                        }.frame(height: 3)
                    }
                    if let managed { LauncherButton(install: managed) }
                    Text(FS.format(item.size)).font(mono(12)).frame(width: 92, alignment: .trailing)
                    Image(systemName: item.isDirectory ? "chevron.right" : "arrow.up.right")
                        .foregroundStyle(Theme.text3).frame(width: 12)
                }.contentShape(Rectangle())
            }.help(item.isDirectory ? "Explore " + item.path : "Show in Finder")
            Button("Show " + item.name + " in Finder", systemImage: "magnifyingglass", action: reveal)
                .buttonStyle(.sweep(.icon, size: .small)).help("Show in Finder")
        }
        .buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 9)
        .contextMenu {
            Button("Show in Finder", action: reveal)
            if let managed {
                Button("Uninstall in \(managed.launcher.name)…") { state.uninstallInLauncher(managed) }
            }
            Button("Compress with 7-Zip…") {
                dismiss()
                state.archiveRequest = url
            }.disabled(state.busy || NeverTouch.shared.isExcluded(item.path))
        }
    }
}
