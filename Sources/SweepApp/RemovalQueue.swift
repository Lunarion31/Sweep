import SwiftUI
import SweepCore

/// Explicit storage selections live for the current session, independently of scanner defaults.
struct RemovalQueue {
    private(set) var items: [FolderEntry] = []
    var total: Int64 { items.reduce(0) { $0 + $1.size } }

    func covering(_ path: String) -> FolderEntry? {
        items.first { path == $0.path || path.hasPrefix($0.path + "/") }
    }

    func overlaps(_ path: String) -> Bool {
        covering(path) != nil || items.contains { $0.path.hasPrefix(path + "/") }
    }

    static func eligible(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return Protection.allowed(url) && !path.hasPrefix(Paths.h(".Trash").path + "/")
    }

    mutating func add(_ item: FolderEntry) {
        guard item.size > 0, Self.eligible(URL(fileURLWithPath: item.path)),
              covering(item.path) == nil else { return }
        items.removeAll { $0.path.hasPrefix(item.path + "/") }
        items.append(item)
    }

    mutating func remove(_ path: String) {
        items.removeAll { $0.path == path }
    }

    mutating func forget(_ paths: Set<String>) {
        // A parent estimate is stale if a different tool moved one of its children.
        items.removeAll { item in
            paths.contains { $0 == item.path || $0.hasPrefix(item.path + "/") || item.path.hasPrefix($0 + "/") }
        }
    }
}

struct QueuedItems: View {
    @EnvironmentObject private var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Delete queue", systemImage: "tray.full").font(uiFont(14, .semibold))
                Text(FS.format(state.queue.total)).font(mono(12)).foregroundStyle(Theme.text2)
                Spacer()
                Button("Clear queue") { state.queue = RemovalQueue() }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                    .help("Clear the queue without changing the checked items below")
                if !state.selected.isEmpty && !state.scanning {
                    Button("Deselect scanned items") { state.selected.removeAll() }
                        .buttonStyle(.plain).foregroundStyle(Theme.text2)
                }
            }
            Text("Moving a folder to the Trash moves everything inside it, including game saves and settings.")
                .foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            ForEach(state.queue.items) { item in
                Divider()
                HStack(spacing: 12) {
                    Image(systemName: item.isDirectory ? "folder.fill" : "doc.fill")
                        .foregroundStyle(Theme.color(Breakdown.groupID(forPath: item.path)))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).font(uiFont(13, .medium)).lineLimit(1).truncationMode(.middle)
                        Text(shortPath(item.path)).font(mono(10)).foregroundStyle(Theme.text2)
                            .lineLimit(1).truncationMode(.middle)
                    }.help(item.path)
                    Spacer()
                    Text(FS.format(item.size)).font(mono(12))
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)])
                    } label: { Image(systemName: "magnifyingglass") }.help("Show in Finder")
                    Button { state.queue.remove(item.path) } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.text2)
                    }.help("Remove from queue").accessibilityLabel("Remove " + item.name + " from queue")
                }.buttonStyle(.plain)
            }
        }.font(uiFont(12)).card().disabled(state.busy)
    }
}
