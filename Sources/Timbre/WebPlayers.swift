import Foundation
import Network
import os
import TimbreWebLink

/// Talks to Timbre for Safari. The extension reports what's playing (`update`), says
/// when a tab closes (`closed`), and keeps one `wait` request open, which Timbre answers
/// the moment there's a command, so play/pause reaches the page at once.
@MainActor
final class WebPlayerBridge {
    enum Command {
        case playPause, next, previous
        case seek(Double)
        /// Plays the newest tab of a site (by its name, e.g. "YouTube Music"), whichever tab
        /// Timbre shows; the extension opens the site if no tab has it.
        case startSite(String)
    }

    /// The latest report, or nil when no web player is open.
    var onUpdate: ((WebPlayerState?) -> Void)?
    private(set) var state: WebPlayerState?

    private var listener: NWListener?
    /// The `wait` requests held open, oldest first: one per Safari profile (or Safari
    /// Technology Preview) with the extension on. Answering the older one whenever a new
    /// one came in made two of them bounce requests back and forth without pause.
    private var waiting: [NWConnection] = []
    private static let maxWaiting = 4
    private var staleCheck: Task<Void, Never>?
    private var pending: [(command: CommandJSON, at: Date)] = []
    /// Connections open now. The extension needs two (a report and the waiting request);
    /// a flood from another process on the Mac is turned away instead of buffered.
    private var open: Set<ObjectIdentifier> = []
    private static let maxOpen = 16
    /// The extension makes a few connections a minute. Far more than that is a flood from
    /// another process: the listener closes for a moment, so the kernel turns the rest away
    /// instead of Timbre accepting and checking each one.
    private var recentAccepts: [Date] = []
    private static let floodLimit = 50
    private let log = Logger(subsystem: "app.timbre.mac", category: "WebPlayers")

