import SwiftUI
import SweepCore

extension AppState {
    /// Opens the app that manages `install`, at its uninstall dialog when the app supports a link to it.
    func uninstallInLauncher(_ install: ManagedInstall) {
        let ws = NSWorkspace.shared
        guard let app = ws.urlForApplication(withBundleIdentifier: install.launcher.bundleID) else {
            banner = Banner(message: "\(install.launcher.name) isn’t installed. You can still add this to the delete queue.",
                            entries: [], isError: true)
            return
        }
        if let link = install.uninstallURL {
            ws.open(link)
        } else {
            ws.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
        banner = Banner(message: install.steps, entries: [])
    }
}

/// Shown wherever a launcher-managed folder could be removed by hand.
struct LauncherButton: View {
    @EnvironmentObject private var state: AppState
    let install: ManagedInstall
    var body: some View {
        Button { state.uninstallInLauncher(install) } label: {
            Label("Uninstall in \(install.launcher.name)", systemImage: "arrow.up.forward.app")
                .font(uiFont(11.5, .medium)).lineLimit(1)
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(Theme.accent.opacity(0.16), in: Capsule())
                .foregroundStyle(Theme.accent)
        }
        .buttonStyle(.plain)
        .help("\(install.launcher.name) manages \(install.title). \(install.steps)")
    }
}
