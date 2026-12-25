import SwiftUI
import SweepCore

struct QueueReviewSheet: View {
    @AppStorage("reviewProvider") private var provider: ReviewProvider = .openRouter
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss
    @AppStorage("nvidiaReviews") private var cloud = false
    @State private var findings: [QueueFinding]?
    @State private var reviewed: [ReviewTarget] = []
    @State private var acknowledged = false
    @State private var includeNames = false
    @State private var answer: String?
    @State private var issue: String?
    @State private var asking = false
    @State private var expanded = false

    private var targets: [ReviewTarget] {
        state.cleanupSelection.map { ReviewTarget(path: $0.0, bytes: $0.1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Review before Trash", systemImage: "sparkle.magnifyingglass").font(uiFont(20, .semibold))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let findings, reviewed == targets {
                let warnings = findings.filter(\.needsAttention).count
                HStack {
                    Text("\(findings.count) selected · \(FS.format(state.selectedTotal))")
                    Spacer()
                    if warnings > 0 {
                        Label(warnings == 1 ? "1 needs attention" : "\(warnings) need attention", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.review)
                    }
                }.font(uiFont(13, .medium))
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if cloud {
                            aiPanel(findings)
                        }
                        Text("These warnings are based on file names and locations. Some saves may be missed, so check your backups before continuing.")
                            .foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                        LazyVStack(spacing: 10) {
                            ForEach(Array(findings.enumerated()), id: \.element.id) { index, finding in
                                row(finding, number: index + 1)
                            }
                        }
                    }.padding(.trailing, 6)
                }
                Divider()
                if warnings > 0 {
                    Toggle("I’ve reviewed the flagged items and want to move them to the Trash.", isOn: $acknowledged)
                        .toggleStyle(.checkbox)
                }
                HStack {
                    if !state.selected.isEmpty {
                        Text("Includes checked items from Clean Up").foregroundStyle(Theme.text2)
                    }
                    Spacer()
                    HoldButton(title: "Hold to move to Trash", width: 260,
                               disabled: asking || state.busy || state.scanning || findings.isEmpty || (warnings > 0 && !acknowledged)) {
                        guard !asking, !state.busy, !state.scanning, reviewed == targets,
                              warnings == 0 || acknowledged else { return }
                        state.cleanSelected()
                        dismiss()
                    }.id(reviewed)
                }
            } else {
                ProgressView("Looking for saves, backups and app data…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(uiFont(12)).padding(22).frame(width: 620, height: 540).background(Theme.bg).sweepControls()
        .task(id: targets) {
            let snapshot = targets
            guard !snapshot.isEmpty else { dismiss(); return }
            guard reviewed != snapshot else { return }
            invalidate()
            findings = nil
            guard let result = try? await QueueFinding.scan(snapshot), !Task.isCancelled, snapshot == targets else { return }
            reviewed = snapshot
            findings = result
        }
        .task(id: asking) {
            guard asking, let findings, cloud, reviewed == targets else { return }
            let snapshot = reviewed
            do {
                let text = try await AIReview.reviewQueue(findings, names: includeNames, provider: provider)
                guard !Task.isCancelled, snapshot == targets else { return }
                answer = text
            } catch {
                guard !Task.isCancelled, snapshot == targets else { return }
                issue = (error as? ReviewError ?? .unavailable).localizedDescription
            }
            asking = false
        }
    }

    private func invalidate() {
        asking = false
        acknowledged = false
        answer = nil
        issue = nil
    }

    private func aiPanel(_ items: [QueueFinding]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI review via \(provider.rawValue)", systemImage: "sparkles").font(uiFont(13, .semibold))
                Spacer()
                if asking {
                    ProgressView().controlSize(.small)
                    Button("Stop") { asking = false }
                } else if answer == nil {
                    Button("Ask \(provider.rawValue)", systemImage: "sparkles") {
                        issue = nil
                        expanded = false
                        acknowledged = false
                        asking = true
                    }.buttonStyle(.sweep(.primary))
                }
            }
            if let answer {
                if let verdict = AIVerdict.parse(answer) {
                    AIVerdictView(verdict: verdict, findings: items)
                } else {
                    AIText(text: answer)
                }
                Text("The AI may miss something. Review the items below before continuing.").foregroundStyle(Theme.review)
            } else {
                Text("The AI receives each item’s category, size, type and warnings when you ask. File contents, full paths and names inside folders stay on your Mac.")
                    .foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
            }
            if let issue { Text(issue).foregroundStyle(Theme.review) }
            Toggle("Include selected file and folder names", isOn: $includeNames)
                .disabled(asking).onChange(of: includeNames) { invalidate() }
            DisclosureGroup("Preview what the AI will receive", isExpanded: $expanded) {
                Text(verbatim: QueueFinding.payload(items, names: includeNames))
                    .font(mono(11)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.card(padding: 14)
    }

    private func row(_ item: QueueFinding, number: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("#\(number)  " + item.target.url.lastPathComponent).font(uiFont(14, .semibold))
                    .lineLimit(1).truncationMode(.middle).help(item.id)
                Spacer()
                Text(FS.format(item.target.bytes)).font(mono(11))
                Button("Keep") {
                    guard reviewed == targets else { return }
                    state.selected.remove(item.id)
                    state.queue.remove(item.id)
                    invalidate()
                    self.findings?.removeAll { $0.id == item.id }
                    reviewed.removeAll { $0.path == item.id }
                    if reviewed.isEmpty { dismiss() }
                }.disabled(asking).help("Keep this item and everything inside it")
            }
            Text(item.risk.title).font(uiFont(12, .semibold))
                .foregroundStyle(item.needsAttention ? Theme.review : Theme.text2)
            Text(item.risk.guidance).fixedSize(horizontal: false, vertical: true)
            if let managed = ManagedInstall.identify(item.id) {
                HStack {
                    Text("\(managed.launcher.name) manages this. Uninstalling there keeps its library in sync.")
                        .foregroundStyle(Theme.review).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    LauncherButton(install: managed)
                }
            }
            if item.incomplete {
                Text("Some items couldn’t be checked. The scan may have reached its limit of 50,000 entries.").foregroundStyle(Theme.review)
            }
            let location = item.evidence ?? item.target.url
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([location])
            } label: {
                Label(shortPath(location.path), systemImage: "magnifyingglass")
                    .font(mono(11)).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.sweep(.plain)).foregroundStyle(Theme.accent).help("Reveal in Finder · " + location.path)
        }.card(padding: 14)
    }
}