    func start() {
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true // reopens at once after a flood pause
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: WebPlayerLink.port)!)
        guard let listener = try? NWListener(using: parameters) else { return }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.stateUpdateHandler = { [weak self] state in
            guard case .failed(let error) = state else { return }
            MainActor.assumeIsolated {
                self?.log.error("Web player listener failed: \(String(describing: error), privacy: .public)")
                self?.listener?.cancel()
                self?.listener = nil
                // The port may be held for a moment by a Timbre that just quit.
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(10))
                    self?.start()
                }
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func pauseForFlood() {
        guard let listener else { return }
        log.notice("Too many connections to the Safari link; pausing it for 2 s")
        listener.newConnectionHandler = nil
        listener.stateUpdateHandler = nil
        listener.cancel()
        self.listener = nil
        recentAccepts.removeAll()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.start()
        }
    }

    /// True while the extension holds a request open, i.e. it would get a command now.
    var isListening: Bool { !waiting.isEmpty }

    /// Sends `command` to the page that's playing.
    func send(_ command: Command) {
        let json: CommandJSON
        if case .startSite(let site) = command {
            json = CommandJSON(action: "startSite", time: nil, tab: state?.tab ?? 0, site: site)
        } else {
            guard let tab = state?.tab else { return }
            switch command {
            case .playPause: json = CommandJSON(action: "playpause", time: nil, tab: tab)
            case .next: json = CommandJSON(action: "next", time: nil, tab: tab)
            case .previous: json = CommandJSON(action: "previous", time: nil, tab: tab)
            case .seek(let seconds): json = CommandJSON(action: "seek", time: seconds, tab: tab)
            case .startSite: return
            }
        }
        pending.append((json, Date()))
        // Every held request gets it; each extension acts only on tabs it knows.
        guard !waiting.isEmpty else { return }
        let held = waiting
        waiting = []
        let commands = takeCommands()
        for connection in held { reply(to: connection, commands: commands) }
    }

    /// Safari quit: its tabs are gone.
    func clear() { set(nil) }

    // MARK: Requests

    private struct Request: Decodable {
        var kind: String
        var player: WebPlayerState?
        var tab: Int?

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            kind = try values.decode(String.self, forKey: .kind)
            // A report the bridge can't read counts as nothing playing.
            player = try? values.decodeIfPresent(WebPlayerState.self, forKey: .player)
            tab = try? values.decodeIfPresent(Int.self, forKey: .tab)
        }

        private enum CodingKeys: String, CodingKey { case kind, player, tab }
    }

    private struct CommandJSON: Encodable {
        var action: String
        var time: Double?
        var tab: Int
        var site: String? = nil
    }

    private struct Reply: Encodable {
        var commands: [CommandJSON]
        /// Lets the extension notice that Timbre restarted and report again.
        var hasPlayer: Bool
    }

    private func accept(_ connection: NWConnection) {
        let now = Date()
        recentAccepts.removeAll { now.timeIntervalSince($0) > 1 }
        recentAccepts.append(now)
        if recentAccepts.count > Self.floodLimit {
            connection.cancel()
            pauseForFlood()
            return
        }
        guard open.count < Self.maxOpen else { connection.cancel(); return }
        let id = ObjectIdentifier(connection)
        open.insert(id)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed: MainActor.assumeIsolated { _ = self?.open.remove(id) }
            default: break
            }
        }
        // Only Timbre's own Safari extension may use the link: find the process at the other
        // end and check its code signature before reading anything (LinkPeer).
        guard case .hostPort(_, let peerPort) = connection.endpoint else { connection.cancel(); return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let allowed = LinkPeer.isTimbreExtension(peerPort: peerPort.rawValue, serverPort: WebPlayerLink.port)
            await MainActor.run {
                guard let self else { return }
                guard allowed else {
                    self.log.notice("Turned away a connection that isn't Timbre's Safari extension")
                    connection.cancel()
                    return
                }
                self.serve(connection)
            }
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .main)
        // A connection that doesn't deliver a whole request promptly is dropped.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            MainActor.assumeIsolated {
                guard let connection, !(self?.waiting.contains { $0 === connection } ?? false) else { return }
                connection.cancel()
            }
        }
        WebPlayerLink.receive(on: connection) { [weak self] data in
            MainActor.assumeIsolated { self?.handle(data, from: connection) }
        }
    }

    private func handle(_ data: Data?, from connection: NWConnection) {
        guard let data, let request = try? JSONDecoder().decode(Request.self, from: data) else {
            connection.cancel()
            return
        }
        switch request.kind {
        case "update":
            set(request.player)
            reply(to: connection)
        case "closed":
            if let tab = request.tab, tab == state?.tab { set(nil) }
            reply(to: connection)
        case "wait":
            dropStaleCommands()
            guard pending.isEmpty else { reply(to: connection); return }
            waiting.append(connection)
            if waiting.count > Self.maxWaiting { reply(to: waiting.removeFirst()) }
            Task { [weak self, weak connection] in
                try? await Task.sleep(for: .seconds(20))
                guard let self, let connection, let index = self.waiting.firstIndex(where: { $0 === connection }) else { return }
                self.waiting.remove(at: index)
                self.reply(to: connection)
            }
        default:
            connection.cancel()
        }
    }

    private func reply(to connection: NWConnection, commands: [CommandJSON]? = nil) {
        let commands = commands ?? takeCommands()
        let json = (try? JSONEncoder().encode(Reply(commands: commands, hasPlayer: state != nil))) ?? Data("{}".utf8)
        connection.send(content: WebPlayerLink.frame(json), completion: .contentProcessed { _ in connection.cancel() })
    }

    private func takeCommands() -> [CommandJSON] {
        dropStaleCommands()
        defer { pending.removeAll() }
        return pending.map(\.command)
    }

    /// A play/pause from a while ago would surprise more than help.
    private func dropStaleCommands() {
        pending.removeAll { Date().timeIntervalSince($0.at) > 5 }
    }

    private func set(_ new: WebPlayerState?) {
        staleCheck?.cancel()
        if new != state {
            state = new
            onUpdate?(new)
        }
        // A playing page reports every few seconds; silence means its tab is gone.
        guard new?.playing == true else { return }
        staleCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.set(nil)
        }
    }
}
