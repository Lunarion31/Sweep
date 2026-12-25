import Foundation

public enum LocalSnapshots {
    public struct Snapshot: Identifiable, Equatable, Sendable {
        public var id: String { name }
        public let name: String
        public let date: Date?
    }

    public enum ThinResult: Equatable, Sendable {
        case thinned(removed: Int, remaining: [Snapshot])
        case changed([Snapshot])
        case unverified
    }

    struct Output {
        var status: Int32
        var text: String
        var error: String
    }

    typealias Runner = ([String]) throws -> Output

    public static let volume = "/"
    public static let requestedBytes: Int64 = 1 << 30
    public static let urgency = 3
    static let namePrefix = "com.apple.TimeMachine"

    public static func list() throws -> [Snapshot] { try list(run: tmutil) }
    public static func thin(confirmed: [Snapshot]) throws -> ThinResult { try thin(confirmed: confirmed, run: tmutil) }

    static func list(run: Runner) throws -> [Snapshot] {
        parse(try checked(run(["listlocalsnapshots", volume]), fallback: "Time Machine snapshots couldn’t be read"))
    }

    static func thin(confirmed: [Snapshot], run: Runner) throws -> ThinResult {
        let before = try list(run: run)
        guard !before.isEmpty else { return .thinned(removed: 0, remaining: []) }
        guard Set(before.map(\.name)).isSubset(of: confirmed.map(\.name)) else { return .changed(before) }
        _ = try checked(run(["thinlocalsnapshots", volume, String(requestedBytes), String(urgency)]),
                        fallback: "Time Machine snapshots couldn’t be thinned")
        guard let after = try? list(run: run) else { return .unverified }
        let kept = Set(after.map(\.name))
        return .thinned(removed: before.filter { !kept.contains($0.name) }.count, remaining: after)
    }

    static func parse(_ text: String) -> [Snapshot] {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix(namePrefix) }
            .map { name in
                let stamp = name.dropFirst(namePrefix.count + 1).prefix { $0 != "." }
                return Snapshot(name: name, date: formatter.date(from: String(stamp)))
            }
    }

    private static func checked(_ output: Output, fallback: String) throws -> String {
        guard output.status == 0 else {
            let reason = output.error.trimmingCharacters(in: .whitespacesAndNewlines)
            throw SweepError(reason.isEmpty ? fallback : "\(fallback): \(reason)")
        }
        return output.text
    }

    private static func tmutil(_ arguments: [String]) throws -> Output {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
        tool.arguments = arguments
        let output = Pipe(), errors = Pipe()
        tool.standardOutput = output
        tool.standardError = errors
        try tool.run()
        let text = output.fileHandleForReading.readDataToEndOfFile()
        let error = errors.fileHandleForReading.readDataToEndOfFile()
        tool.waitUntilExit()
        return Output(status: tool.terminationStatus, text: String(decoding: text, as: UTF8.self),
                      error: String(decoding: error, as: UTF8.self))
    }
}
