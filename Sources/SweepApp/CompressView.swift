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
                        self.phase = phase
                        self.percent = percent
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
    @EnvironmentObject private var state: AppState
    @ObservedObject var job: ArchiveJob
    @State private var targeted = false
    private var running: Bool { job.task != nil }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(spacing: 10) {
                    Image(systemName: job.source == nil ? "doc.zipper" : "archivebox.fill")
                        .font(.system(size: 32, weight: .medium)).foregroundStyle(Theme.accent)
                        .shadow(color: Theme.accent.opacity(0.5), radius: 14)
                    Text(job.source?.lastPathComponent ?? "Drop a file or folder here")
                        .font(uiFont(21, .semibold)).lineLimit(1).truncationMode(.middle)
                    if let source = job.source {
                        Text(shortPath(source.deletingLastPathComponent().path))
                            .font(uiFont(12)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                    }
                    GhostButton(title: job.source == nil ? "Choose file or folder" : "Change source", symbol: "folder") {
                        job.choose()
                    }.disabled(running)
                }.padding(22).frame(maxWidth: .infinity)
                .background {
                    ZStack {
                        LinearGradient(colors: [Theme.accent.opacity(0.19), Theme.card], startPoint: .topLeading, endPoint: .bottomTrailing)
                        MeterCells(columns: 86, rows: 24).fill(Theme.accent.opacity(0.18))
                            .mask(LinearGradient(colors: [.clear, .clear, .white], startPoint: .topLeading, endPoint: .bottomTrailing))
                    }.clipShape(RoundedRectangle(cornerRadius: 18))
                }
                .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.accent.opacity(targeted ? 1 : 0.23)))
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
                        GhostButton(title: "Choose folder…") { job.choose(destination: true) }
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
                    if job.percent == 0 { ProgressView() } else { ProgressView(value: Double(job.percent), total: 100) }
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
                        GhostButton(title: "Show in Finder", symbol: "magnifyingglass") { reveal(result.url.path) }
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
                            .buttonStyle(.borderedProminent).controlSize(.large)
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
    @EnvironmentObject private var state: AppState

    var body: some View {
        if job.showMapStatus, let source = job.source {
            HStack(spacing: 10) {
                if let task = job.task {
                    ProgressView().controlSize(.small)
                    Text(job.phase == .measuring ? "Measuring" : job.phase == .verifying ? "Verifying" : "Compressing")
                    Text(source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if job.percent > 0 { Text("\(job.percent)%").font(mono(12)) }
                    GhostButton(title: "Cancel") { task.cancel() }
                } else {
                    if let result = job.result {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.safe)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(result.url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(result.url.path)
                            if let warning = state.archives.warning { Text(warning).foregroundStyle(Theme.review) }
                        }
                        Spacer()
                        Text(FS.format(result.archiveBytes)).font(mono(12))
                        GhostButton(title: "Show in Finder", symbol: "magnifyingglass") { reveal(result.url.path) }
                    } else if let issue = job.issue {
                        Image(systemName: "info.circle").foregroundStyle(Theme.review)
                        Text(issue).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        GhostButton(title: "Options…") { state.archiveRequest = source }
                    }
                    Button { job.showMapStatus = false } label: {
                        Image(systemName: "xmark").frame(width: 22, height: 22)
                    }.buttonStyle(.plain).help("Dismiss")
                }
            }.font(uiFont(13, .medium)).padding(.horizontal, 14).padding(.vertical, 9).glaze(14)
        }
    }
}
