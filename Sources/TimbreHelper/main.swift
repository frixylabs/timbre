import AppKit
import Network
import TimbreRemoteKit

/// Timbre's remote helper: keeps the iPhone Remote reachable after Timbre is quit.
///
/// While Timbre runs, it does nothing (Timbre answers the iPhone itself). While Timbre
/// isn't running and iPhone Remote is on, it advertises the Mac under Timbre's own name
/// and ID, and when an iPhone connects, it starts Timbre in the background (menu bar
/// only) and tells the iPhone to try again in a moment. It never reads a key or a
/// command, so it can't control anything itself: only Timbre, with the pairing, can.
@MainActor
final class Helper {
    private let timbreID = "app.timbre.mac"
    private var listener: NWListener?
    private var lastLaunch = Date.distantPast
    private var launches: [Date] = []
    private let settings = UserDefaults(suiteName: "app.timbre.mac")

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == "app.timbre.mac" else { return }
                MainActor.assumeIsolated { self?.update() }
            }
        }
        // iPhone Remote can be switched off in Timbre at any time.
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        update()
    }

    private var timbreRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: timbreID).isEmpty
    }

    private var remoteEnabled: Bool { settings?.bool(forKey: "iPhoneRemoteEnabled") ?? false }

    /// The executable this helper was started from. Installing a new Timbre replaces it, but a
    /// running helper would keep the old code until the next login; launchd's KeepAlive starts
    /// the new one as soon as this one exits.
    private let executable = Bundle.main.executablePath
    private lazy var launchedFile = executable.flatMap(Self.fileID)

    nonisolated private static func fileID(_ path: String) -> ino_t? {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_ino : nil
    }

    private func update() {
        // Mid-install the file may be missing for a moment; only a different file counts.
        if let launchedFile, let current = executable.flatMap(Self.fileID), current != launchedFile {
            exit(0)
        }
        let shouldListen = remoteEnabled && !timbreRunning
        if shouldListen, listener == nil { listen() }
        if !shouldListen, let listener { listener.cancel(); self.listener = nil }
    }

    private func listen() {
        guard let macID = settings?.string(forKey: "remoteMacID"),
              let listener = try? NWListener(using: RemoteService.discoveryParameters) else { return }
        listener.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: RemoteService.type,
                                              txtRecord: NWTXTRecord([RemoteService.macIDKey: macID]))
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                // Only a paired iPhone's reconnect starts Timbre; anything else on the network is hung up on.
                RemoteLaunchAnswer.answer(connection, isPaired: { self?.isPaired($0) ?? false }) { self?.launchTimbre() }
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { MainActor.assumeIsolated { self?.listener = nil } }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    /// The iPhones Timbre paired with (their names, by phone ID; Timbre keeps the keys).
    private func isPaired(_ phoneID: String) -> Bool {
        (settings?.dictionary(forKey: "remotePhones") as? [String: String])?[phoneID] != nil
    }

    /// Starts Timbre in the background: at most once every 30 seconds and 10 times an hour,
    /// so even a replayed reconnect can't keep relaunching a Timbre the person quit.
    private func launchTimbre() {
        let now = Date()
        launches = launches.filter { now.timeIntervalSince($0) < 3600 }
        guard !timbreRunning, now.timeIntervalSince(lastLaunch) > 30, launches.count < 10 else { return }
        lastLaunch = now
        launches.append(now)
        // This helper lives at Timbre.app/Contents/Library/LoginItems/<helper>.app.
        let timbre = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--background"]
        configuration.activates = false
        NSWorkspace.shared.openApplication(at: timbre, configuration: configuration)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let helper = MainActor.assumeIsolated { Helper() }
MainActor.assumeIsolated { helper.start() }
app.run()
