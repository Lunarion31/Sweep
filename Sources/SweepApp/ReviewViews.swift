import SwiftUI
import SweepCore
import QuickLook

struct SmartSettings: View {
    @AppStorage("reviewProvider") private var provider: ReviewProvider = .openRouter
    @AppStorage("smartRemovals") private var enabled = true
    @AppStorage("nvidiaReviews") private var cloud = false
    @State private var input = ""
    @State private var saved = false
    @State private var issue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingHeader(icon: "sparkle.magnifyingglass", title: "Smart Removals",
                          detail: "Check for game saves, backups and other files you may want to keep before moving them to the Trash.") {
                Toggle("Smart Removals", isOn: $enabled).labelsHidden()
            }
            if enabled {
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ask an AI").font(uiFont(13, .semibold))
                        Text("Get a second opinion through \(provider.rawValue). Nothing is sent until you click Ask an AI.")
                            .foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Toggle("Ask an AI", isOn: $cloud).labelsHidden()
                }
                if cloud {
                    Picker("Provider", selection: $provider) {
                        ForEach(ReviewProvider.allCases, id: \.self) { choice in
                            Text(choice.rawValue).tag(choice)
                        }
                    }
                    .onChange(of: provider) { _, _ in
                        input = ""
                        issue = nil
                        saved = false
                        do { saved = try ReviewKey.read(provider) != nil } catch { issue = error.localizedDescription }
                    }
                    HStack {
                        SecureField(saved ? "Replace API key" : "\(provider.rawValue) API key", text: $input)
                            .textFieldStyle(.roundedBorder)
                        Button(saved ? "Replace" : "Save key") {
                            do {
                                try ReviewKey.save(input, for: provider)
                                input = ""
                                saved = true
                                issue = nil
                            } catch { issue = error.localizedDescription }
                        }.disabled(input.isEmpty)
                        Link("Get API key ↗", destination: provider.keysPage)
                    }
                    Text("You can preview what you’ll share. File contents and full paths stay on your Mac.")
                        .foregroundStyle(Theme.text2)
                }
                }
                .padding(.leading, SettingHeader<EmptyView>.indent)
            }
            if saved {
                HStack {
                    Label("API key saved in Keychain", systemImage: "key.fill").foregroundStyle(Theme.safe).padding(.leading, SettingHeader<EmptyView>.indent)
                    Spacer()
                    Button("Remove key") {
                        do {
                            try ReviewKey.remove(provider)
                            saved = false
                            cloud = false
                            input = ""
                            issue = nil
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(.sweep(.plain)).foregroundStyle(Theme.danger)
                }
            }
            if let issue { Text(issue).foregroundStyle(Theme.review) }
        }
        .font(uiFont(12)).toggleStyle(.switch).settingsCard()
        .onAppear {
            do { saved = try ReviewKey.read(provider) != nil } catch { issue = error.localizedDescription }
        }
        .onChange(of: cloud) { _, _ in input = "" }
        .onChange(of: enabled) { _, _ in input = "" }
    }
}

struct ReviewButton: View {
    let file: FoundFile
    var duplicate = false
    var compact = false
    @AppStorage("smartRemovals") private var enabled = true
    @State private var showing = false

    var body: some View {
        if enabled {
            Button("Review", systemImage: "sparkle.magnifyingglass") { showing = true }
                .buttonStyle(.sweep(size: .small, fill: !compact)).accessibilityLabel("Review " + file.name)
                .sheet(isPresented: $showing) {
                    ReviewSheet(file: file, duplicate: duplicate, context: FileContext(file: file, duplicate: duplicate))
                }
        }
    }
}

private struct ReviewSheet: View {
    @AppStorage("reviewProvider") private var provider: ReviewProvider = .openRouter
    let file: FoundFile
    let duplicate: Bool
    let context: FileContext
    @Environment(\.dismiss) private var dismiss
    @AppStorage("nvidiaReviews") private var cloud = false
    @State private var includeName = false
    @State private var preview: URL?
    @State private var result: String?
    @State private var issue: String?
    @State private var job: Task<Void, Never>?

    private var facts: String {
        context.facts + (includeName ? "\nName: " + file.name : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(nsImage: fileIcon(file.path)).resizable().frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name).font(uiFont(16, .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(file.folder).font(mono(11)).foregroundStyle(Theme.text2).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(FS.format(file.size)).font(mono(12))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(context.kind, systemImage: "magnifyingglass").font(uiFont(14, .semibold))
                            .foregroundStyle(Theme.accent)
                        Text(context.caution)
                        if duplicate {
                            Text("Keep the copy your projects link to, or those links may break.").foregroundStyle(Theme.review)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).card()
                    if cloud {
                        Text("What the AI will receive").font(uiFont(13, .semibold))
                        Text(verbatim: facts).font(mono(11)).foregroundStyle(Theme.text2).textSelection(.enabled)
                        Toggle("Include the file name", isOn: $includeName)
                            .disabled(job != nil)
                            .onChange(of: includeName) { _, _ in result = nil; issue = nil }
                        if let result {
                            Text("The AI’s suggestion may be wrong. Check the file first.").foregroundStyle(Theme.review)
                            AIText(text: result)
                        } else if job != nil {
                            HStack { ProgressView().controlSize(.small); Text("Reviewing metadata…") }
                        } else {
                            Button("Ask \(provider.rawValue)", systemImage: "sparkles", action: ask).buttonStyle(.sweep(.primary))
                        }
                        if let issue { Text(issue).foregroundStyle(Theme.review) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
            }.scrollBounceBehavior(.basedOnSize)
            HStack {
                Button("Quick Look") { preview = URL(fileURLWithPath: file.path) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)]) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(uiFont(13)).padding(22).frame(width: 480, height: cloud ? 490 : 330)
        .background(Theme.bg).sweepControls().quickLookPreview($preview)
        .onDisappear { job?.cancel() }
    }

    private func ask() {
        issue = nil
        let payload = facts
        job = Task {
            defer { job = nil }
            do {
                result = try await AIReview.review(facts: payload, path: file.path, provider: provider)
            } catch {
                issue = (error as? ReviewError ?? .unavailable).localizedDescription
            }
        }
    }
}
