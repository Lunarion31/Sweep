import SwiftUI
import SweepCore

/// The apps using the most memory, for the menu bar panel. Sampled only while that page is open.
@Observable @MainActor
final class MemoryApps {
    struct Pending: Equatable {
        let accepted: Bool
        let since: Date
    }

    var apps: [AppMemoryUsage] = []
    var loaded = false
    /// Apps asked to quit. An app can cancel (for example to save a document), so this expires.
    var pending: [pid_t: Pending] = [:]
    @ObservationIgnored private var sampling = false
    static let pendingLifetime: TimeInterval = 10

    func refresh() async {
        guard !sampling else { return }
        sampling = true
        defer { sampling = false }
        let running = Self.running()
        let usage = await Task.detached(priority: .utility) {
            AppMemory.attribute(AppMemory.processes(), to: running)
        }.value
        apps = usage
        loaded = true
        let live = Set(usage.map(\.pid)), now = Date()
        pending = pending.filter { live.contains($0.key) && now.timeIntervalSince($0.value.since) < Self.pendingLifetime }
    }

    /// Regular apps of this user, without Sweep itself and Finder.
    static func running() -> [AppMemory.App] {
        let me = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != me,
                  app.bundleIdentifier != "com.apple.finder", let url = app.bundleURL else { return nil }
            return AppMemory.App(pid: app.processIdentifier,
                                 name: app.localizedName ?? url.deletingPathExtension().lastPathComponent,
                                 bundlePath: url.resolvingSymlinksInPath().path)
        }
    }

    /// Asks the app to quit, the same as choosing Quit in its menu: it can save or cancel.
    func quit(_ usage: AppMemoryUsage) {
        // The pid could belong to another process by now; only quit the same app.
        guard let app = NSRunningApplication(processIdentifier: usage.pid), !app.isTerminated,
              app.bundleURL?.resolvingSymlinksInPath().path == usage.bundlePath else {
            apps.removeAll { $0.pid == usage.pid }
            return
        }
        pending[usage.pid] = Pending(accepted: app.terminate(), since: Date())
    }
}

/// Replaces the stats column of the menu bar panel.
struct MemoryPage: View {
    @Environment(AppState.self) var state
    let back: () -> Void
    static let limit = 8

    var body: some View {
        let model = state.memoryApps
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Button("Back", systemImage: "chevron.left", action: back)
                    .buttonStyle(.sweep(.icon, size: .small)).help("Back")
                    .keyboardShortcut(.cancelAction)
                Text("Memory").font(uiFont(13, .medium))
                Spacer()
                Text((Double(state.memory.used) / Double(max(1, state.memory.total))).formatted(.percent.precision(.fractionLength(0))))
                    .font(mono(12, .medium)).foregroundStyle(Theme.ember)
                    .help("\(FS.format(Int64(state.memory.used))) of \(FS.format(Int64(state.memory.total))) used")
            }
            if !model.loaded {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.apps.isEmpty {
                Text("No open apps").font(uiFont(11.5)).foregroundStyle(Theme.text2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(model.apps.prefix(Self.limit)) { row($0) }
                    }
                }.scrollIndicators(.never)
            }
            HStack {
                Spacer()
                Button("Activity Monitor", systemImage: "arrow.up.right") {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"),
                                                       configuration: NSWorkspace.OpenConfiguration())
                }.buttonStyle(.sweep(.plain, size: .small)).help("See every process in Activity Monitor")
            }
        }
        .task {
            while !Task.isCancelled {
                await model.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func row(_ app: AppMemoryUsage) -> some View {
        let pending = state.memoryApps.pending[app.pid]
        return HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.bundlePath)).resizable()
                .frame(width: 16, height: 16).accessibilityHidden(true)
            Text(app.name).font(uiFont(11.5)).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let pending {
                Text(pending.accepted ? "Quitting…" : "Didn’t quit").font(mono(10))
                    .foregroundStyle(pending.accepted ? Theme.text3 : Theme.review)
            } else {
                Text(FS.format(Int64(clamping: app.bytes))).font(mono(11, .medium)).lineLimit(1).fixedSize()
            }
            Button("Quit \(app.name)", systemImage: "power") { state.memoryApps.quit(app) }
                .buttonStyle(.sweep(.icon, size: .small)).help("Quit \(app.name)")
                .disabled(pending?.accepted == true)
        }
        .frame(height: 26)
    }
}
