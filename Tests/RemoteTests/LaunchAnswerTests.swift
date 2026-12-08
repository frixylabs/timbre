import Foundation
import Network
import Testing
@testable import TimbreRemoteKit

/// The helper's side: it starts Timbre only for an iPhone that paired with this Mac.
@MainActor
final class HelperLoop {
    let listener: NWListener
    var launches = 0
    let paired: Set<String>

    init(paired: Set<String>) throws {
        self.paired = paired
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { return }
                let paired = self.paired
                RemoteLaunchAnswer.answer(connection, isPaired: { paired.contains($0) }) { [weak self] in self?.launches += 1 }
            }
        }
        listener.start(queue: .main)
    }

    var port: NWEndpoint.Port {
        get async throws {
            while listener.state != .ready || (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
            return listener.port!
        }
    }
}

@Suite("iPhone Remote: the helper")
@MainActor
struct LaunchAnswerTests {
    @Test("A bare connection, junk, a pairing or an unknown iPhone starts nothing")
    func strangers() async throws {
        let helper = try HelperLoop(paired: ["phone-1"])
        let port = try await helper.port
        let attempts: [Data] = [
            Data(),
            Data("GET / HTTP/1.1\r\n\r\n".utf8),
            RawPeer.frame(kind: 0, try JSONEncoder().encode(Handshake.resume(phoneID: "someone-else", nonce: Data(count: 32)))),
            RawPeer.frame(kind: 0, try JSONEncoder().encode(Handshake.pair(phoneID: "x", phoneName: "x", commitment: Data(count: 32)))),
            RawPeer.header(length: 1 << 20, kind: 1),
        ]
        for bytes in attempts {
            let peer = RawPeer(port: port)
            if !bytes.isEmpty { peer.send(bytes) }
            try await eventually(bytes.isEmpty ? 0.3 : 2) { peer.closed }
            peer.close()
        }
        #expect(helper.launches == 0)
    }

    @Test("A paired iPhone's reconnect is told Timbre is starting, and starts it")
    func pairedPhone() async throws {
        let helper = try HelperLoop(paired: ["phone-1"])
        let connection = NWConnection(host: "127.0.0.1", port: try await helper.port, using: .tcp)
        let link = RemoteLink(connection: connection, phoneID: "phone-1", phoneName: "", key: Data(repeating: 7, count: 32))
        var events: [String] = []
        link.onEvent = { events.append(String(describing: $0)) }
        link.start()
        try await eventually { events.contains("launching") }
        #expect(events.contains("launching"))
        #expect(helper.launches == 1)
    }
}
