import SwiftUI
import SweepCore

struct ArchiveRecord: Identifiable, Codable {
    let id: UUID
    let created: Date
    let source: URL
    let archive: URL
    let internalPath: String
    let originalBytes: Int64
    let archiveBytes: Int64
}

struct ArchiveLibrary {
    private let file: URL
    private(set) var records: [ArchiveRecord] = []
    private(set) var warning: String?
    private var unreadable = false

    init(file: URL = Paths.support.appendingPathComponent("archives.json")) {
        self.file = file
        do {
            records = try JSONDecoder().decode([ArchiveRecord].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            // First launch.
        } catch {
            unreadable = true
            warning = "Archive history couldn’t be loaded. New entries will disappear when you quit."
        }
    }

    mutating func record(source: URL, result: SevenZip.Result) {
        let record = ArchiveRecord(id: UUID(), created: Date(), source: source, archive: result.url,
                                   internalPath: result.internalPath, originalBytes: result.originalBytes,
                                   archiveBytes: result.archiveBytes)
        records.insert(record, at: 0)
        guard !unreadable else { return }
        do {
            try JSONEncoder().encode(records).write(to: file, options: .atomic)
            warning = nil
        } catch {
            warning = "Your archive is saved, but it couldn’t be added to the history on disk."
        }
    }
}

struct ArchivesView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.scenePhase) private var scenePhase
    @State private var query = ""
    @State private var refresh = UUID()
    let compress: () -> Void

    var body: some View {
        let records = state.archives.records
        let matches = records.filter {
            query.isEmpty || $0.archive.path.localizedCaseInsensitiveContains(query)
                || $0.source.path.localizedCaseInsensitiveContains(query)
        }
        VStack(alignment: .leading, spacing: 16) {
            if !records.isEmpty {
                HStack {
                    TextField("Search archives", text: $query).textFieldStyle(.roundedBorder).frame(width: 180)
                    Spacer()
                    Button("Check archive locations", systemImage: "arrow.clockwise") { refresh = UUID() }.buttonStyle(.sweep(.icon)).help("Check archive locations")
                    Button("New archive", systemImage: "plus", action: compress)
                }
            }
            if let warning = state.archives.warning { Text(warning).foregroundStyle(Theme.review) }
            if records.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "archivebox").font(.system(size: 36)).foregroundStyle(Theme.accent)
                    Text("No archives yet").font(uiFont(19, .semibold))
                    Button("New archive", systemImage: "doc.zipper", action: compress)
                }.frame(maxWidth: .infinity, minHeight: 240).card()
            } else if matches.isEmpty {
                EmptyCard(symbol: "magnifyingglass", title: "No matching archives")
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(matches) { entry in
                            ArchiveRow(entry: entry, refresh: refresh)
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28).padding(.bottom, 20).font(uiFont(12))
        .onChange(of: scenePhase) { _, phase in if phase == .active { refresh = UUID() } }
    }
}

private struct ArchiveRow: View {
    let entry: ArchiveRecord
    let refresh: UUID
    @State private var available: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "doc.zipper").font(.system(size: 21)).foregroundStyle(Theme.accent)
                    .frame(width: 42, height: 42).background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.archive.lastPathComponent).font(uiFont(15, .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(shortPath(entry.archive.deletingLastPathComponent().path)).font(mono(11))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.text2).help(entry.archive.path)
                }
                Spacer()
                if available == false {
                    Tag(text: "Unavailable", color: Theme.review)
                        .help("The archive can’t be opened at its original location.")
                } else {
                    Button("Show in Finder", systemImage: "magnifyingglass") { reveal(entry.archive.path) }
                        .disabled(available != true)
                }
            }
            Divider()
            HStack {
                Text("Archived path").foregroundStyle(Theme.text2)
                Text(verbatim: entry.internalPath).font(mono(11)).lineLimit(1).truncationMode(.middle)
                    .help(entry.internalPath)
                Spacer()
                Text(entry.created.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(Theme.text2)
            }
            HStack {
                Text("Source").foregroundStyle(Theme.text2)
                Text(shortPath(entry.source.path)).font(mono(11)).lineLimit(1).truncationMode(.middle)
                    .help(entry.source.path)
                Spacer()
                Text("\(FS.format(entry.originalBytes)) → \(FS.format(entry.archiveBytes))")
                    .font(mono(12)).foregroundStyle(Theme.accent).fixedSize()
            }
        }.card()
        .task(id: refresh) {
            let url = entry.archive
            let found = await Task.detached(priority: .utility) {
                (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }.value
            if !Task.isCancelled { available = found }
        }
    }
}
