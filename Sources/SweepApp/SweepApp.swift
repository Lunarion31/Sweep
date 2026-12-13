import SwiftUI
import Carbon
import SweepCore

@main
struct SweepApp: App {
    @StateObject private var state = AppState()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Sweep", id: "main") {
            MainView()
                .environmentObject(state)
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
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    state.showSettings = true
                    HotKey.action?()
                }.keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra {
            MenuPanel().environmentObject(state)
        } label: {
            MenuLabel().environmentObject(state)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationDidFinishLaunching(_ notification: Notification) {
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
    @EnvironmentObject var state: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 3) {
            SweepMark().fill(.primary).frame(width:15,height:15)
            Text(FS.format(state.disk.free))
        }
        .onAppear {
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
