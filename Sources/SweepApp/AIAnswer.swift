import SwiftUI
import SweepCore

/// A structured queue review: one line per item, tagged by risk.
struct AIVerdict: Equatable {
    enum Risk: String { case high, medium, low }
    struct Item: Equatable { let number: Int; let risk: Risk; let note: String }
    let summary: String
    let items: [Item]

    /// Accepts the JSON the prompt asks for, tolerating code fences or text around it.
    static func parse(_ text: String) -> AIVerdict? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let object = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any],
              let list = object["items"] as? [[String: Any]] else { return nil }
        let items: [Item] = list.compactMap { entry in
            guard let n = (entry["item"] as? Int) ?? Int("\(entry["item"] ?? "")".filter(\.isNumber)),
                  let note = entry["note"] as? String, !note.isEmpty else { return nil }
            let risk = Risk(rawValue: "\(entry["risk"] ?? "")".lowercased()) ?? .medium
            return Item(number: n, risk: risk, note: plain(note))
        }
        guard !items.isEmpty else { return nil }
        let order: [Risk: Int] = [.high: 0, .medium: 1, .low: 2]
        return AIVerdict(summary: plain(object["summary"] as? String ?? ""),
                         items: items.sorted { (order[$0.risk]!, $0.number) < (order[$1.risk]!, $1.number) })
    }

    /// Drops markdown markers a model adds anyway.
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AIVerdictView: View {
    let verdict: AIVerdict
    let findings: [QueueFinding]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !verdict.summary.isEmpty {
                Text(verdict.summary).font(uiFont(13, .medium)).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                ForEach(Array(verdict.items.enumerated()), id: \.offset) { index, item in
                    if index > 0 { Divider() }
                    row(item)
                }
            }
        }
    }

    private func row(_ item: AIVerdict.Item) -> some View {
        let finding = findings.indices.contains(item.number - 1) ? findings[item.number - 1] : nil
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(item.risk.rawValue.uppercased())
                .font(mono(9.5, .semibold)).foregroundStyle(color(item.risk))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(color(item.risk).opacity(0.14), in: Capsule())
                .frame(width: 58, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(finding?.target.url.lastPathComponent ?? "Item \(item.number)")
                        .font(uiFont(13, .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let finding { Text(FS.format(finding.target.bytes)).font(mono(11)).foregroundStyle(Theme.text2) }
                }
                Text(item.note).foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 8)
    }

    private func color(_ risk: AIVerdict.Risk) -> Color {
        switch risk {
        case .high: Theme.danger
        case .medium: Theme.review
        case .low: Theme.safe
        }
    }
}

/// Shows model text with light markdown (bold, code, bullets, headings) rendered instead of printed.
struct AIText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                switch line {
                case .heading(let s):
                    Text(Self.inline(s)).font(uiFont(13, .semibold)).padding(.top, 4)
                case .bullet(let s):
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("•").foregroundStyle(Theme.text3)
                        Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
                    }
                case .body(let s):
                    Text(Self.inline(s)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }.textSelection(.enabled)
    }

    enum Line { case heading(String), bullet(String), body(String) }

    var lines: [Line] {
        text.split(separator: "\n").compactMap { raw in
            var s = raw.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty else { return nil }
            if s.hasPrefix("#") { return .heading(s.trimmingCharacters(in: CharacterSet(charactersIn: "# "))) }
            for marker in ["* ", "- ", "• "] where s.hasPrefix(marker) {
                return .bullet(String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
            if s.hasPrefix("**") && (s.hasSuffix("**") || s.hasSuffix("**:") || s.hasSuffix(":**")) {
                s = s.replacingOccurrences(of: "**", with: "")
                return .heading(s.hasSuffix(":") ? String(s.dropLast()) : s)
            }
            return .body(s)
        }
    }

    static func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}
