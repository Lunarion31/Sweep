import SwiftUI
import SweepCore

@MainActor
final class ArchiveJob: ObservableObject {
    @Published private(set) var source: URL?
    @Published var directory: URL?
    @Published var includingParents = 0
    @Published private(set) var result: SevenZip.Result?
    @Published private(set) var issue: String?
    @Published private(set) var phase = SevenZip.Phase.measuring
    @Published private(set) var percent = 0
    @Published private(set) var task: Task<Void, Never>?
    @Published var showMapStatus = false
    private var token = UUID()

    func compressInPlace(_ url: URL, state: AppState) {
        guard task == nil, !state.busy, !NeverTouch.shared.isExcluded(url.path) else { return }
        select(url)
        showMapStatus = true
        start(state: state)
    }

    func select(_ url: URL) {
        guard task == nil else { return }
        showMapStatus = false
        includingParents = 0
        source = url
        directory = url.deletingLastPathComponent()
        result = nil
        issue = nil
    }

    func start(state: AppState) {
        guard let source, let directory, task == nil, !state.busy else { return }
        let id = UUID()
        let depth = includingParents
        token = id
        state.busy = true
        issue = nil
        result = nil
        phase = .measuring
        percent = 0
        task = Task {
            defer { task = nil; state.busy = false; state.refreshStats() }
            do {
                let verified = try await SevenZip.create(source: source, directory: directory, includingParents: depth) { phase, percent in
                    Task { @MainActor in
                        guard self.task != nil, self.token == id else { return }
                        if self.phase != phase { self.phase = phase }
                        if self.percent != percent { self.percent = percent }
                    }
                }
                result = verified
                state.archives.record(source: source, result: verified)
            } catch is CancellationError {
                issue = "Compression cancelled."
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    func choose(destination: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !destination
        panel.canChooseDirectories = true
        panel.canCreateDirectories = destination
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = destination ? "Save here" : "Choose"
        if destination { panel.directoryURL = directory }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if destination { directory = url; result = nil; issue = nil } else { select(url) }
    }
}

struct CompressView: View {
    @Environment(AppState.self) private var state
    @ObservedObject var job: ArchiveJob
    @State private var targeted = false
    private var running: Bool { job.task != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 10) {
                    let compact = job.source != nil
                    FolderArtwork(kind: .compress, active: targeted && !running, working: running)
                        .scaleEffect(compact ? 0.54 : 0.84)
                        .frame(height: compact ? 122 : 188)
                    Text(job.source?.lastPathComponent ?? "Drop a file or folder here")
                        .font(uiFont(21, .semibold)).lineLimit(1).truncationMode(.middle)
                    if let source = job.source {
                        Text(shortPath(source.deletingLastPathComponent().path))
                            .font(uiFont(12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                    }
                    Button(job.source == nil ? "Choose file or folder" : "Change source", systemImage: "folder") {
                        job.choose()
                    }.disabled(running)
                }.padding(22).frame(maxWidth: .infinity)
                .background {
                    Canvas { ctx, size in
                        var dots = Path()
                        for x in stride(from: 6, to: Int(size.width), by: 9) {
                            for y in stride(from: 6, to: Int(size.height), by: 9) {
                                dots.addEllipse(in: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1.5, height: 1.5))
                            }
                        }
                        ctx.fill(dots, with: .color(.white.opacity(0.12)))
                    }
                    .background(targeted && !running ? Theme.ember.opacity(0.10) : Theme.card)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .overlay(RoundedRectangle(cornerRadius: 18)
                    .strokeBorder(targeted && !running ? Theme.ember : Color.white.opacity(0.22),
                                  style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [5, 5]))
                    .allowsHitTesting(false))
                .dropDestination(for: URL.self) { urls, _ in
                    guard !running, urls.count == 1, let url = urls.first, url.isFileURL else { return false }
                    job.select(url)
                    return true
                } isTargeted: { targeted = $0 }

                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label("7-Zip · Maximum compression", systemImage: "arrow.down.right.and.arrow.up.left")
                            .font(uiFont(14, .semibold))
                        Spacer()
                        Text("LZMA2  ·  9").font(mono(12)).foregroundStyle(Theme.accent)
                    }
                    if let source = job.source {
                        Divider()
                        ArchivePathPicker(source: source, depth: $job.includingParents)
                            .disabled(running || job.result != nil)
                    }
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Save to").foregroundStyle(Theme.text2)
                            Text(job.directory.map { shortPath($0.path) } ?? "Same folder as the original")
                                .lineLimit(1).truncationMode(.middle).help(job.directory?.path ?? "")
                        }
                        Spacer()
                        Button("Choose folder…") { job.choose(destination: true) }
                            .disabled(job.source == nil || running)
                    }
                }.card()
                if job.source != nil && !running && job.result == nil {
                    Text("Close any open files first. You’ll need room for both copies, and some Mac metadata may be lost when you extract the archive.")
                        .font(uiFont(12)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                }
                if running {
                    HStack {
                        Text(job.phase == .measuring ? "Measuring…" : job.phase == .compressing ? "Compressing…" : "Verifying archive…")
                        Spacer()
                        if job.percent > 0 { Text("\(job.percent)%").font(mono(12)) }
                        Button("Cancel") { job.task?.cancel() }
                    }
                    SegmentedActivity(tint: Theme.ember, percent: job.percent > 0 ? job.percent : nil)
                } else if let result = job.result {
                    if let warning = state.archives.warning {
                        Text(warning).foregroundStyle(Theme.review)
                    }
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Archive verified", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.safe)
                            Text("\(FS.format(result.originalBytes)) → \(FS.format(result.archiveBytes)) on disk")
                                .font(mono(12))
                        }
                        Spacer()
                        Button("Show in Finder", systemImage: "magnifyingglass") { reveal(result.url.path) }
                    }.card()
                } else if SevenZip.executable == nil {
                    Text("To use compression, install 7-Zip with Homebrew and reopen Sweep.").foregroundStyle(Theme.review)
                    Text("brew install sevenzip").font(mono(12)).textSelection(.enabled)
                } else {
                    if let issue = job.issue { Text(issue).foregroundStyle(Theme.review) }
                    HStack {
                        Text(job.source.map { $0.lastPathComponent + ".7z" } ?? "7-Zip archive")
                            .foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Create archive") { job.start(state: state) }
                            .buttonStyle(.sweep(.primary, size: .large))
                            .disabled(job.source == nil || state.busy)
                    }
                }
            }.font(uiFont(13)).frame(maxWidth: 780).padding(.horizontal, 28).padding(.bottom, 24)
                .frame(maxWidth: .infinity)
        }
    }
}

