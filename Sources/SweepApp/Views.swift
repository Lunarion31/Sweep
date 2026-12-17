import SwiftUI
import SweepCore

enum Tool: String, CaseIterable, Identifiable {
    case cleanUp = "Clean Up", smart = "Smart Cleanup", apps = "Uninstall Apps", large = "Large Files", duplicates = "Duplicates", storage = "Storage Map"
    case compress = "Compress", archives = "Archives"
    case history = "Recently Removed", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .cleanUp: "sparkles"
        case .smart: "scan-eye"
        case .apps: "app-window"
        case .large: "file-archive"
        case .duplicates: "copy"
        case .storage: "layout-grid"
        case .compress: "package"
        case .archives: "file-archive"
        case .history: "history"
        case .settings: "settings-2"
        }
    }
}

// MARK: - Helpers

func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

func shortPath(_ path: String) -> String {
    let home = Paths.home.path
    return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
}

func relative(_ date: Date?) -> String {
    guard let d = date else { return "—" }
    return d.formatted(.relative(presentation: .named))
}

struct PathMenu: View {
    @Environment(AppState.self) var state
    let path: String
    var quickCompress = false

    var body: some View {
        let unavailable = state.busy || NeverTouch.shared.isExcluded(path)
        Button("Show in Finder") { reveal(path) }
        if let managed = ManagedInstall.identify(path) {
            Button("Uninstall in \(managed.launcher.name)…") { state.uninstallInLauncher(managed) }
        }
        if quickCompress {
            Divider()
            Button("Compress") { state.archive.compressInPlace(URL(fileURLWithPath: path), state: state) }
                .disabled(unavailable)
        }
        Button(quickCompress ? "Compression options…" : "Compress with 7-Zip…") {
            state.archiveRequest = URL(fileURLWithPath: path)
        }.disabled(unavailable)
        if quickCompress { Divider() }
        Button("Never Touch This") { state.neverTouch(path) }
    }
}

struct PageActions<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack { Spacer(); content }
    }
}

struct Working: View {
    let status: String
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(status).font(mono(11.5)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
    }
}

struct EmptyCard: View {
    let symbol: String
    var title: String? = nil
    var button: String? = nil
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol).font(uiFont(28)).foregroundStyle(Theme.text2)
            if let title { Text(title).font(uiFont(14, .medium)) }
            if let button { Button(button, systemImage: "magnifyingglass", action: action) }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .card()
    }
}

struct PillStat: View {
    let value: String
    var body: some View {
        Text(value).font(uiFont(14, .semibold)).monospacedDigit()
            .contentTransition(.numericText()).animation(.snappy, value: value)
    }
}

// MARK: - Main window

struct MainView: View {
    @Environment(AppState.self) var state
    @State private var tool: Tool?
    @AppStorage("announcedDesktop") private var announcedDesktop = false

    /// Tells each user once that Sweep also runs on Windows and Linux.
    private func announceDesktop() async {
        guard !announcedDesktop else { return }
        try? await Task.sleep(for: .seconds(1.5))
        guard state.banner == nil else { return }
        announcedDesktop = true
        withAnimation(.snappy) {
            state.banner = Banner(message: "Sweep is now available for Windows and Linux", entries: [],
                                  link: ("Download", URL(string: "https://github.com/Lunarion31/Sweep/releases/latest")!))
        }
    }
    @ObservedObject private var updates = UpdateController.shared
    init(initialTool: Tool = .cleanUp) { _tool = State(initialValue: initialTool) }

