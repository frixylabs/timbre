import AppKit
import ServiceManagement

/// Timbre in the background: started at login into the menu bar without its window,
/// and without a Dock icon whenever the window is closed. The menu bar and iPhone
/// Remote keep working the whole time.
@MainActor
enum BackgroundMode {
    /// Started by the login agent: stay in the menu bar until asked for the window.
    static let launchedAtLogin = CommandLine.arguments.contains("--background")

    private static let loginAgent = SMAppService.agent(plistName: "app.timbre.mac.login.plist")

    static var opensAtLogin: Bool { loginAgent.status == .enabled || loginAgent.status == .requiresApproval }

    /// Turns starting at login on or off. Returns a message when macOS needs the person's approval.
    @discardableResult
    static func setOpensAtLogin(_ on: Bool) -> String? {
        do {
            if on { try loginAgent.register() } else { try loginAgent.unregister() }
        } catch {
            return "macOS didn’t allow Timbre to open at login."
        }
        if loginAgent.status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return "Allow Timbre in System Settings → General → Login Items."
        }
        return nil
    }

    /// Follows the main window: a Dock icon only while it's open.
    static func watchMainWindow() {
        if launchedAtLogin { NSApp.setActivationPolicy(.accessory) }
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, window.identifier?.rawValue.contains("main") == true else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let stillOpen = NSApp.windows.contains { $0 !== window && $0.isVisible && $0.identifier?.rawValue.contains("main") == true }
                    if !stillOpen { NSApp.setActivationPolicy(.accessory) }
                }
            }
        }
    }

    /// The main window appeared: back in the Dock and the app switcher.
    static func mainWindowShown() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }

    /// Brings up the main window, also when it was never shown this session (opened at
    /// login): through SwiftUI's own Window menu item for it, which works either way.
    static func showMainWindow() {
        mainWindowShown()
        NSApp.activate()
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let items = NSApp.mainMenu?.items.compactMap(\.submenu).flatMap(\.items) ?? []
        if let item = items.first(where: { $0.title == "Timbre" && $0.action != nil }), let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }
}

/// Opening Timbre while it runs in the background (Finder, Dock, Spotlight) shows its window.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { MainActor.assumeIsolated { BackgroundMode.showMainWindow() } }
        return true
    }
}