private struct ArchivePathPicker: View {
    let source: URL
    @Binding var depth: Int

    var body: some View {
        let paths = SevenZip.paths(for: source)
        if paths.indices.contains(depth) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Path inside archive").font(uiFont(13, .medium))
                    Spacer()
                    Menu {
                        ForEach(paths.indices, id: \.self) { index in
                            Button {
                                depth = index
                            } label: {
                                if index == depth { Label(paths[index], systemImage: "checkmark") }
                                else { Text(verbatim: paths[index]) }
                            }
                        }
                    } label: {
                        Text("Start at…")
                    }.fixedSize().accessibilityLabel("Choose where the archived path starts")
                }
                Text(verbatim: paths[depth]).font(mono(12)).foregroundStyle(Theme.accent)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text("Changing where the path starts won’t add any other files.")
                    .font(uiFont(11)).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MapArchiveStatus: View {
    @ObservedObject var job: ArchiveJob
    @Environment(AppState.self) private var state

    var body: some View {
        if job.showMapStatus, let source = job.source {
            HStack(spacing: 10) {
                if let task = job.task {
                    ProgressView().controlSize(.small)
                    Text(job.phase == .measuring ? "Measuring" : job.phase == .verifying ? "Verifying" : "Compressing")
                    Text(source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if job.percent > 0 { Text("\(job.percent)%").font(mono(12)) }
                    Button("Cancel") { task.cancel() }
                } else {
                    if let result = job.result {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.safe)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(result.url.path)
                            if let warning = state.archives.warning { Text(warning).foregroundStyle(Theme.review) }
                        }
                        Spacer()
                        Text(FS.format(result.archiveBytes)).font(mono(12))
                        Button("Show in Finder", systemImage: "magnifyingglass") { reveal(result.url.path) }
                    } else if let issue = job.issue {
                        Image(systemName: "info.circle").foregroundStyle(Theme.review)
                        Text(issue).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Options…") { state.archiveRequest = source }
                    }
                    Button("Dismiss", systemImage: "xmark") { job.showMapStatus = false }.buttonStyle(.sweep(.icon, size: .small)).help("Dismiss")
                }
            }.font(uiFont(13, .medium)).padding(.horizontal, 14).padding(.vertical, 9).glaze(14)
        }
    }
}