    var body: some View {
        HStack(spacing:0) {
            Sidebar(tool:$tool).frame(width:208)
                .shadow(color: .black.opacity(0.40), radius: 1.5, y: 0.5)
                .background { VitrumSidebarPane(radius: 22) }
                .padding(.horizontal,9).padding(.bottom,9)
                .background {
                    // Same tint as the page, so the pane floats on one surface instead of a lighter strip.
                    PageBackdrop().ignoresSafeArea()
                }
            VStack(spacing:0) {
                HStack(spacing:14) {
                    Text((tool ?? .cleanUp).rawValue).font(uiFont(26,.semibold)).tracking(-0.8)
                    Spacer()
                    if tool == .cleanUp {
                        if let date = state.lastScan, !state.scanning {
                            Text("Last scan " + date.formatted(date:.omitted,time:.shortened))
                                .font(uiFont(12)).foregroundStyle(Theme.text2)
                        }
                    }
                }.padding(.horizontal,28).padding(.top,10).padding(.bottom,18)
                switch tool ?? .cleanUp {
                case .cleanUp: CleanUpView()
                case .smart: SmartCleanupView()
                case .apps: UninstallerView()
                case .large: LargeFilesView()
                case .duplicates: DuplicatesView()
                case .storage: StorageView { tool = .cleanUp }
                case .compress: CompressView(job: state.archive)
                case .archives: ArchivesView { tool = .compress }
                case .history: HistoryView()
                case .settings: SettingsView()
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            .background { PageBackdrop().ignoresSafeArea() }
            .overlay(alignment:.top) { Toast().padding(.top,8) }
            .task { await announceDesktop() }
        }
        .tint(Theme.accent)
        .sweepControls()
        .navigationTitle("")
        .sheet(item: $updates.offer) { UpdateSheet(release: $0) }
        .onChange(of: state.archiveRequest) { _, source in
            if let source {
                state.archive.select(source)
                state.archiveRequest = nil
                tool = .compress
            }
        }
        .onChange(of: state.route, initial: true) { _, route in
            switch route {
            case .smart(let urls)?:
                tool = .smart
                state.smart.scan(urls)
            case .uninstall(let path)?:
                tool = .apps
                if let path {
                    if state.uninstaller.loaded { state.uninstaller.open(path) } else { state.uninstaller.load(select: path) }
                }
            case nil: return
            }
            state.route = nil
        }
        .onChange(of: state.showSettings, initial: true) { _, requested in
            if requested {
                tool = .settings
                state.showSettings = false
            }
        }

    }
}

/// Top toast after an action: Put Back, or hold to delete for good.
struct Toast: View {
    @Environment(AppState.self) var state
    var body: some View {
        if let b = state.banner {
            HStack(spacing: 12) {
                Circle().fill(b.isError ? Theme.review : Theme.safe).frame(width: 7, height: 7)
                    .shadow(color: b.isError ? Theme.review : Theme.safe, radius: 4)
                Text(b.message).font(uiFont(12.5, .medium)).lineLimit(2)
                let trashed = b.entries.filter { $0.trashPath != nil }
                if let link = b.link {
                    Button(link.title, systemImage: "arrow.up.right") {
                        NSWorkspace.shared.open(link.url)
                        state.banner = nil
                    }
                }
                if let date = state.confirmed("Toast") {
                    HoldButton(title: "Deleted", permanent: true, width: 170, disabled: true, completed: date) {}
                } else if !trashed.isEmpty {
                    Button("Put Back", systemImage: "arrow.uturn.backward") { state.putBack(trashed) }
                    HoldButton(title: "Hold to delete forever", permanent: true, width: 170, disabled: state.busy) { state.purge(trashed, fromToast: true) }
                }
                Button("Close", systemImage: "xmark") { state.banner = nil }.buttonStyle(.sweep(.icon, size: .small))
            }
            .padding(.leading, 16).padding(.trailing, 12).padding(.vertical, 8)
            .glassCapsule()
            .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
            .transition(.move(edge: .top).combined(with: .opacity))
            .id(b.id)
        }
    }
}

// MARK: - Hero: the particle bar

struct StorageBreakdown: View {
    let reviewQueue: () -> Void
    @State private var selectedGroup: UsageGroup?
    @Environment(AppState.self) var state
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    private var legend: [UsageGroup] {
        Breakdown.groups + (state.breakdownDone ? [Breakdown.other] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                let measured = state.slices.values.reduce(0, +)
                Counter(bytes: state.measuring ? min(measured, state.disk.used) : state.disk.used, size: 25, fullSizeUnit: true)
                Text("of \(FS.format(state.disk.total)) \(state.measuring ? "measured" : "used")").font(uiFont(13)).foregroundStyle(Theme.text2)
                Spacer()
                Button(state.measuring ? "Measuring" : "Rescan", systemImage: "arrow.clockwise") {
                    state.measureBreakdown()
                    state.scan()
                }
                .disabled(state.measuring || state.scanning || state.busy)
            }

            HStack(spacing: 7) {
                if state.measuring {
                    Text("Calculating").font(uiFont(12, .medium))
                    Text(shortPath(state.measuringPath)).font(mono(11)).foregroundStyle(Theme.text3)
                        .lineLimit(1).truncationMode(.middle)
                } else if let group = legend.first(where: { $0.id == state.hovered }) {
                    Image(systemName: group.symbol).foregroundStyle(Theme.color(group.id))
                    Text(group.name).font(uiFont(12, .medium))
                    let amount = state.bytes(for: group.id)
                    let partial = state.partialGroups.contains(group.id)
                    Text(partial && amount == 0 ? "—" : (partial ? "≥ " : "") + FS.format(amount))
                        .font(mono(11)).foregroundStyle(Theme.text2)
                    ViewThatFits(in: .horizontal) {
                        Text(group.blurb).fixedSize()
                        Text("Click to explore").fixedSize()
                        Color.clear.frame(width: 0)
                    }.font(uiFont(12)).foregroundStyle(Theme.text3)
                }
            }.frame(height: 16).padding(.top, -10)

            GeometryReader { proxy in
                let bar = ParticleBar(segments: state.segments, capacity: state.disk.total,
                                      highlighted: state.hovered, scanning: state.measuring, field: state.field)
                ZStack { bar }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            let id = bar.category(at: point.x, width: proxy.size.width)
                            if state.hovered != id { state.hovered = id }
                        case .ended: state.hovered = nil
                        }
                    }
                    .onTapGesture { point in
                        let id = bar.category(at: point.x, width: proxy.size.width)
                        state.hovered = nil
                        selectedGroup = legend.first { $0.id == id }
                    }
            }.frame(height: 102)

            LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                ForEach(legend) { g in
                    let done = g.id == Breakdown.otherID || state.slicesDone.contains(g.id)
                    Button {
                        state.hovered = nil
                        selectedGroup = g
                    } label: {
                        HStack(spacing: 5) {
                            Group {
                                if ["appData", "ios", "messages"].contains(g.id) {
                                    Image(systemName: g.symbol).font(.system(size: 12))
                                } else {
                                    Lucide(Lucide.forGroup(g.id), size: 14)
                                }
                            }.foregroundStyle(Theme.color(g.id)).frame(width: 15)
                            Text(g.name).font(uiFont(12.5)).lineLimit(1).minimumScaleFactor(0.8)
                            Spacer(minLength: 0)
                            let amount = state.bytes(for: g.id)
                            let partial = state.partialGroups.contains(g.id)
                            Text(partial && amount == 0 ? "—" : (partial ? "≥ " : "") + FS.format(amount)).font(mono(11.5))
                                .foregroundStyle(done ? Theme.text2 : Theme.text3).fixedSize()
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                                .foregroundStyle(state.hovered == g.id ? Theme.color(g.id) : Theme.text3)
                        }
                        .padding(.horizontal, 5).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 7).fill(state.hovered == g.id ? Color.white.opacity(0.06) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(g.blurb)
                    .onHover { inside in
                        if inside { state.hovered = g.id } else if state.hovered == g.id { state.hovered = nil }
                    }
                }
            }
            .padding(.horizontal, -5)
            Text(state.partialGroups.isEmpty
                 ? "Storage estimates may differ from those in System Settings."
                 : "Some files couldn’t be read. A ≥ means the folder uses at least that much space. A dash means its size is unknown.")
                .font(uiFont(11)).foregroundStyle(Theme.text2)

        }
        .card(padding: 20)
        .sheet(item: $selectedGroup) { group in
            CategoryBrowser(group: group, reviewQueue: reviewQueue)
        }
    }

}

