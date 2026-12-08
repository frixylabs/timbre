import Foundation
import Network
import Testing
@testable import Timbre

@Suite("Safari link: who may connect")
struct LinkPeerTests {
    @Test("A connection from an ordinary program (this test runner) isn't Timbre's extension")
    func ordinaryProgramIsRefused() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let accepted = AsyncStream<NWEndpoint> { continuation in
            listener.newConnectionHandler = { connection in continuation.yield(connection.endpoint) }
        }
        listener.start(queue: .main)
        for _ in 0..<200 where listener.state != .ready || (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let serverPort = try #require(listener.port?.rawValue)

        let client = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: serverPort)!, using: .tcp)
        client.start(queue: .main)
        var iterator = accepted.makeAsyncIterator()
        let endpoint = try #require(await iterator.next())
        guard case .hostPort(_, let peerPort) = endpoint else { Issue.record("not a host/port endpoint"); return }

        #expect(LinkPeer.isTimbreExtension(peerPort: peerPort.rawValue, serverPort: serverPort) == false)
        client.cancel()
        listener.cancel()
    }

    @Test("A flood of unknown connections never crashes the peer check")
    func floodIsHandled() async throws {
        // A real connection isn't needed: no PID owns these ports, so each call returns
        // false. What matters is that hammering the check stays safe and bounded.
        for _ in 0..<5_000 {
            #expect(LinkPeer.isTimbreExtension(peerPort: 49152, serverPort: 52731) == false)
        }
    }

    @Suite("Peer-check scan throttle")
    struct ThrottleTests {
        @Test("A burst is allowed, then the scan is rate-limited, then it recovers")
        func bucketRefills() {
            var throttle = LinkPeer.ScanThrottle(capacity: 40, refillPerSecond: 40, now: 0)
            // The full 40-token burst is allowed at the same instant.
            var allowedInBurst = 0
            for _ in 0..<60 where throttle.allow(now: 0) { allowedInBurst += 1 }
            #expect(allowedInBurst == 40)
            // Empty now: a flood in the same instant is refused (no CPU-heavy scan).
            #expect(throttle.allow(now: 0) == false)
            // After a quarter second, about ten tokens have refilled (40/s).
            var allowedAfterRefill = 0
            for _ in 0..<60 where throttle.allow(now: 0.25) { allowedAfterRefill += 1 }
            #expect(allowedAfterRefill == 10)
            // Refill is capped at the bucket's capacity, not the whole idle time.
            var allowedAfterLongIdle = 0
            for _ in 0..<200 where throttle.allow(now: 100) { allowedAfterLongIdle += 1 }
            #expect(allowedAfterLongIdle == 40)
        }

        @Test("Sustained demand settles at the refill rate")
        func steadyState() {
            var throttle = LinkPeer.ScanThrottle(capacity: 40, refillPerSecond: 40, now: 0)
            // Drain the initial burst.
            while throttle.allow(now: 0) {}
            // Over the next second, asking 1000 times, only ~40 scans are allowed.
            var allowed = 0
            for i in 0..<1_000 where throttle.allow(now: Double(i) / 1_000) { allowed += 1 }
            #expect(allowed <= 42)
            #expect(allowed >= 38)
        }
    }
}
