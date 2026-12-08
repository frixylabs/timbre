import AppKit
import Observation
import SonyHeadphonesKit
import SwiftUI
import TimbreDesign

/// Timbre's menu bar item: its own headphones-and-waves glyph (dimmed while disconnected) that
/// opens the quick-controls popover. Built on NSStatusItem + NSPopover rather than
/// SwiftUI's MenuBarExtra so the app can open it itself, e.g. from the tutorial.
@MainActor
final class StatusBarController: NSObject {
    static private(set) var shared: StatusBarController?

    /// Reopens the main window; supplied by the window's SwiftUI scene.
    var openMainWindow: (() -> Void)?

    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private let headphones: HeadphonesController
    private let playback: PlaybackMonitor

    init(headphones: HeadphonesController, playback: PlaybackMonitor, reverb: ReverbEngine, nowPlaying: NowPlaying) {
        self.headphones = headphones
        self.playback = playback
        super.init()
        let host = NSHostingController(rootView: MenuBarPanel(headphones: headphones, playback: playback, reverb: reverb,
                                                              nowPlaying: nowPlaying))
        host.sizingOptions = .preferredContentSize // grows when Spatial expands
        popover.contentViewController = host
        popover.behavior = .transient
        popover.animates = true
        popover.appearance = NSAppearance(named: .aqua)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.setAccessibilityLabel("Timbre")
        updateIcon()
        Self.shared = self
    }

    @objc private func toggle() {
        if popover.isShown { popover.performClose(nil) } else { present() }
    }

    /// Opens the popover under the icon. Returns false when the icon isn't on screen
    /// (hidden in the menu bar's overflow, or turned off in System Settings → Menu Bar),
    /// so the tutorial can say where to find it instead.
    @discardableResult
    func show() -> Bool {
        guard let button = item.button, let window = button.window, item.isVisible,
              window.occlusionState.contains(.visible),
              NSScreen.screens.contains(where: { $0.frame.contains(window.frame) }) else { return false }
        present()
        return true
    }

    /// A click on the icon always opens the popover: the icon was clearly on screen to be
    /// clicked, even when macOS reports its menu bar as hidden (seen on external displays).
    private func present() {
        guard let button = item.button else { return }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func close() { popover.performClose(nil) }

    private func updateIcon() {
        withObservationTracking {
            // Lit while there's something to control: headphones, or the Mac's own sound.
            item.button?.image = MenuBarGlyph.image(dimmed: !headphones.isConnected && !SoundOutput.isMac(playback))
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateIcon() }
        }
    }
}