// MARK: - Clean Up

struct CleanUpView: View {
    @Environment(AppState.self) var state

    var body: some View {
        let visible = state.categories.filter { $0.total > 0 }
        let blocked = state.categories.filter { $0.noAccess }
        let safe = visible.filter { $0.safety == .safe }
        let review = visible.filter { $0.safety == .review }
        VStack(spacing: 0) {
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        StorageBreakdown {
                            withAnimation(.snappy) { reader.scrollTo("deleteQueue", anchor: .top) }
                        }
                        if !state.queue.items.isEmpty { QueuedItems().id("deleteQueue") }
                        if state.scanning {
                            Working(status: state.scanStatus)
                        } else if state.lastScan != nil {
                            if visible.isEmpty && blocked.isEmpty && state.queue.items.isEmpty {
                                EmptyCard(symbol: "checkmark.seal", title: "No cleanup items found")
                            }
                            if !safe.isEmpty {
                                CleanupGroup(categories:safe,review:false)
                            }
                            if !review.isEmpty {
                                CleanupGroup(categories:review,review:true)
                            }
                            if !blocked.isEmpty {
                                HStack(spacing:12) {
                                    Image(systemName:"lock.fill").foregroundStyle(Theme.text2)
                                        .frame(width:32,height:32).background(Theme.line,in:Circle())
                                    VStack(alignment:.leading,spacing:3) {
                                        Text("Limited scan").font(uiFont(13,.medium))
                                        Text("Full Disk Access is needed to finish scanning " + blocked.map { $0.name }.joined(separator:", ") + ".")
                                            .font(uiFont(12)).foregroundStyle(Theme.text2)
                                    }
                                    Spacer()
                                }.padding(.horizontal,16).padding(.vertical,12)
                                .background(RoundedRectangle(cornerRadius:14).strokeBorder(Theme.line))
                            }
                        }
                    }
                    .padding(.horizontal,28).padding(.bottom,28)
                    .frame(maxWidth:1080).frame(maxWidth:.infinity)
                }
            }
            .safeAreaInset(edge:.bottom, spacing:0) {
                VStack(spacing: 0) {
                    if !state.scanning {
                        ProjectSuggestion(entries: state.oldProjectFolders).padding(.horizontal, 22)
                        if !state.queue.items.isEmpty || !visible.isEmpty || state.confirmed("Clean Up") != nil {
                            SelectionSummary()
                        }
                    }
                }
            }
        }
        .onAppear {
            if state.slices.isEmpty && !state.measuring { state.measureBreakdown() }
            if state.lastScan == nil && !state.scanning { state.scan() }
        }
        .onDisappear { state.hovered = nil }
    }
}

