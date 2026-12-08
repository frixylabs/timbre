import Foundation
import Network

/// The Mac this iPhone is paired with, kept in the Keychain where the app and its
/// widgets (Control Center, Lock Screen, Home Screen) can all read it.
public struct PairedMac: Codable, Equatable, Sendable {
    public var macID: String
    /// The Mac's Bonjour name, used to reach it without browsing.
    public var macName: String
    public var key: Data
    public var phoneID: String

    public init(macID: String, macName: String, key: Data, phoneID: String) {
        self.macID = macID; self.macName = macName; self.key = key; self.phoneID = phoneID
    }

    private static let account = "paired-mac"

    public static func load() -> PairedMac? {
        RemoteKeychain.load(account: account).flatMap { try? JSONDecoder().decode(PairedMac.self, from: $0) }
    }

    public func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        RemoteKeychain.save(data, account: Self.account)
    }

    public static func forget() { RemoteKeychain.delete(account: account) }
}

public enum RemoteQuickError: Error, Equatable {
    case notPaired, unreachable, refused(String), launching, notRecognized
}

extension RemoteQuickError: LocalizedError {
    /// Shown by Shortcuts and the system when a control or widget button fails.
    public var errorDescription: String? {
        switch self {
        case .notPaired: "Open Timbre on this iPhone and pair it with your Mac first."
        case .unreachable: "Your Mac isn’t reachable. Check that it’s awake and nearby, with Wi-Fi on."
        case .refused(let reason): reason
        case .launching: "Timbre is still starting on your Mac. Try again in a moment."
        case .notRecognized: "Your Mac doesn’t recognize this iPhone. Open Timbre on the iPhone to pair again."
        }
    }
}

/// One short visit to the paired Mac: connect, read its state, optionally change one
/// thing, and disconnect. For widgets and controls, which can't keep a connection.
@MainActor
public enum RemoteQuick {
    /// Returns the Mac's state, after `change` (given the state as found) was applied.
    /// If Timbre was closed, its helper starts it: this waits for it, up to `startup`.
    public static func visit(_ mac: PairedMac, endpoint: NWEndpoint? = nil, timeout: Duration = .seconds(6),
                             startup: Duration = .seconds(15),
                             change: ((RemoteState) -> RemoteCommand?)? = nil) async throws -> RemoteState {
        let deadline = ContinuousClock.now + startup
        while true {
            do {
                return try await attempt(mac, endpoint: endpoint, timeout: timeout, change: change)
            } catch RemoteQuickError.launching where ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(1500))
            }
        }
    }

    private static func attempt(_ mac: PairedMac, endpoint: NWEndpoint?, timeout: Duration,
                                change: ((RemoteState) -> RemoteCommand?)?) async throws -> RemoteState {
        let endpoint = endpoint ?? .service(name: mac.macName, type: RemoteService.type, domain: "local.", interface: nil)
        let link = RemoteLink(connection: NWConnection(to: endpoint, using: RemoteService.connectionParameters), phoneID: mac.phoneID,
                              phoneName: "", key: mac.key)
        return try await withCheckedThrowingContinuation { continuation in
            // The body runs right away, on the caller's (main) actor.
            MainActor.assumeIsolated { run(link, change: change, timeout: timeout, continuation: continuation) }
        }
    }

    private static func run(_ link: RemoteLink, change: ((RemoteState) -> RemoteCommand?)?, timeout: Duration,
                            continuation: CheckedContinuation<RemoteState, Error>) {
        var finished = false
        var latest: RemoteState?
        var sentChange = false
        var settle: Task<Void, Never>?
        func finish(_ result: Result<RemoteState, Error>) {
            guard !finished else { return }
            finished = true
            link.onEvent = nil
            link.close()
            continuation.resume(with: result)
        }
        link.onEvent = { event in
            switch event {
            case .message(.state(let state)):
                if sentChange {
                    // A state already on its way (the track's position ticking) can come just
                    // before the Mac's answer: take the last of a burst, not the first.
                    latest = state
                    settle?.cancel()
                    settle = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        if !Task.isCancelled, let latest { finish(.success(latest)) }
                    }
                    return
                }
                latest = state
                guard let command = change?(state) else { return finish(.success(state)) }
                sentChange = true
                link.send(command)
                // The Mac answers with its new state; if nothing changed (already at the
                // limit), don't wait for it.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(700))
                    if let latest { finish(.success(latest)) }
                }
            case .refused(let reason): finish(.failure(RemoteQuickError.refused(reason)))
            case .notRecognized: finish(.failure(RemoteQuickError.notRecognized))
            case .launching: finish(.failure(RemoteQuickError.launching))
            case .closed: finish(latest.map { .success($0) } ?? .failure(RemoteQuickError.unreachable))
            default: break
            }
        }
        link.start()
        Task { @MainActor in
            try? await Task.sleep(for: timeout)
            finish(latest.map { .success($0) } ?? .failure(RemoteQuickError.unreachable))
        }
    }
}
