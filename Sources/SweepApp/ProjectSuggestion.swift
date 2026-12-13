import SwiftUI
import SweepCore

extension AppState {
    var oldProjectFolders: [FolderEntry] {
        let ids = Set(ProjectFolder.allCases.map(\.categoryID))
        return categories.filter { ids.contains($0.id) }.flatMap { $0.items.map(\.projectEntry) }
    }

    func canSuggest(_ entry: FolderEntry) -> Bool {
        guard entry.isDirectory, entry.size > 0, !queue.overlaps(entry.path),
              !dismissedProjects.contains(entry.path),
              !selected.contains(where: { $0 == entry.path || entry.path.hasPrefix($0 + "/") || $0.hasPrefix(entry.path + "/") })
        else { return false }
        return RemovalQueue.eligible(URL(fileURLWithPath: entry.path))
    }
}

struct ProjectSuggestion: View {
    @EnvironmentObject private var state: AppState
    @AppStorage("suggestProjectCleanup") private var enabled = true
    @State private var matches: [FolderEntry] = []
    @State private var review: ProjectReview?
    let entries: [FolderEntry]
    var onQueued: () -> Void = {}

    private var candidates: [FolderEntry] {
        guard enabled else { return [] }
        return entries.filter { $0.size > 0 && $0.isDirectory && ProjectFolder(rawValue: $0.name) != nil }
    }

    var body: some View {
        let inputs = candidates
        let current = Set(inputs)
        let items = matches.filter { current.contains($0) && state.canSuggest($0) }
        VStack(spacing: 0) {
            if !items.isEmpty && !state.busy {
                HStack(spacing: 10) {
                    Image(systemName: "hammer.fill").foregroundStyle(Theme.accent)
                    Text(message(items)).font(uiFont(12.5, .medium)).lineLimit(2)
                    Spacer(minLength: 4)
                    GhostButton(title: "Review") { review = ProjectReview(items: items) }
                    Button {
                        state.dismissedProjects.formUnion(items.map(\.path))
                    } label: {
                        Image(systemName: "xmark").frame(width: 24, height: 24)
                    }.buttonStyle(.plain).help("Dismiss until the next cleanup scan")
                }
                .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
                .frame(maxWidth: 610).glaze(20)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .task(id: inputs) {
            let found = await Self.recognize(inputs)
            if !Task.isCancelled { matches = found }
        }
        .sheet(item: $review) { selection in
            ProjectReviewSheet(items: selection.items, onQueued: onQueued)
        }
    }

    private static func recognize(_ entries: [FolderEntry]) async -> [FolderEntry] {
        entries.filter {
            !Task.isCancelled && ProjectFolder.identify(URL(fileURLWithPath: $0.path)) != nil
        }.sorted { $0.size > $1.size }
    }

    private func message(_ items: [FolderEntry]) -> String {
        let size = FS.format(items.reduce(Int64(0)) { $0 + $1.size })
        if let item = items.first, items.count == 1 {
            let project = URL(fileURLWithPath: item.path).deletingLastPathComponent().lastPathComponent
            return "\(project)/\(item.name) uses \(size). Clean it up?"
        }
        let kinds = Set(items.map(\.name))
        let label = kinds.count > 1 ? "Rust builds and Node.js dependencies" :
            (kinds.contains("target") ? "Rust builds" : "Node.js dependencies")
        return "\(label) use \(size). Clean them up?"
    }
}

private struct ProjectReview: Identifiable {
    let id = UUID()
    let items: [FolderEntry]
}

struct ProjectReviewSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<String> = []
    let items: [FolderEntry]
    let onQueued: () -> Void

    var body: some View {
        let chosen = items.filter { picked.contains($0.path) }
        VStack(alignment: .leading, spacing: 14) {
            Text("Project cleanup").font(uiFont(20, .semibold))
            if items.contains(where: { $0.name == "target" }) {
                Text("Cargo can rebuild target. Check for binaries you still use or files you saved there.")
            }
            if items.contains(where: { $0.name == "node_modules" }) {
                Text("You’ll need to reinstall dependencies after removing node_modules. Back up any local edits first.")
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(items) { item in
                        HStack(spacing: 10) {
                            Button {
                                if !picked.insert(item.path).inserted { picked.remove(item.path) }
                            } label: {
                                HStack(spacing: 10) {
                                    Check(on: picked.contains(item.path), color: Theme.accent)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(URL(fileURLWithPath: item.path).deletingLastPathComponent().lastPathComponent)
                                            .font(uiFont(14, .medium)).lineLimit(1)
                                        Text(shortPath(item.path)).font(mono(11)).foregroundStyle(Theme.text2)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Text(FS.format(item.size)).font(mono(12))
                                }.contentShape(Rectangle())
                            }.accessibilityValue(picked.contains(item.path) ? "Selected" : "Not selected")
                            Button { reveal(item.path) } label: { Image(systemName: "magnifyingglass") }
                                .help("Show in Finder")
                        }.buttonStyle(.plain).card(padding: 12).help(item.path)
                    }
                }
            }
            HStack {
                Text(FS.format(chosen.reduce(Int64(0)) { $0 + $1.size }) + " selected").foregroundStyle(Theme.text2)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add to queue") {
                    for entry in chosen where state.canSuggest(entry) {
                        guard ProjectFolder.identify(URL(fileURLWithPath: entry.path)) != nil else { continue }
                        state.enqueue(entry)
                    }
                    dismiss()
                    onQueued()
                }.buttonStyle(.borderedProminent).disabled(chosen.isEmpty || state.busy)
            }
        }
        .font(uiFont(13)).padding(22).frame(width: 536, height: min(445, 222 + CGFloat(items.count) * 69))
        .background(Theme.bg)
    }
}
