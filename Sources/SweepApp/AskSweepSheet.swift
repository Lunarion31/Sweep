import SwiftUI
import SweepCore

struct AskSweepSheet: View {
    @AppStorage("reviewProvider") private var provider: ReviewProvider = .openRouter
    let entry: FolderEntry
    @Environment(\.dismiss) private var dismiss
    @AppStorage("smartRemovals") private var enabled = true
    @AppStorage("nvidiaReviews") private var cloud = false
    @State private var outline: ItemOutline?
    @State private var issue: String?
    @State private var answer: String?
    @State private var sending = false
    @State private var settings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Ask Sweep", systemImage: "sparkles").font(uiFont(21, .semibold))
                Spacer()
                Button(answer == nil ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Label(entry.name, systemImage: entry.isDirectory ? "folder.fill" : "doc.fill")
                .font(uiFont(15, .semibold)).lineLimit(1).truncationMode(.middle)
            if let answer {
                ScrollView {
                    AIText(text: answer).font(uiFont(14)).lineSpacing(4)
                        .environment(\.openURL, OpenURLAction { _ in .discarded })
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.card()
                Text("Sweep uses names and file types only. It can make mistakes.").foregroundStyle(Theme.text2)
            } else if let outline {
                Text("Review what you’ll share with \(provider.rawValue) and the model provider. Names can reveal private information. File contents and full paths stay on your Mac.")
                    .foregroundStyle(Theme.text2).fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(verbatim: outline.facts).font(mono(12)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.card(padding: 12)
                HStack {
                    Button("AI Settings") { settings = true }.disabled(sending)
                    Spacer()
                    if sending {
                        ProgressView().controlSize(.small)
                        Text("Asking Sweep…")
                    } else {
                        Button("Send to \(provider.rawValue)", systemImage: "sparkles") {
                            issue = nil
                            sending = true
                        }.buttonStyle(.sweep(.primary)).disabled(!enabled || !cloud)
                    }
                }
                if !enabled || !cloud {
                    Text("Enable Smart Removals and Ask an AI in AI Settings to continue.").foregroundStyle(Theme.text2)
                }
            } else if issue == nil {
                ProgressView("Preparing preview…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let issue { Text(issue).foregroundStyle(Theme.review).fixedSize(horizontal: false, vertical: true) }
            if answer == nil { Spacer(minLength: 0) }
        }
        .font(uiFont(12)).padding(22).frame(width: 590, height: answer == nil ? 440 : 320).sweepControls().background(Theme.bg)
        .sheet(isPresented: $settings) {
            VStack(alignment: .trailing) {
                SmartSettings()
                Button("Done") { settings = false }.keyboardShortcut(.cancelAction)
            }.padding(20).frame(width: 520).background(Theme.bg)
        }
        .task {
            do { outline = try await ItemOutline.scan(URL(fileURLWithPath: entry.path)) }
            catch { issue = error.localizedDescription }
        }
        .task(id: sending) {
            guard sending, enabled, cloud, let outline else { return }
            defer { sending = false }
            do {
                answer = try await AIReview.complete(system: ItemOutline.prompt, facts: outline.facts,
                                                     paths: outline.paths, maxTokens: 200, provider: provider)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}
