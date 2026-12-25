import CoreServices
import Foundation

let slash = CChar(UInt8(ascii: "/")), dot = CChar(UInt8(ascii: "."))

/// What macOS knows about changes to files, without looking at the files.
struct FileChanges {
    /// Folders in which something changed.
    var folders: Set<RawPath> = []
    /// Folders that may hold something else entirely, such as after a rename.
    var replaced: Set<RawPath> = []

    static var now: FSEventStreamEventId { FSEventsGetCurrentEventId() }

    /// Changes when the history of a disk starts over.
    static func history(of device: dev_t) -> String? {
        FSEventsCopyUUIDForDevice(device).flatMap { CFUUIDCreateString(nil, $0) as String? }
    }

    /// Folders with files that are open for writing. macOS reports a change only once the file is closed.
    static func foldersBeingWritten() -> Set<RawPath> {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        var folders: Set<RawPath> = []
        for pid in pids.prefix(max(0, count)) {
            let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard size > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / stride + 32)
            let used = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))) / stride
            for file in files.prefix(max(0, used)) where file.proc_fdtype == PROX_FDTYPE_VNODE {
                var info = vnode_fdinfowithpath()
                let length = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, length) == length,
                      info.pfi.fi_openflags & 2 != 0 else { continue }  // FWRITE
                withUnsafeBytes(of: &info.pvip.vip_path) { bytes in
                    let path = bytes.bindMemory(to: CChar.self).prefix { $0 != 0 }
                    if let end = path.lastIndex(of: slash) { folders.insert(Array(path[..<end])) }
                }
            }
        }
        return folders
    }

    /// Follows the changes in some folders.
    ///
    /// Each of them has to be named: macOS leaves things out for someone who asks about the whole disk.
    /// For disks other than the one macOS runs from, it only knows changes from here on.
    final class Watch: @unchecked Sendable {
        private let stream: FSEventStreamRef
        private let listener: Listener
        private let queue = DispatchQueue(label: "sweep.changes")
        private let marker: URL
        /// Whether macOS has stopped to answer.
        private(set) var isBroken = false

        /// Starts with what changed since `event`. Calls `onMany` when there is a lot of news.
        init?(_ folders: [URL], since event: FSEventStreamEventId, marker: URL, onMany: @escaping () -> Void) {
            self.marker = marker
            listener = Listener(onMany)
            var context = FSEventStreamContext()
            context.info = Unmanaged.passUnretained(listener).toOpaque()
            // `news` doesn't wait for the latency. It keeps the app asleep in between.
            guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
                let listener = Unmanaged<Listener>.fromOpaque(info!).takeUnretainedValue()
                let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
                for i in 0..<count { listener.add(paths[i], Int(flags[i])) }
            }, &context, (folders + [marker]).map(\.path) as CFArray, event, 10, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents)) else { return nil }
            self.stream = stream
            FSEventStreamSetDispatchQueue(stream, queue)
            isBroken = !FSEventStreamStart(stream)
        }

        deinit {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            queue.sync {}
            FSEventStreamRelease(stream)
        }

        /// Everything since the last call. Nil if that isn't known for sure.
        ///
        /// Changes arrive a little late, so this makes one itself and waits until that has arrived.
        func news(timeout: Duration = .seconds(15)) -> FileChanges? {
            let file = marker.appendingPathComponent(".changes-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            guard !isBroken, (try? Data().write(to: file)) != nil else { isBroken = true; return nil }
            let name = RawPath(file.lastPathComponent), start = ContinuousClock.now
            while start.duration(to: .now) < timeout {
                FSEventStreamFlushSync(stream)
                if let (news, isComplete) = queue.sync(execute: { listener.take(after: name) }) { return isComplete ? news : nil }
                usleep(5000)
            }
            isBroken = true
            return nil
        }
    }

    private final class Listener {
        private let onMany: () -> Void
        private var changes = FileChanges()
        private var markers: Set<RawPath> = []
        private var isComplete = true, hasHistory = false

        init(_ onMany: @escaping () -> Void) { self.onMany = onMany }

        func take(after marker: RawPath) -> (FileChanges, isComplete: Bool)? {
            guard hasHistory && markers.contains(marker) else { return nil }
            defer { changes = FileChanges(); markers = [] }
            return (changes, isComplete)
        }

        func add(_ name: UnsafePointer<CChar>, _ flags: Int) {
            func has(_ flag: Int) -> Bool { flags & flag != 0 }
            if has(kFSEventStreamEventFlagHistoryDone) { hasHistory = true; return }
            var path = RawPath(name)
            if path.count > 1, path.last == slash { path.removeLast() }
            if has(kFSEventStreamEventFlagEventIdsWrapped) || path.count == 1 { isComplete = false }
            if has(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount) {
                changes.replaced.insert(path)
            }
            if has(kFSEventStreamEventFlagItemIsDir) {
                if has(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved) {
                    changes.replaced.insert(path)
                } else {
                    changes.folders.insert(path)
                }
            }
            guard let end = path.lastIndex(of: slash) else { return }
            if path[(end + 1)...].starts(with: Self.markerStart) { markers.insert(Array(path[(end + 1)...])) }
            if changes.folders.insert(Array(path[..<end])).inserted && changes.folders.count == 50_000 { onMany() }
        }

        private static let markerStart = RawPath(".changes-")
    }
}
