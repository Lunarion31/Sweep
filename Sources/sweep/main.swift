import Foundation
import SweepCore

let help = """
sweep: free up space on your Mac, safely.

USAGE
  sweep scan [--all] [--items] [--json]     List what can be cleaned. Changes nothing.
  sweep clean [IDs...] [--dry-run] [-y] [--json]
                                             Move items to the Trash. With no IDs, only
                                             "safe" categories are cleaned. "review"
                                             categories are cleaned only when named.
  sweep history [--json]                     Recently removed items.
  sweep putback <N...|last>                  Restore history items (N from `sweep history`).
  sweep status                               Disk, memory and permission status.
  sweep help

EXIT CODES
  0 done · 1 nothing could be removed · 2 wrong usage
"""

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ names: String...) -> Bool {
    let hit = args.contains { names.contains($0) }
    args.removeAll { names.contains($0) }
    return hit
}
let json = flag("--json")
let all = flag("--all")
let showItems = flag("--items")
let dryRun = flag("--dry-run", "-n")
let yes = flag("-y", "--yes")
let command = args.first ?? "help"
let rest = Array(args.dropFirst())

func printJSON(_ obj: Any) {
    let data = try! JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
    print(String(data: data, encoding: .utf8)!)
}
func pad(_ s: String, _ n: Int) -> String { s.count >= n ? s : s + String(repeating: " ", count: n - s.count) }
func lpad(_ s: String, _ n: Int) -> String { s.count >= n ? s : String(repeating: " ", count: n - s.count) + s }
func fail(_ msg: String, _ code: Int32 = 2) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(code)
}

switch command {
case "scan":
    let cats = Scanner.scan().filter { all || $0.total > 0 || $0.noAccess }
    if json {
        printJSON(cats.map { c -> [String: Any] in
            var d: [String: Any] = ["id": c.id, "name": c.name, "safety": c.safety.rawValue, "bytes": c.total,
                                    "count": c.items.count, "why": c.why, "noAccess": c.noAccess]
            if showItems { d["items"] = c.items.map { ["path": $0.path, "bytes": $0.size] } }
            return d
        })
    } else {
        print(pad("ID", 20) + pad("SAFETY", 8) + lpad("SIZE", 10) + "  NAME")
        for c in cats {
            let size = c.noAccess && c.total == 0 ? "no access" : FS.format(c.total)
            print(pad(c.id, 20) + pad(c.safety.rawValue, 8) + lpad(size, 10) + "  " + c.name)
            if showItems { for i in c.items { print("    " + lpad(FS.format(i.size), 10) + "  " + i.path) } }
        }
        let total = cats.reduce(0) { $0 + $1.total }
        let safe = cats.filter { $0.safety == .safe }.reduce(0) { $0 + $1.total }
        print("\nTotal \(FS.format(total)), of which \(FS.format(safe)) is safe. Run `sweep clean` to move the safe part to the Trash.")
        print("Sizes are space on disk. Emptying the Trash can free less when files are cloned, hard-linked elsewhere or kept in snapshots.")
    }

case "clean":
    let known = Set(Scanner.categoryIDs)
    if let bad = rest.first(where: { !known.contains($0) }) { fail("Unknown category '\(bad)'. Known: \(Scanner.categoryIDs.joined(separator: ", "))") }
    let cats = Scanner.scan().filter { rest.isEmpty ? $0.safety == .safe : rest.contains($0.id) }
    let items = cats.flatMap(\.items)
    let total = items.reduce(0) { $0 + $1.size }
    if items.isEmpty {
        if json { printJSON(["freedBytes": 0, "removed": 0, "failed": 0]) } else { print("Nothing to clean.") }
        exit(1)
    }
    if !json {
        for c in cats where c.total > 0 { print(lpad(FS.format(c.total), 10) + "  " + c.name) }
    }
    if !dryRun && !yes {
        print("Move \(items.count) items (\(FS.format(total))) to the Trash? [y/N] ", terminator: "")
        guard let a = readLine()?.lowercased(), a == "y" || a == "yes" else { print("Cancelled."); exit(0) }
    }
    let r = Remover.trash(items.map { ($0.path, $0.size) }, source: "Command line", dryRun: dryRun)
    if json {
        printJSON(["dryRun": dryRun, "freedBytes": r.freed, "removed": r.removed.count,
                   "failed": r.failed.map { ["path": $0.path, "reason": $0.reason] }])
    } else {
        print(dryRun ? "Dry run: would move \(FS.format(r.freed)) on disk (\(r.removed.count) items)."
                     : "Moved \(r.removed.count) items (\(FS.format(r.freed))) to the Trash. Undo with `sweep putback last`.")
        if !r.failed.isEmpty { print("\(r.failed.count) items could not be moved (in use or no permission).") }
    }
    exit(r.removed.isEmpty ? 1 : 0)

case "history":
    let h = History.load()
    if json {
        let f = ISO8601DateFormatter()
        printJSON(h.enumerated().map { ["n": $0.offset + 1, "path": $0.element.originalPath, "bytes": $0.element.size,
                                         "date": f.string(from: $0.element.date), "source": $0.element.source] })
    } else if h.isEmpty {
        print("Nothing removed yet.")
    } else {
        let df = DateFormatter(); df.dateStyle = .short; df.timeStyle = .short
        for (i, e) in h.enumerated() {
            print(lpad("\(i + 1)", 4) + "  " + pad(df.string(from: e.date), 18) + lpad(FS.format(e.size), 10) + "  " + e.originalPath)
        }
    }

case "putback":
    let h = History.load()
    guard !h.isEmpty else { fail("History is empty.", 1) }
    var targets: [HistoryEntry] = []
    if rest == ["last"] {
        // Everything removed within 2 seconds of the most recent removal = the last batch.
        targets = h.filter { abs($0.date.timeIntervalSince(h[0].date)) < 2 }
    } else {
        for s in rest {
            guard let n = Int(s), n >= 1, n <= h.count else { fail("Not a history number: \(s)") }
            targets.append(h[n - 1])
        }
    }
    guard !targets.isEmpty else { fail("Usage: sweep putback <N...|last>") }
    var ok = 0
    for e in targets {
        do { try Remover.putBack(e); ok += 1 } catch { print("✗ \(e.name): \(error.localizedDescription)") }
    }
    print("Put back \(ok) of \(targets.count) items.")
    exit(ok > 0 ? 0 : 1)

case "status":
    let d = DiskInfo.current(), m = MemoryInfo.current()
    print("Disk:              \(FS.format(d.free)) free of \(FS.format(d.total)) (\(d.name))")
    print("Memory:            \(FS.format(Int64(m.used))) used of \(FS.format(Int64(m.total)))")
    print("Full Disk Access:  \(Permissions.hasFullDiskAccess ? "yes" : "no (some categories will show 'no access')")")

case "help", "-h", "--help":
    print(help)

default:
    fail("Unknown command '\(command)'.\n\n" + help)
}
