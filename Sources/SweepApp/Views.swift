import SwiftUI
import SweepCore

enum Tool: String, CaseIterable, Identifiable {
    case cleanUp = "Clean Up", large = "Large Files", duplicates = "Duplicates", storage = "Storage Map"
    case compress = "Compress", archives = "Archives"
    case history = "Recently Removed", settings = "Settings"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .cleanUp: "sparkles"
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
    @EnvironmentObject var state: AppState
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
            if let button { GhostButton(title: button, symbol: "magnifyingglass", action: action) }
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
    @EnvironmentObject var state: AppState
    @State private var tool: Tool?
    @ObservedObject private var updates = UpdateController.shared
    init(initialTool: Tool = .cleanUp) { _tool = State(initialValue: initialTool) }

    var body: some View {
        HStack(spacing:0) {
            Sidebar(tool:$tool).frame(width:208)
                .shadow(color: .black.opacity(0.40), radius: 1.5, y: 0.5)
                .background {
                    Color.clear.glaze(22, pane: true)
                }
                .padding(.horizontal,9).padding(.bottom,9)
                .background {
                    ClearSidebarBackdrop().ignoresSafeArea()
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
                case .large: LargeFilesView()
                case .duplicates: DuplicatesView()
                case .storage: StorageView { tool = .cleanUp }
                case .compress: CompressView(job: state.archive)
                case .archives: ArchivesView { tool = .compress }
                case .history: HistoryView()
                case .settings: SettingsView()
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
            .background {
                if tool == .storage {
                    MapBackdrop().ignoresSafeArea()
                } else {
                    Theme.bg.ignoresSafeArea()
                }
            }
            .overlay(alignment:.top) { Toast().padding(.top,8) }
        }
        .tint(Theme.accent)
        .navigationTitle("")
        .sheet(item: $updates.offer) { UpdateSheet(release: $0) }
        .onChange(of: state.archiveRequest) { _, source in
            if let source {
                state.archive.select(source)
                state.archiveRequest = nil
                tool = .compress
            }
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
    @EnvironmentObject var state: AppState
    var body: some View {
        if let b = state.banner {
            HStack(spacing: 12) {
                Circle().fill(b.isError ? Theme.review : Theme.safe).frame(width: 7, height: 7)
                    .shadow(color: b.isError ? Theme.review : Theme.safe, radius: 4)
                Text(b.message).font(uiFont(12.5, .medium)).lineLimit(2)
                let trashed = b.entries.filter { $0.trashPath != nil }
                if let date = state.confirmed("Toast") {
                    HoldButton(title: "Deleted", permanent: true, width: 170, disabled: true, completed: date) {}
                } else if !trashed.isEmpty {
                    GhostButton(title: "Put Back", symbol: "arrow.uturn.backward") { state.putBack(trashed) }
                    HoldButton(title: "Hold to delete forever", permanent: true, width: 170, disabled: state.busy) { state.purge(trashed, fromToast: true) }
                }
                Button { state.banner = nil } label: {
                    Image(systemName: "xmark").font(uiFont(10, .bold)).foregroundStyle(Theme.text3)
                }.buttonStyle(.plain)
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
    @EnvironmentObject var state: AppState
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)

    private var legend: [UsageGroup] {
        Breakdown.groups + (state.breakdownDone ? [Breakdown.other] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Counter(bytes: state.disk.used, size: 30)
                Text("of \(FS.format(state.disk.total)) used").font(uiFont(13)).foregroundStyle(Theme.text2)
                Spacer()
                GhostButton(title: state.measuring ? "Measuring" : "Rescan", symbol: "arrow.clockwise") {
                    state.measureBreakdown()
                    state.scan()
                }
                .disabled(state.measuring || state.scanning || state.busy)
            }

            ParticleBar(segments: state.segments, capacity: state.disk.total, highlighted: state.hovered,
                        scanning: state.measuring, field: state.field)
                .frame(height: 92)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.015)))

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
    @EnvironmentObject var state: AppState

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
    @EnvironmentObject var state: AppState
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
    @EnvironmentObject var state: AppState
    @State private var stack: [URL] = [Paths.home]
    @State private var entries: [FolderEntry] = []
    @State private var cache: [String: [FolderEntry]] = [:]
    @State private var pendingTrash: FolderEntry?

    @State private var generations: [String: UUID] = [:]
    private var current: URL { stack.last! }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Button { if stack.count > 1 { stack.removeLast() } } label: {
                    Image(systemName:"arrow.left").frame(width:32,height:32).glassCapsule(interactive:true)
                }.buttonStyle(.plain).disabled(stack.count == 1).help("Enclosing folder")
                ScrollViewReader { reader in
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:8) {
                        ForEach(Array(stack.enumerated()),id: \.offset) { i,url in
                            if i > 0 { Image(systemName:"chevron.right").font(.caption2).foregroundStyle(Theme.text3) }
                            Button(i == 0 ? "Home" : url.lastPathComponent) { stack = Array(stack.prefix(i+1)) }
                                .buttonStyle(.plain).font(uiFont(13,.medium)).foregroundStyle(i == stack.count-1 ? .white : Theme.text2)
                                .id(i)
                        }
                    }
                }.onChange(of:stack) { withAnimation(.snappy) { reader.scrollTo(stack.count-1,anchor:.trailing) } }
                }
                if entries.contains(where: { $0.size < 0 }) { ProgressView().controlSize(.small) }
                Counter(bytes:entries.reduce(0) { $0 + max(0,$1.size) },size:19).fixedSize()
                GhostButton(title:"Rescan",symbol:"arrow.clockwise") { cache.removeAll(); load() }
                    .disabled(entries.contains(where: { $0.size < 0 }) || state.busy)
            }
            MapArchiveStatus(job: state.archive)
            ProjectSuggestion(entries: entries, onQueued: onQueued)
            if entries.isEmpty {
                EmptyCard(symbol:"folder",title:"No items with a known size")
            } else {
                Atlas(location: current, entries: entries, open: { stack.append(URL(fileURLWithPath:$0.path)) }, pending: $pendingTrash)
            }
        }
        .padding(.horizontal,28).padding(.bottom,24)
        .onAppear(perform: load)
        .onChange(of: stack) { load() }
        .onChange(of: state.busy) { _, busy in if !busy { cache.removeAll(); load() } }
        .confirmationDialog("Move \(pendingTrash?.name ?? "") (\(FS.format(pendingTrash?.size ?? 0))) to the Trash?",
                            isPresented: Binding(get: { pendingTrash != nil }, set: { if !$0 { pendingTrash = nil } })) {
            Button("Move to Trash") {
                if let e = pendingTrash {
                    state.trash([(e.path, e.size)], source: "Storage Map")

                }
            }
        }
    }

    private func load() {
        let url = current
        if let c = cache[url.path] { entries = c; return }
        let generation = UUID()
        generations[url.path] = generation
        let initial = Storage.listProgressively(url) { e in
            DispatchQueue.main.async {
                guard generations[url.path] == generation else { return }
                var list = cache[url.path] ?? []
                guard let i = list.firstIndex(where: { $0.path == e.path }) else { return }
                if e.size == 0 { list.remove(at: i) } else { list[i] = e }
                list.sort { $0.size > $1.size }
                cache[url.path] = list
                if current == url { entries = list }
            }
        }
        cache[url.path] = initial
        entries = initial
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
    @EnvironmentObject var state: AppState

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
                    ScanStart(symbol:"clock.arrow.circlepath",color:Theme.safe,title:"No recent removals",detail:"You can restore items here while they’re still in the Trash.").frame(minHeight:420)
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
    @EnvironmentObject var state: AppState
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
                    GhostButton(title: "Restore session", symbol: "arrow.uturn.backward") {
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
                            Button { state.putBack([e]) } label: {
                                Label("Restore",systemImage:"arrow.uturn.backward").font(uiFont(11,.medium)).foregroundStyle(Theme.accent)
                            }
                            .buttonStyle(.plain).help("Put back").disabled(e.trashPath == nil || state.busy)
                        }
                        .padding(.vertical, 5)
                    }
                    if batch.entries.count > 4 {
                        Button(expanded ? "Show less" : "+ \(batch.entries.count - 4) more") { withAnimation(.snappy) { expanded.toggle() } }
                            .buttonStyle(.plain).font(mono(10.5)).foregroundStyle(Theme.text2)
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
    @EnvironmentObject var state: AppState
    @State private var fda = Permissions.hasFullDiskAccess
    @AppStorage("suggestProjectCleanup") private var suggestProjects = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                UpdateSettings()
                AppearanceSettings()
                SmartSettings()
                Toggle("Suggest cleanup for old project folders", isOn: $suggestProjects)
                    .toggleStyle(.switch).font(uiFont(13, .medium)).card()
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Full Disk Access").font(uiFont(13.5, .semibold))
                        Tag(text: fda ? "Granted" : "Not granted", color: fda ? Theme.safe : Theme.review)
                        Spacer()
                        GhostButton(title: "Open Privacy Settings", symbol: "lock") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
                        }
                        GhostButton(title: "Check again") { fda = Permissions.hasFullDiskAccess }
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Never Touch").font(uiFont(13.5, .semibold))
                        Spacer()
                        GhostButton(title: "Add…", symbol: "plus") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = true
                            panel.allowsMultipleSelection = true
                            if panel.runModal() == .OK { panel.urls.forEach { state.neverTouch($0.standardizedFileURL.path) } }
                        }
                    }
                    ForEach(state.neverTouch, id: \.self) { p in
                        HStack {
                            Text(shortPath(p)).font(mono(11.5)).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Remove") { state.allowAgain(p) }.buttonStyle(.plain).font(uiFont(11.5)).foregroundStyle(Theme.text2)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Command line").font(uiFont(13.5, .semibold))
                    }
                    Text("ln -s /Applications/Sweep.app/Contents/Resources/sweep /usr/local/bin/sweep")
                        .font(mono(11)).foregroundStyle(Theme.text2).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }
                .card()
            }
            .padding(.horizontal,28).padding(.bottom,24)
            .frame(maxWidth: 980).frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Menu bar panel