struct CleanRow: View {
    @Environment(AppState.self) var state
    let category: CleanCategory
    @State private var expanded = false


    private var color: Color { category.safety == .safe ? Theme.accent : Theme.review }
    private var paths: [String] { category.items.map(\.path).filter { !state.queue.overlaps($0) } }
    private var count: Int { paths.filter { state.selected.contains($0) }.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Button {
                    if count == paths.count { state.selected.subtract(paths) } else { state.selected.formUnion(paths) }
                } label: {
                    Check(on: !paths.isEmpty && count == paths.count, mixed: count > 0 && count < paths.count, color: color)
                }
                .buttonStyle(.plain).disabled(paths.isEmpty)
                .accessibilityLabel("Select " + category.name)
                .accessibilityValue("\(count) of \(paths.count) selected")

                Image(systemName:categoryIcon).font(.system(size:17,weight:.medium))
                    .foregroundStyle(color).frame(width:36,height:36)
                    .background(color.opacity(0.12),in:RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:3) {
                    Text(category.name).font(uiFont(13.5,.semibold))
                    Text(category.why).font(uiFont(11.5)).foregroundStyle(Theme.text2).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength: 12)
                Text(FS.format(category.total)).font(mono(13, .semibold))
                Image(systemName: "chevron.right").font(uiFont(10, .semibold)).foregroundStyle(Theme.text3)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.snappy(duration: 0.25)) { expanded.toggle() } }

            if expanded {
                Rectangle().fill(Theme.line).frame(height: 1)
                VStack(spacing: 0) {
                    ForEach(category.items.prefix(300)) { item in
                        let on = state.selected.contains(item.path)
                        HStack(spacing: 10) {
                            Button {
                                if on { state.selected.remove(item.path) } else { state.selected.insert(item.path) }
                            } label: { Check(on: on, color: color) }.buttonStyle(.plain)
                                .disabled(state.queue.overlaps(item.path))
                            if state.queue.overlaps(item.path) {
                                Text(state.queue.covering(item.path) == nil ? "Partly queued" : "In queue").foregroundStyle(Theme.text2).font(uiFont(11))
                            }
                            Text(item.name).font(uiFont(12)).lineLimit(1)
                            Text(shortPath((item.path as NSString).deletingLastPathComponent)).font(mono(10.5)).foregroundStyle(Theme.text3)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(FS.format(item.size)).font(mono(11.5)).foregroundStyle(Theme.text2)
                        }
                        .padding(.vertical, 5).padding(.leading, 44).padding(.trailing, 44)
                        .contentShape(Rectangle())
                        .contextMenu { PathMenu(path: item.path) }
                    }
                    if category.items.count > 300 {
                        Text("+ \(category.items.count - 300) more").font(mono(10.5)).foregroundStyle(Theme.text3).padding(6)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .background(RoundedRectangle(cornerRadius:12).fill(hovering ? Color.white.opacity(0.035) : .clear))
        .onHover { inside in
            hovering = inside
            let group = Breakdown.groupID(forCleanCategory: category.id)
            if inside { state.hovered = group }
            else if state.hovered == group { state.hovered = nil }
        }
    }
    @State private var hovering = false
}

// MARK: - Storage Map

struct StorageView: View {
    var onQueued: () -> Void = {}
    @Environment(AppState.self) var state
    @State private var stack: [URL] = [Paths.home]
    @State private var displayedLocation = Paths.home
    @State private var entries: [FolderEntry] = []
    @State private var cache: [String: [FolderEntry]] = [:]
    @State private var pendingTrash: FolderEntry?

    @State private var refresh = UUID()
    @State private var loading = true
    private struct Request: Hashable { let url: URL; let refresh: UUID }
    private var current: URL { stack.last! }

    var body: some View {
        let mapped = entries.reduce(Int64(0)) { $0 + max(0, $1.size) }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Button("Enclosing folder", systemImage: "arrow.left") { if stack.count > 1 { stack.removeLast() } }
                    .buttonStyle(.sweep(.icon)).disabled(stack.count == 1).help("Enclosing folder")
                ScrollViewReader { reader in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:8) {
                        ForEach(Array(stack.enumerated()),id: \.offset) { i,url in
                            if i > 0 { Image(systemName:"chevron.right").font(.caption2).foregroundStyle(Theme.text3) }
                            Button(i == 0 ? "Home" : url.lastPathComponent) { stack = Array(stack.prefix(i+1)) }
                                .buttonStyle(.sweep(.plain)).font(uiFont(13,.medium)).foregroundStyle(i == stack.count-1 ? .white : Theme.text2)
                                .id(i)
                        }
                    }
                }.onChange(of:stack) { withAnimation(.snappy) { reader.scrollTo(stack.count-1,anchor:.trailing) } }
                }
                if loading { ProgressView().controlSize(.small) }
                if displayedLocation == current {
                    Counter(bytes: mapped, size: 19).fixedSize()
                    if stack.count == 1 {
                        Text("in Home").font(uiFont(13)).foregroundStyle(Theme.text2)
                    }
                }
                Button("Rescan", systemImage: "arrow.clockwise") { cache.removeAll(); refresh = UUID() }
                    .disabled(loading || state.busy)
            }
            if stack.count == 1 && !loading && displayedLocation == current {
                MapCoverage(mapped: mapped, reviewQueue: onQueued)
            }
            MapArchiveStatus(job: state.archive)
            ProjectSuggestion(entries: displayedLocation == current ? entries : [], onQueued: onQueued)
            if entries.isEmpty && loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty {
                EmptyCard(symbol:"folder",title:"No items with a known size")
            } else {
                Atlas(location: displayedLocation, entries: entries, open: { stack.append(URL(fileURLWithPath:$0.path)) }, pending: $pendingTrash)
                    .allowsHitTesting(displayedLocation == current)
                    .accessibilityHidden(displayedLocation != current)
            }
        }
        .padding(.horizontal,28).padding(.bottom,24)
        .task(id: Request(url: current, refresh: refresh)) { await load(current, revision: refresh) }
        .onChange(of: state.busy) { _, busy in if !busy { cache.removeAll(); refresh = UUID() } }
        .confirmationDialog("Move \(pendingTrash?.name ?? "") (\(FS.format(pendingTrash?.size ?? 0))) to the Trash?",
                            isPresented: Binding(get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } })) {
            Button("Move to Trash") {
                if let e = pendingTrash {
                    state.trash([(e.path, e.size)], source: "Storage Map")

                }
            }
        }
    }

    @MainActor private func load(_ url: URL, revision: UUID) async {
        if let cached = cache[url.path] {
            displayedLocation = url
            entries = cached
            loading = false
            return
        }
        loading = true
        // Keep the previous layout until the new folder has a drawable snapshot.
        var latest: [FolderEntry] = []
        for await snapshot in Storage.snapshots(url) {
            guard !Task.isCancelled, current == url, refresh == revision else { return }
            latest = snapshot
            if !entries.isEmpty && !snapshot.contains(where: { $0.size > 0 }) { continue }
            displayedLocation = url
            entries = snapshot
        }
        guard !Task.isCancelled, current == url, refresh == revision else { return }
        displayedLocation = url
        entries = latest
        cache[url.path] = latest
        loading = false
    }
}

