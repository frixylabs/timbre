import AppKit
import SafariServices
import TimbreRemoteKit

/// "Check for Updates…": asks GitHub for the newest release only when the person chooses it.
@MainActor
enum Updates {
    static func check() {
        Task {
            let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            let alert = NSAlert()
            switch await latestVersion() {
            case .some(let latest) where isNewer(latest, than: current):
                alert.messageText = "Timbre \(latest) is available"
                alert.informativeText = "You have \(current). The download page has what's new."
                alert.addButton(withTitle: "Download")
                alert.addButton(withTitle: "Later")
                NSApp.activate()
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(TimbreLinks.releases) }
            case .some:
                alert.messageText = "Timbre is up to date"
                alert.informativeText = "\(current) is the newest version."
                NSApp.activate()
                alert.runModal()
            case .none:
                alert.messageText = "Couldn't check for updates"
                alert.informativeText = "Check your internet connection, or see the releases page."
                alert.addButton(withTitle: "Open Releases Page")
                alert.addButton(withTitle: "OK")
                NSApp.activate()
                if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(TimbreLinks.releases) }
            }
        }
    }

    private static func latestVersion() async -> String? {
        var request = URLRequest(url: TimbreLinks.latestRelease, timeoutInterval: 10)
        request.httpShouldHandleCookies = false
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession(configuration: .ephemeral).data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let release = try? JSONDecoder().decode(Release.self, from: data) else { return nil }
        return release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
    }

    private struct Release: Decodable { let tag_name: String }

    /// "1.2.0" is newer than "1.1.9"; missing parts count as 0.
    nonisolated static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }
}

/// Timbre for Safari, built into Timbre: Safari lists it once Timbre has been opened.
@MainActor
enum SafariExtension {
    static let identifier = "app.timbre.mac.safari"

    static func openSettings() {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: identifier) { _ in }
    }
}
