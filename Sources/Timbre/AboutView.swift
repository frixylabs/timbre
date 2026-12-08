import AppKit
import SwiftUI
import TimbreDesign

/// About Timbre: version, what it works with, credits and licences.
struct AboutView: View {
    private let ink = Palette.ink
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(short) (\(build))"
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("Timbre").font(.system(size: 22, weight: .semibold))
            Text(version).font(.system(size: 11)).inkText(0.55)
            Text("Sound for your Mac: equalizer, bass, reverb, pitch and spatial sound for anything it plays, with noise cancelling and battery for Sony WH-1000XM6 and WH-1000XM5 headphones, and battery for AirPods.")
                .font(.system(size: 12)).multilineTextAlignment(.center).inkText(0.75)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            Divider().padding(.vertical, 6)
            VStack(spacing: 4) {
                Text("Bluetooth protocol library adapted from xm6-control by ruimartins23 (MIT License).")
                Text("Not affiliated with or endorsed by Sony or Apple. Sony and WH-1000X are trademarks of Sony Group Corporation; AirPods, Mac, Safari and iPhone are trademarks of Apple Inc.")
            }
            .font(.system(size: 10)).multilineTextAlignment(.center).inkText(0.55)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Licence") { open("LICENSE") }
                Button("Third-party licences") { open("THIRD-PARTY-LICENSE") }
            }
            .buttonStyle(.glass).controlSize(.small).padding(.top, 6)
            Text("© Timbre contributors").font(.system(size: 10)).inkText(0.4).padding(.top, 4)
        }
        .padding(28)
        .frame(width: 360)
        .foregroundStyle(ink)
        .background(Palette.canvas)
        .preferredColorScheme(.light)
    }

    private func open(_ name: String) {
        if let url = Bundle.main.url(forResource: name, withExtension: "txt") { NSWorkspace.shared.open(url) }
    }
}

/// Replaces the standard About menu item so it opens Timbre's own About window.
struct AboutCommand: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("About Timbre") { openWindow(id: "about"); NSApp.activate() }
    }
}
