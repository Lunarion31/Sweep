import CryptoKit
import Foundation

/// Remembers what folders hold, so that a scan only reads those that changed since the one before.
///
/// macOS keeps a list of changed folders. Each scan asks for the news first, so its results are those of a scan
/// that reads everything. Whenever that isn't certain, such as after a long time, everything is read again.
public final class FolderIndex: @unchecked Sendable {
    public static let shared = FolderIndex(folders: [Paths.home, URL(fileURLWithPath: "/Applications")] + Breakdown.sharedRoots, storage: Paths.support)

    /// Reading the history of this many changes takes about five seconds. Past that, a full scan is nearly as fast.
    static let mostChanges: FSEventStreamEventId = 3_000_000

    private struct State {
        var tree: FolderTree
        /// When all there is was last read.
        var filled: Date?
        let history: String
        /// Everything before this event is accounted for.
        var event: FSEventStreamEventId
        var watch: FileChanges.Watch?
        /// Where other disks are mounted in the folders.
        var mounts: Set<String> = []
        var size = 0
    }

    private let folders: [URL]
    private let storage: URL
    private let lock = NSLock()
    private var isOn = false, isFilling = false
    private var state: State?

    init(folders: [URL], storage: URL) { self.folders = folders; self.storage = storage }

    // MARK: Using

    /// Starts to remember. Until then every scan reads everything.
    public func start() {
        lock.withLock {
            guard !isOn else { return }
            isOn = true
            state = load()
        }
    }

