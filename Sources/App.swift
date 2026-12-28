// IP Switcher – Netzwerkprofile aus der Menüleiste umschalten (macOS 13+)

import SwiftUI
import AppKit

enum WindowHelper {
    static func show(_ openWindow: OpenWindowAction, _ id: String = "manager") {
        NSApp.setActivationPolicy(.regular)   // Dock-Symbol + ⌘-Tab, solange ein Fenster offen ist
        openWindow(id: id)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    /// Kein Fenster mehr offen → nur noch in der Menüleiste
    static func updatePolicy() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let visible = NSApp.windows.contains {
                $0.isVisible && $0.styleMask.contains(.titled) && !$0.className.contains("StatusBar")
            }
            NSApp.setActivationPolicy(visible ? .regular : .accessory)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["openWindowAtLaunch": true])
        if UserDefaults.standard.bool(forKey: "openWindowAtLaunch") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NotificationCenter.default.post(name: .openWindowRequest, object: "manager")
            }
        }
    }

    // App erneut geöffnet (Programme-Ordner, Spotlight, Dock) → Fenster zeigen
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: .openWindowRequest, object: "manager")
        return false
    }

    // .ipswitcher-Datei per Doppelklick geöffnet
    func application(_ application: NSApplication, open urls: [URL]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            AppModel.shared.importFiles(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct IPSwitcherApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            MenuLabel(model: model)
        }

        Window("IP Switcher", id: "manager") {
            ManagerView(model: model)
        }
        .defaultSize(width: 900, height: 640)

        Window("Netz-Scan", id: "scan") {
            ScanView(model: model)
        }
        .defaultSize(width: 780, height: 520)
    }
}
