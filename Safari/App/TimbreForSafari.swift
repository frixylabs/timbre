import AppKit
import SafariServices
import SwiftUI

/// The app around the Safari extension. The extension does the work; this window only
/// says how to turn it on and opens Safari's settings at it.
@main
struct TimbreForSafariApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("Timbre for Safari", id: "main") {
            SetupView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct SetupView: View {
    static let extensionID = "app.timbre.safari.extension"
    @State private var enabled: Bool?
    private let ink = Palette.ink

    var body: some View {
        VStack(spacing: 20) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 104, height: 104)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text("Timbre for Safari").font(.system(size: 22, weight: .semibold))
                Text("Shows what's playing on YouTube Music, YouTube, Spotify, SoundCloud and other music sites in Timbre's player, with play, pause, skip and seek.")
                    .font(.system(size: 13)).foregroundStyle(ink.opacity(0.65))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            status
            Button {
                SFSafariApplication.showPreferencesForExtension(withIdentifier: Self.extensionID) { _ in }
            } label: {
                Text(enabled == true ? "Open Safari Extension Settings" : "Turn On in Safari Settings…")
                    .font(.system(size: 13, weight: .semibold)).padding(.horizontal, 10).padding(.vertical, 3)
            }
            .buttonStyle(.glassProminent).tint(ink)
            Text("Timbre needs to be open, in the window or in the background.")
                .font(.system(size: 11)).foregroundStyle(ink.opacity(0.5))
        }
        .padding(.horizontal, 36).padding(.top, 30).padding(.bottom, 28)
        .frame(width: 440)
        .foregroundStyle(ink)
        .background(Palette.canvas)
        .task { await refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refresh() }
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            Circle().fill(enabled == true ? Palette.connected : Palette.sand).frame(width: 8, height: 8)
            Text(enabled == nil ? "Checking Safari…" : enabled == true ? "On in Safari" : "Off in Safari: turn it on in Settings → Extensions")
                .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
    }

    private func refresh() async {
        let state = try? await SFSafariExtensionManager.stateOfSafariExtension(withIdentifier: Self.extensionID)
        enabled = state?.isEnabled ?? false
    }
}