struct MenuPanel: View {
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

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
                Button {
                    NSApp.activate(ignoringOtherApps:true)
                    openWindow(id:"main")
                } label: {
                    HStack {
                        Text("Open Sweep").font(uiFont(12,.semibold))
                        Spacer()
                        Text("⌥⌘S").font(mono(10)).foregroundStyle(.white.opacity(0.65))
                    }.padding(.horizontal,12).frame(height:32)
                    .background(.white.opacity(0.14),in:RoundedRectangle(cornerRadius:16))
                    .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(.white.opacity(0.17)))
                }.buttonStyle(.plain).keyboardShortcut("s",modifiers:[.command,.option])
            }
            .padding(15).frame(width:188)
            .glaze(19,pane:true)
            .padding(7)
            .background(GlazeBackdrop())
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
                stat("Memory","\(FS.format(Int64(state.memory.used))) / \(FS.format(Int64(state.memory.total)))")
                stat("CPU",state.cpu.formatted(.percent.precision(.fractionLength(0))))
                Spacer(minLength:0)
                HStack {
                    Spacer()
                    GhostButton(title:"Quit Sweep",symbol:"power") { NSApp.terminate(nil) }
                }
            }.padding(.horizontal,16).padding(.vertical,17)
            .frame(width:229).background(Color(hex:0x09090B))
        }
        .frame(height:252)
        .clipShape(RoundedRectangle(cornerRadius:25,style:.continuous))
        .preferredColorScheme(.dark)
        .onAppear {
            state.refreshStats()
            if state.slices.isEmpty && !state.measuring { state.measureBreakdown() }
            if state.lastScan == nil && !state.scanning { state.scan() }
        }
    }

    private func stat(_ label:String,_ value:String,color:Color = .white) -> some View {
        HStack {
            Text(label).font(uiFont(11.5)).foregroundStyle(Theme.text2)
            Spacer(minLength:5)
            Text(value).font(mono(11,.medium)).foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.78)
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @EnvironmentObject var state: AppState
    @Binding var tool: Tool?
    @Namespace private var ns
    @State private var hoverTool: Tool?

    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:7) {
                SweepMark().fill(.primary).frame(width:23,height:23).accessibilityHidden(true)
                Text("Sweep").font(uiFont(21,.semibold)).tracking(-0.8)
            }.padding(.leading,10).padding(.top,14).padding(.bottom,26)
            Text("TOOLS").font(uiFont(10,.semibold)).tracking(1.4).foregroundStyle(Theme.text3).padding(.leading,12).padding(.bottom,4)
            row(.cleanUp,badge:nil)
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
        }.padding(.horizontal,10).padding(.bottom,10)
    }

    private func row(_ t: Tool, badge: String?) -> some View {
        let selected = (tool ?? .cleanUp) == t
        return HStack(spacing: 10) {
            Lucide(t.icon, size: 15)
                .foregroundStyle(selected ? Theme.ember : Color.white.opacity(0.87))
                .scaleEffect(selected ? 1.12 : 1)
                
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
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(0.13))
                    .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(.white.opacity(0.12)))
                    .matchedGeometryEffect(id: "selection", in: ns)
            } else if hoverTool == t {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05))
            }
        }
        .contentShape(Rectangle())
        .onHover { hoverTool = $0 ? t : (hoverTool == t ? nil : hoverTool) }
        .onTapGesture { withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) { tool = t } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { tool = t }
    }
}
