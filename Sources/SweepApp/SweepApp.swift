import SwiftUI
import Carbon
import SweepCore

@main
struct SweepApp: App {
    @State private var state = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Sweep", id: "main") {
            MainView()
                .environment(state)
                .frame(minWidth: 900, minHeight: 620)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1125, height: 800)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    HotKey.action?()
                    UpdateController.shared.check()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("Review Files with AI…") { AppDelegate.chooseAndOpen(apps: false) }
                    .keyboardShortcut("o", modifiers: .command)
                Button("Uninstall an App…") { AppDelegate.chooseAndOpen(apps: true) }
                    .keyboardShortcut("u", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    state.showSettings = true
                    HotKey.action?()
                }.keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuPanel().environment(state)
        } label: {
            MenuLabel().environment(state)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set once the UI exists; files opened earlier wait in `pending`.
    @MainActor static var state: AppState? {
        didSet { if let state, !pending.isEmpty { state.open(pending); pending = [] } }
    }
    @MainActor private static var pending: [URL] = []

    /// Files dropped on the Dock icon, opened with Sweep, or sent from the Services menu.
    @MainActor static func open(_ urls: [URL]) {
        HotKey.action?()
        if let state { state.open(urls) } else { pending += urls }
    }

    @MainActor static func chooseAndOpen(apps: Bool) {
        HotKey.action?()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = !apps
        panel.canChooseDirectories = !apps
        panel.prompt = apps ? "Uninstall" : "Review"
        if apps {
            panel.allowedContentTypes = [.applicationBundle]
            panel.directoryURL = URL(fileURLWithPath: "/Applications")
        }
        if panel.runModal() == .OK { open(panel.urls) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in AppDelegate.open(urls) }
    }

    // Services menu: Finder › right-click › Services (or Quick Actions).
    @objc func reviewFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        Task { @MainActor in AppDelegate.open(urls) }
    }

    @objc func uninstallApp(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>?) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        Task { @MainActor in
            if let app = urls.first(where: { $0.pathExtension == "app" }) { AppDelegate.open([app]) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        HotKey.register()
        Task { @MainActor in UpdateController.shared.checkInBackground() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if !NSApp.windows.contains(where: { $0.isVisible && $0.styleMask.contains(.titled) }) { HotKey.action?() }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { HotKey.action?() }
        return true
    }
}

struct MenuLabel: View {
    static let freeSpaceKey = "menuBarFreeSpace"
    static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 15, height: 15), flipped: true) { rect in
            NSColor.black.setFill()
            NSBezierPath(cgPath: SweepMark().path(in: rect).cgPath).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Sweep"
        return image
    }()
    @Environment(AppState.self) var state
    @AppStorage(freeSpaceKey) private var showsFreeSpace = false
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 3) {
            Image(nsImage: Self.icon)
            if showsFreeSpace { Text(FS.format(state.disk.free)) }
        }
        .onAppear {
            AppDelegate.state = state
            HotKey.action = {
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }
        }
    }
}

/// Global ⌥⌘S shortcut to open the main window from any app.
enum HotKey {
    static var action: (() -> Void)?
    private static var ref: EventHotKeyRef?

    static func register() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x5357_5045), id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(cmdKey | optionKey), id, GetApplicationEventTarget(), 0, &ref)
    }
}