// MARK: - Recently Removed (timeline)

struct Batch: Identifiable {
    let entries: [HistoryEntry]
    var id: UUID { entries[0].id }
    var date: Date { entries[0].date }
    var source: String { entries[0].source }
    var total: Int64 { entries.reduce(0) { $0 + $1.size } }
}

func batches(_ history: [HistoryEntry]) -> [Batch] {
    var out: [[HistoryEntry]] = []
    for e in history {
        if let last = out.last?.last, last.source == e.source, abs(last.date.timeIntervalSince(e.date)) < 3 {
            out[out.count - 1].append(e)
        } else {
            out.append([e])
        }
    }
    return out.map(Batch.init)
}

struct HistoryView: View {
    @Environment(AppState.self) var state

    var body: some View {
        let trashed = state.trashedBySweep
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !trashed.isEmpty || state.confirmed("History") != nil {
                    HStack(spacing: 16) {
                        Image(systemName: "trash.fill").font(uiFont(18)).foregroundStyle(Theme.color("trash"))
                            .frame(width: 40, height: 40).background(Theme.color("trash").opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment:.leading,spacing:3) {
                            Counter(bytes: trashed.reduce(0) { $0 + $1.size }, size: 22)
                            Text("\(trashed.count) in Trash  ·  \(batches(trashed).count) sessions").font(uiFont(12)).foregroundStyle(Theme.text2)
                        }
                        Spacer()
                        HoldButton(title: "Hold to delete forever", permanent: true, width: 280, disabled: state.busy || trashed.isEmpty, completed: state.confirmed("History")) {
                            state.purge(trashed)
                        }
                    }
                    .card()
                }
                if state.history.isEmpty {
                    ScanStart(kind: .history, title:"No recent removals",detail:"You can restore items here while they’re still in the Trash.").frame(minHeight:420)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        let list = batches(state.history)
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, b in
                            if i == 0 || !Calendar.current.isDate(b.date,inSameDayAs:list[i-1].date) {
                                SectionLabel(title: Calendar.current.isDateInToday(b.date) ? "Today" : b.date.formatted(date:.abbreviated,time:.omitted)).padding(.bottom,14)
                            }
                            TimelineRow(batch: b, isLast: i == list.count - 1)
                        }
                    }
                    .padding(.top, 6)
                }
            }
            .padding(.horizontal,28).padding(.bottom,24)
            .frame(maxWidth: 980).frame(maxWidth: .infinity)
        }
        .onAppear { state.history = History.load() }
    }
}

