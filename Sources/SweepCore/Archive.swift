import Foundation
import Darwin

public enum SevenZip {
    public static var executable: URL? {
        ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz", "/opt/local/bin/7zz",
         "/opt/homebrew/bin/7z", "/usr/local/bin/7z", "/opt/local/bin/7z"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    public struct Result: Sendable {
        public let url: URL
        public let internalPath: String
        public let originalBytes: Int64
        public let archiveBytes: Int64
    }

    public enum Phase: Sendable { case measuring, compressing, verifying }

    /// One choice per starting component. The selected source is always the only input.
    public static func paths(for source: URL) -> [String] {
        let parts = source.standardizedFileURL.pathComponents.dropFirst()
        return parts.indices.reversed().map { parts[$0...].joined(separator: "/") }
    }

    public static func create(source: URL, directory: URL, includingParents: Int = 0,
                              update: @escaping @Sendable (Phase, Int) -> Void = { _, _ in }) async throws -> Result {
        guard let executable else { throw SweepError("Install 7-Zip with brew install sevenzip, then try again.") }
        let fm = FileManager.default
        let source = source.standardizedFileURL
        let choices = paths(for: source)
        guard choices.indices.contains(includingParents) else {
            throw SweepError("Choose where the path should start in the archive.")
        }
        let internalPath = choices[includingParents]
        var parent = source.deletingLastPathComponent()
        for _ in 0..<includingParents { parent.deleteLastPathComponent() }
        let directory = directory.standardizedFileURL.resolvingSymlinksInPath()
        let attributes = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isSymbolicLink != true, attributes.isDirectory == true || attributes.isRegularFile == true,
              source.path != "/", !NeverTouch.shared.isExcluded(source.path),
              !NeverTouch.shared.isExcluded(source.resolvingSymlinksInPath().path) else {
            throw SweepError("Choose a file or folder that isn’t protected, a symbolic link or a drive.")
        }
        if attributes.isDirectory == true {
            let root = source.resolvingSymlinksInPath()
            var relation: FileManager.URLRelationship = .other
            try fm.getRelationship(&relation, ofDirectoryAt: root, toItemAt: directory)
            guard relation == .other else { throw SweepError("Choose a destination outside the project.") }
        }
        let output = directory.appendingPathComponent(source.lastPathComponent + ".7z")
        guard !NeverTouch.shared.isExcluded(output.path) else {
            throw SweepError("Choose a destination that isn’t on the Never Touch list.")
        }
        guard !fm.fileExists(atPath: output.path) else {
            throw SweepError("An archive with this name already exists. Choose another folder or rename the existing archive.")
        }
        try Task.checkCancellation()
        update(.measuring, 0)
        let original = FS.size(of: source, cancelled: { Task.isCancelled })
        try Task.checkCancellation()
        let temp = directory.appendingPathComponent(".sweep-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let staged = temp.appendingPathComponent("project.7z")
        try await run(executable, in: parent, arguments: ["a", "-t7z", "-mx=9", "-m0=lzma2", "-ms=on", "-snl", "-spd", "--", staged.path, internalPath], phase: .compressing, update: update)
        try await run(executable, in: parent, arguments: ["t", "-spd", "--", staged.path], phase: .verifying, update: update)
        try Task.checkCancellation()
        let bytes = FS.size(of: staged)
        // Publish only after a successful integrity test, without replacing a concurrent save.
        guard renamex_np(staged.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw SweepError("Check that you can save to this folder and the archive name is available.")
        }
        return Result(url: output, internalPath: internalPath, originalBytes: original, archiveBytes: bytes)
    }

    private static func run(_ tool: URL, in parent: URL, arguments: [String], phase: Phase,
                            update: @escaping @Sendable (Phase, Int) -> Void) async throws {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = tool
        process.currentDirectoryURL = parent
        process.arguments = [arguments[0], "-bso0", "-bsp1", "-bse0"] + arguments.dropFirst()
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        update(phase, 0)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = String(decoding: handle.availableData, as: UTF8.self)
            if let end = chunk.lastIndex(of: "%"),
               let percent = Int(chunk[..<end].suffix(3).trimmingCharacters(in: .whitespaces)) {
                update(phase, min(100, max(0, percent)))
            }
        }
        defer { pipe.fileHandleForReading.readabilityHandler = nil }
        try process.run()
        do {
            while process.isRunning { try await Task.sleep(for: .milliseconds(125)) }
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            let reason = phase == .verifying ? "Archive verification failed." :
                (process.terminationStatus == 1 ? "7-Zip couldn’t include every item." : "Check that you have enough free space and permission to read the files.")
            throw SweepError(reason + " No archive was saved.")
        }
    }
}
