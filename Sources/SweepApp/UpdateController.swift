import SwiftUI
import SweepCore

/// Finds, downloads and installs signed releases from GitHub.
@MainActor
final class UpdateController: ObservableObject {
    static let shared = UpdateController()

    enum Status: Equatable {
        case idle, checking, upToDate, failed(String)
        case working(String)
    }

    @Published var status: Status = .idle
    @Published var offer: Updater.Release?
    @AppStorage("autoCheckUpdates") var automatic = true
    @AppStorage("lastUpdateCheck") private var lastCheck = 0.0
    @AppStorage("skippedVersion") private var skipped = ""

    var busy: Bool { if case .working = status { true } else { status == .checking } }

    /// Checks at most once a day, and stays quiet about a version you skipped.
    func checkInBackground() {
        guard automatic, Date().timeIntervalSince1970 - lastCheck > 86_400 else { return }
        check(userInitiated: false)
    }

    func check(userInitiated: Bool = true) {
        guard !busy else { return }
        status = .checking
        Task {
            do {
                let release = try await Updater.check()
                lastCheck = Date().timeIntervalSince1970
                if let release, userInitiated || release.version != skipped {
                    offer = release
                    status = .idle
                } else {
                    status = userInitiated ? .upToDate : .idle
                }
            } catch {
                status = userInitiated ? .failed(error.localizedDescription) : .idle
            }
        }
    }

    func skip(_ release: Updater.Release) {
        skipped = release.version
        offer = nil
    }

    func install(_ release: Updater.Release) {
        guard !busy else { return }
        status = .working("Downloading…")
        Task {
            do {
                let staged = try await Updater.prepare(release) { phase in
                    Task { @MainActor in
                        self.status = .working(phase == .downloading ? "Downloading…" : phase == .verifying ? "Verifying…" : "Installing…")
                    }
                }
                try Updater.swapAndRelaunch(staged: staged, target: Bundle.main.bundleURL)
                status = .working("Relaunching…")
                // A presented sheet can keep terminate(_:) from finishing, so close it first,
                // and exit outright if the app is still running a moment later.
                offer = nil
                NSApp.windows.forEach { $0.attachedSheet.map { $0.close() } }
                try? await Task.sleep(for: .milliseconds(300))
                NSApp.terminate(nil)
                try? await Task.sleep(for: .seconds(3))
                exit(0)
            } catch {
                status = .failed(error.localizedDescription)
            }
        }
    }
}

struct UpdateSheet: View {
    @ObservedObject var updates = UpdateController.shared
    let release: Updater.Release

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Sweep \(release.version) is available").font(uiFont(20, .semibold))
                Spacer()
                Text("You have \(Updater.currentVersion)").font(mono(11)).foregroundStyle(Theme.text2)
            }
            ScrollView {
                Text(LocalizedStringKey(release.notes.isEmpty ? "No release notes." : release.notes))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 220).card(padding: 14)
            if case .failed(let message) = updates.status {
                Text(message).foregroundStyle(Theme.review).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Skip This Version") { updates.skip(release) }.disabled(updates.busy)
                Link("Release page", destination: release.page)
                Spacer()
                Button("Later") { updates.offer = nil }.keyboardShortcut(.cancelAction).disabled(updates.busy)
                if case .working(let step) = updates.status {
                    ProgressView().controlSize(.small)
                    Text(step).foregroundStyle(Theme.text2)
                } else {
                    Button("Install and Relaunch") { updates.install(release) }
                        .buttonStyle(.sweep(.primary)).keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(uiFont(13)).padding(22).frame(width: 520).background(Theme.bg).sweepControls()
        .interactiveDismissDisabled(updates.busy)
    }
}

struct UpdateSettings: View {
    @ObservedObject var updates = UpdateController.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingHeader(icon: "arrow.down.circle", title: "Updates", detail: "Sweep \(Updater.currentVersion)") {
                switch updates.status {
                case .checking: ProgressView().controlSize(.small)
                case .upToDate: Text("Up to date").font(uiFont(12)).foregroundStyle(Theme.safe)
                case .failed(let m): Text(m).font(uiFont(12)).foregroundStyle(Theme.review).lineLimit(1).help(m)
                default: EmptyView()
                }
                Button("Check now") { updates.check() }.disabled(updates.busy)
            }
            Divider()
            HStack {
                Text("Check GitHub for updates daily").font(uiFont(12.5))
                Spacer()
                Toggle("Check GitHub for updates daily", isOn: $updates.automatic).labelsHidden().toggleStyle(.switch)
            }
            .padding(.leading, SettingHeader<EmptyView>.indent)
        }
        .settingsCard()
    }
}