struct TimelineRow: View {
    @Environment(AppState.self) var state
    let batch: Batch
    let isLast: Bool
    @State private var expanded = false

    var body: some View {
        let color = Theme.color(forSource: batch.source)
        HStack(alignment: .top, spacing: 14) {
            VStack(spacing: 0) {
                Image(systemName:batch.source == "Duplicates" ? "square.on.square" : batch.source == "Large Files" ? "doc.zipper" : batch.source == "Storage Map" ? "square.grid.2x2" : "sparkles")
                    .font(.system(size:14)).frame(width:32,height:32).foregroundStyle(color)
                    .background(color.opacity(0.14),in:RoundedRectangle(cornerRadius:10))
                if !isLast { Rectangle().fill(Theme.line).frame(width: 1).padding(.top, 4) }
            }
            .frame(width: 32)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(FS.format(batch.total)).font(uiFont(13.5, .semibold))
                    Tag(text: batch.source, color: color)
                    Text(batch.date.formatted(date:.omitted,time:.shortened)).font(mono(11)).foregroundStyle(Theme.text2)
                    Spacer()
                    if batch.entries.count > 1 {
                    Button("Restore session", systemImage: "arrow.uturn.backward") {
                        state.putBack(batch.entries.filter { $0.trashPath != nil })
                    }
                    .disabled(state.busy || batch.entries.allSatisfy { $0.trashPath == nil })
                    }
                }
                VStack(spacing: 0) {
                    ForEach(expanded ? batch.entries : Array(batch.entries.prefix(4))) { e in
                        HStack(spacing: 10) {
                            Image(nsImage:fileIcon(e.trashPath ?? e.originalPath)).resizable().frame(width:22,height:22)
                            Text(e.name).font(uiFont(12)).lineLimit(1).help(e.originalPath)
                            Text(shortPath((e.originalPath as NSString).deletingLastPathComponent)).font(mono(10.5)).foregroundStyle(Theme.text3)
                                .lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(FS.format(e.size)).font(mono(11)).foregroundStyle(Theme.text2)
                            Button("Restore", systemImage: "arrow.uturn.backward") { state.putBack([e]) }
                                .buttonStyle(.sweep(size: .small)).help("Put back").disabled(e.trashPath == nil || state.busy)
                        }
                        .padding(.vertical, 5)
                    }
                    if batch.entries.count > 4 {
                        Button(expanded ? "Show less" : "+ \(batch.entries.count - 4) more") { withAnimation(.snappy) { expanded.toggle() } }
                            .buttonStyle(.sweep(.plain)).font(mono(10.5)).foregroundStyle(Theme.text2)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Theme.line))
            }
            .padding(.bottom, 22)
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @Environment(AppState.self) var state
    @State private var fda = Permissions.hasFullDiskAccess
    @AppStorage("suggestProjectCleanup") private var suggestProjects = true
    @AppStorage(MenuLabel.freeSpaceKey) private var menuBarFreeSpace = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                UpdateSettings()
                AppearanceSettings()

                SettingHeader(icon: "menubar.rectangle", title: "Free space in the menu bar",
                              detail: "Show how much space is free next to the Sweep icon") {
                    Toggle("Free space in the menu bar", isOn: $menuBarFreeSpace).labelsHidden().toggleStyle(.switch)
                }
                .settingsCard()

                SmartSettings()

                SettingHeader(icon: "folder.badge.gearshape", title: "Old project folders",
                              detail: "Suggest build and dependency folders from projects you haven't touched in a while.") {
                    Toggle("Old project folders", isOn: $suggestProjects).labelsHidden().toggleStyle(.switch)
                }
                .settingsCard()

                SettingHeader(icon: "lock.shield", title: "Full Disk Access",
                              detail: "Lets Sweep measure protected folders such as iPhone backups and Mail.",
                              tag: fda ? ("Granted", Theme.safe) : ("Not granted", Theme.review)) {
                    if !fda {
                        Button("Open Settings", systemImage: "lock") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                    }
                    Button("Check again") { fda = Permissions.hasFullDiskAccess }
                }
                .settingsCard()