    /// Everything known, up to date as of this call. Nil if nothing can be remembered.
    func current() -> FolderTree? {
        lock.lock(); defer { lock.unlock() }
        tidy()
        guard isOn, let (home, history) = disk(), (try? FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)) != nil else { return nil }
        if var old = state, old.tree.home == home, old.history == history {
            let changes = changes(for: &old)
            if let changes {
                old.tree.mark(changes)
                state = old
                return old.tree
            }
            // Better no news at all than a long wait for each scan.
            if old.watch?.isBroken == true { isOn = false; state = nil; return nil }
        }
        // Before anything is read: what happens from here on is news for the next call.
        var new = State(tree: FolderTree(home: home), history: history, event: FileChanges.now)
        _ = watch(&new, mounts())
        state = new
        return new.tree
    }

    /// Whether everything has been read before, so that scans are quick.
    public var isFilled: Bool { lock.withLock { state?.filled != nil } }

    /// Makes the next scan read everything.
    public func forget() { lock.withLock { state = nil } }

    /// Reads what no scan has read yet, or all of it once a day in case macOS missed a change. Then saves it.
    /// Stops early if the current task is cancelled.
    public func fill() {
        let isDue = lock.withLock {
            guard !isFilling, -(state?.filled ?? .distantPast).timeIntervalSinceNow > 86400 else { return false }
            isFilling = true
            return true
        }
        guard isDue else { return }
        defer { lock.withLock { isFilling = false } }
        guard let tree = current() else { return }
        // Looking into these could make an app fetch things from a server.
        let cloud = ["CloudStorage", "Mobile Documents"].map { Paths.h("Library/" + $0).path }
        let again = isFilled
        _ = FS.read(folders, skipping: FS.remoteMounts() + cloud, tree: tree, again: again, search: nil, onError: nil, progress: nil, finished: nil)
        guard !Task.isCancelled else { return }
        lock.withLock {
            guard state?.tree === tree else { return }
            state?.filled = Date()
            // Otherwise most of it is what was replaced.
            if !again { state?.size = tree.size }
        }
        save()
    }

    private func disk() -> (dev_t, String)? {
        var st = stat()
        guard lstat(folders[0].path, &st) == 0, let history = FileChanges.history(of: st.st_dev) else { return nil }
        return (st.st_dev, history)
    }

    /// What changed since the last time. Nil if that isn't known for sure.
    private func changes(for state: inout State, timeout: Duration = .seconds(15)) -> FileChanges? {
        var changes = FileChanges()
        for _ in 0..<5 {
            let mounts = mounts()
            if state.watch == nil {
                guard FileChanges.now >= state.event && FileChanges.now - state.event < Self.mostChanges else { return nil }
                // What changed on other disks can't be asked for later.
                for mount in watch(&state, mounts) {
                    changes.replaced.insert(RawPath(mount))
                    changes.folders.insert(RawPath((mount as NSString).deletingLastPathComponent))
                }
            }
            guard let news = state.watch?.news(timeout: timeout) else { return nil }
            changes.folders.formUnion(news.changes.folders)
            changes.replaced.formUnion(news.changes.replaced)
            state.event = news.until
            if !news.isBehind && mounts == state.mounts {
                changes.folders.formUnion(FileChanges.foldersBeingWritten())
                return changes
            }
            state.watch = nil
        }
        return nil
    }

    /// Where other disks are mounted in the folders.
    private func mounts() -> Set<String> {
        Set(FS.mounts().filter { mount in mount.isDisk && folders.contains { mount.path.hasPrefix($0.path + "/") } }.map(\.path))
    }

    /// Watches the folders and what is mounted in them. Returns where that is or was.
    private func watch(_ state: inout State, _ mounts: Set<String>) -> Set<String> {
        let all = folders + mounts.sorted().map { URL(fileURLWithPath: $0) }
        state.watch = FileChanges.Watch(all, since: state.event, marker: storage) { [weak self] in
            DispatchQueue.global(qos: .utility).async { _ = self?.current() }
        }
        state.tree.watch(all, Set(mounts.compactMap { path in
            var st = stat()
            return lstat(path, &st) == 0 ? st.st_dev : nil
        } + [state.tree.home]))
        defer { state.mounts = mounts }
        return mounts.union(state.mounts)
    }

    /// Leaves out what isn't in use any more, unless a scan is still adding to it.
    private func tidy() {
        guard let old = state?.size, state!.tree.size > 2 * old + 1 << 24, isKnownUniquelyReferenced(&state!.tree) else { return }
        state!.tree = state!.tree.compacted()
        state!.size = state!.tree.size
    }

    // MARK: Saving

    private var file: URL { storage.appendingPathComponent("folders.index") }

    private struct Saved: Codable {
        var version = 1
        var home: String
        var filled: Date?
        var history: String
        var event: FSEventStreamEventId
        var tree: FolderTree.Saved
    }

    /// Saves what is known for the next launch.
    public func save() {
        // Don't hold up quitting for a scan that is about to start.
        guard lock.lock(before: Date() + 1) else { return }
        defer { lock.unlock() }
        // The less has changed by the next launch, the sooner that is up to date.
        if isOn, var old = state, old.watch != nil {
            if let changes = changes(for: &old, timeout: .seconds(1)) {
                old.tree.mark(changes)
                state = old
            } else {
                // It may have told some of the changes already. A new one tells all of them again.
                state?.watch = nil
            }
        }
        tidy()
        guard isOn, let state, !state.tree.isEmpty else { return }
        // It lists the names of folders and large files, so only for this user.
        let new = file.appendingPathExtension("new")
        guard FileManager.default.createFile(atPath: new.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let output = try? FileHandle(forWritingTo: new) else { return }
        var isDone = false
        state.tree.save { tree, nodes, bytes in
            let saved = Saved(home: folders[0].path, filled: state.filled, history: state.history, event: state.event, tree: tree)
            guard let start = try? PropertyListEncoder().encode(saved) else { return }
            var hash = SHA256()
            func write(_ part: UnsafeRawBufferPointer) throws {
                hash.update(bufferPointer: part)
                try output.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: part.baseAddress!), count: part.count, deallocator: .none))
            }
            do {
                try withUnsafeBytes(of: start.count) { try write($0) }
                try start.withUnsafeBytes { try write($0) }
                try write(nodes)
                try write(bytes)
                try output.write(contentsOf: Data(hash.finalize()))
                try output.close()
                isDone = true
            } catch {}
        }
        if !isDone || rename(new.path, file.path) != 0 { try? FileManager.default.removeItem(at: new) }
    }

    private func load() -> State? {
        let length = MemoryLayout<Int>.size
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped), data.count > length + SHA256.byteCount, let (home, _) = disk() else { return nil }
        let content = data.dropLast(SHA256.byteCount)
        guard SHA256.hash(data: content) == data.suffix(SHA256.byteCount) else { return nil }
        let start = data.withUnsafeBytes { $0.loadUnaligned(as: Int.self) }, rest = content.dropFirst(length)
        guard start >= 0, start <= rest.count, let saved = try? PropertyListDecoder().decode(Saved.self, from: Data(rest.prefix(start))),
              saved.version == 1, saved.home == folders[0].path,
              let tree = FolderTree(home: home, saved: saved.tree, rest: rest.dropFirst(start)) else { return nil }
        return State(tree: tree, filled: saved.filled, history: saved.history, event: saved.event, size: tree.size)
    }
}