                VStack(alignment: .leading, spacing: 12) {
                    SettingHeader(icon: "hand.raised", title: "Never Touch",
                                  detail: "Sweep never lists, measures or removes anything in these places.") {
                        Button("Add…", systemImage: "plus") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = true
                            panel.allowsMultipleSelection = true
                            if panel.runModal() == .OK { panel.urls.forEach { state.neverTouch($0.standardizedFileURL.path) } }
                        }
                    }
                    if !state.neverTouch.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(state.neverTouch.enumerated()), id: \.element) { i, p in
                                if i > 0 { Divider() }
                                HStack {
                                    Image(systemName: "folder").foregroundStyle(Theme.text2)
                                    Text(shortPath(p)).font(mono(11.5)).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Button("Remove") { state.allowAgain(p) }.buttonStyle(.sweep(.plain, size: .small)).foregroundStyle(Theme.text2)
                                }
                                .padding(.horizontal, 12).padding(.vertical, 7)
                            }
                        }
                        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.leading, SettingHeader<EmptyView>.indent)
                    }
                }
                .settingsCard()

                VStack(alignment: .leading, spacing: 12) {
                    SettingHeader(icon: "terminal", title: "Command line",
                                  detail: "Run this once to use sweep from Terminal.") { EmptyView() }
                    Text("ln -s /Applications/Sweep.app/Contents/Resources/sweep /usr/local/bin/sweep")
                        .font(mono(11)).foregroundStyle(Theme.text2).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                        .padding(.leading, SettingHeader<EmptyView>.indent)
                }
                .settingsCard()
            }
            .padding(.horizontal,28).padding(.bottom,24)
            .frame(maxWidth: 980).frame(maxWidth: .infinity)
        }
    }
}

/// The header every Settings card shares: icon tile, title, one line of detail, controls on the right.
struct SettingHeader<Trailing: View>: View {
    static var indent: CGFloat { 46 }
    let icon: String
    let title: String
    var detail: String? = nil
    var tag: (String, Color)? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: icon).font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.accent).frame(width: 32, height: 32)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(uiFont(14, .semibold))
                    if let tag { Tag(text: tag.0, color: tag.1) }
                }
                if let detail {
                    Text(detail).font(uiFont(12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

extension View {
    /// A full-width Settings card.
    func settingsCard() -> some View { frame(maxWidth: .infinity, alignment: .leading).card() }
}

// MARK: - Menu bar panel

struct MenuPanel: View {
    @Environment(AppState.self) var state
    @Environment(\.openWindow) private var openWindow
    @State private var showMemory = false

    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading, spacing:7) {
                HStack(spacing:7) {
                    SweepMark().fill(.white).frame(width:18,height:18)
                    Text("Sweep").font(uiFont(18,.semibold)).tracking(-0.5)
                }
                Spacer()
                Text(state.disk.name).font(uiFont(12,.medium)).lineLimit(1)
                Counter(bytes:state.disk.free,size:28)
                Text("free of " + FS.format(state.disk.total)).font(uiFont(12)).foregroundStyle(.white.opacity(0.78))
                Spacer()
                HStack(spacing: 6) {
                    Button("Smart Cleanup", systemImage: "sparkles") {
                        NSApp.activate(ignoringOtherApps:true); openWindow(id:"main")
                        state.route = .smart([])
                    }.help("Smart Cleanup")
                    Button("Uninstall an app", systemImage: "app.badge") {
                        NSApp.activate(ignoringOtherApps:true); openWindow(id:"main")
                        state.route = .uninstall(nil)
                    }.help("Uninstall an app")
                }.buttonStyle(.sweep(.icon))
                Button {
                    NSApp.activate(ignoringOtherApps:true)
                    openWindow(id:"main")
                } label: {
                    HStack {
                        Text("Open Sweep")
                        Spacer()
                        Text("⌥⌘S").font(mono(10)).opacity(0.65)
                    }
                }.buttonStyle(.sweep(.primary, fill: true)).keyboardShortcut("s",modifiers:[.command,.option])
            }
            .padding(15).frame(width:188)
            .glaze(19,pane:true)
            .sweepControls()
            .padding(7)
            .background(GlazeBackdrop())
            Group {
                if showMemory {
                    MemoryPage { showMemory = false }.transition(.opacity)
                } else {
                    stats.transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: showMemory)
            .padding(.horizontal,16).padding(.vertical,17)
            .frame(width:229).background(Color(hex:0x09090B))
        }
        .frame(height:252)
        .clipShape(RoundedRectangle(cornerRadius:25,style:.continuous))
        .preferredColorScheme(.dark)
        .onDisappear { state.liveStats(false) }
        .onAppear {
            state.refreshStats()
            state.liveStats(true)
            if state.slices.isEmpty && !state.measuring { state.measureBreakdown() }
            if state.lastScan == nil && !state.scanning { state.scan() }
        }
        .onDisappear { showMemory = false }
    }

    private var stats: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("Disk usage").font(uiFont(13,.medium))
                Spacer()
                Text((Double(state.disk.used)/Double(max(1,state.disk.total))).formatted(.percent.precision(.fractionLength(0))))
                    .font(mono(12,.medium)).foregroundStyle(Theme.ember)
            }
            ParticleBar(segments:state.segments,capacity:state.disk.total,scanning:state.measuring,cell:2.5,gap:0.7)
                .frame(height:35).padding(.horizontal,-4)
            stat("Used",FS.format(state.disk.used))
            stat("Ready to free",state.scanning ? "Scanning…" : state.lastScan == nil ? "—" : FS.format(state.safeTotal),color:Theme.ember)
            Divider()
            Button { showMemory = true } label: {
                stat("Memory","\(FS.format(Int64(state.memory.used))) / \(FS.format(Int64(state.memory.total)))",chevron:true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("See which apps use the most memory")
            stat("CPU",state.cpu.formatted(.percent.precision(.fractionLength(0))))
            Spacer(minLength:0)
            HStack {
                Spacer()
                Button("Quit Sweep", systemImage: "power") { NSApp.terminate(nil) }
            }
        }
    }

    private func stat(_ label:String,_ value:String,color:Color = .white,chevron:Bool = false) -> some View {
        HStack {
            Text(label).font(uiFont(11.5)).foregroundStyle(Theme.text2)
            Spacer(minLength:5)
            Text(value).font(mono(11,.medium)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.78)
            if chevron {
                Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold)).foregroundStyle(Theme.text3)
            }
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @Environment(AppState.self) var state
    @Binding var tool: Tool?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var hoverTool: Tool?

    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:7) {
                SweepMark().fill(.primary).frame(width:23,height:23).accessibilityHidden(true)
                Text("Sweep").font(uiFont(21,.semibold)).tracking(-0.8)
            }.padding(.leading,10).padding(.top,14).padding(.bottom,26)
            Text("TOOLS").font(uiFont(10,.semibold)).tracking(1.4).foregroundStyle(Theme.text3).padding(.leading,12).padding(.bottom,4)
            row(.cleanUp,badge:nil)
            row(.smart,badge:nil)
            row(.apps,badge:nil)
            row(.large,badge:state.largeScanned ? String(state.largeFiles.count) : nil)
            row(.duplicates,badge:state.dupScanned ? String(state.dupGroups.count) : nil)
            row(.storage,badge:nil)
            row(.compress,badge:nil)
            row(.archives,badge:state.archives.records.isEmpty ? nil : String(state.archives.records.count))
            Divider().padding(.vertical,10)
            row(.history,badge:nil)
            Spacer()
            DiskSummary { tool = .storage }.padding(.bottom,6)
            row(.settings,badge:nil)
        }
        .backgroundPreferenceValue(SidebarFrames.self) { anchors in
            GeometryReader { proxy in
                let frames = anchors.mapValues { proxy[$0] }
                let selection = tool ?? .cleanUp
                if let frame = frames[selection] {
                    SidebarLens(center: frame.midY, frames: frames, selected: selection)
                        .animation(reducedMotion ? nil : .spring(response: 0.42, dampingFraction: 0.83),
                                   value: selection)
                }
            }
        }
        .padding(.horizontal,10).padding(.bottom,10)
    }

    private func row(_ t: Tool, badge: String?) -> some View {
        let selected = (tool ?? .cleanUp) == t
        return HStack(spacing: 10) {
            Color.clear.frame(width: 15, height: 15)
            Text(t.rawValue).font(uiFont(13, selected ? .semibold : .regular))
                .foregroundStyle(selected ? .white : Color.white.opacity(0.94))
                .lineLimit(1).fixedSize()
            Spacer()
            if let badge {
                Text(badge).font(mono(10, .medium))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .foregroundStyle(selected ? Color.white : Color.white.opacity(0.73))
                    .background(Capsule().fill(selected ? Color.white.opacity(0.2) : Color.white.opacity(0.07)))
                    .contentTransition(.numericText())
                    .lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 12).frame(height:39)
        .anchorPreference(key: SidebarFrames.self, value: .bounds) { [t: $0] }
        .background {
            if !selected && hoverTool == t {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05))
            }
        }
        .contentShape(Rectangle())
        .onHover { hoverTool = $0 ? t : (hoverTool == t ? nil : hoverTool) }
        .onTapGesture { tool = t }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { tool = t }
    }
}
