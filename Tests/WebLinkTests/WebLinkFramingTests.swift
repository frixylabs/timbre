import Foundation
import Network
import Testing
@testable import TimbreWebLink

/// The frame format between Timbre and Timbre for Safari, read over a real loopback
/// connection on a port of its own (never Timbre's port 52731).
@Suite struct WebLinkFramingTests {
    @Test func frameIsMagicLengthJSON() {
        let json = Data(#"{"kind":"wait"}"#.utf8)
        let framed = WebPlayerLink.frame(json)
        #expect(framed.prefix(4) == Data("TMBW".utf8))
        #expect(Array(framed[4..<8]) == [0, 0, 0, UInt8(json.count)])
        #expect(framed.suffix(json.count) == json)
    }

    @Test func readsAWholeMessage() async throws {
        let body = Data(#"{"kind":"update","player":null}"#.utf8)
        #expect(try await receive(WebPlayerLink.frame(body)) == body)
    }

    @Test func readsAMessageSentInPieces() async throws {
        let body = Data(String(repeating: "x", count: 100_000).utf8)
        let framed = WebPlayerLink.frame(body)
        #expect(try await receive(framed, pieces: 7) == body)
    }

    @Test func emptyBodyIsEmptyData() async throws {
        #expect(try await receive(WebPlayerLink.frame(Data())) == Data())
    }

    @Test func rejectsAnythingElse() async throws {
        // A web page's HTTP request, a wrong magic, and a length over the cap.
        #expect(try await receive(Data("GET / HTTP/1.1\r\n\r\n".utf8)) == nil)
        #expect(try await receive(Data("XXXX".utf8) + Data([0, 0, 0, 2]) + Data("{}".utf8)) == nil)
        #expect(try await receive(Data("TMBW".utf8) + Data([0x00, 0x30, 0x00, 0x00])) == nil)
    }

    @Test func aShortBodyIsNotAMessage() async throws {
        let framed = Data("TMBW".utf8) + Data([0, 0, 0, 100]) + Data("{}".utf8)
        #expect(try await receive(framed, thenClose: true) == nil)
    }

    // MARK: Helpers

    /// Sends `bytes` (in `pieces`) to a fresh loopback listener and returns what
    /// `WebPlayerLink.receive` made of them.
    private func receive(_ bytes: Data, pieces: Int = 1, thenClose: Bool = false) async throws -> Data? {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let queue = DispatchQueue(label: "WebLinkTests")
        defer { listener.cancel() }
        let result: Data?? = await withCheckedContinuation { continuation in
            let once = OnceBox(continuation)
            listener.newConnectionHandler = { connection in
                connection.start(queue: queue)
                WebPlayerLink.receive(on: connection) { data in
                    once.resume(data)
                    connection.cancel()
                }
            }
            listener.stateUpdateHandler = { state in
                guard case .ready = state, let port = listener.port else { return }
                let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
                client.start(queue: queue)
                let size = max(1, (bytes.count + pieces - 1) / pieces)
                var offset = 0
                func next() {
                    guard offset < bytes.count else {
                        if thenClose { client.cancel() }
                        return
                    }
                    let chunk = bytes[offset..<min(bytes.count, offset + size)]
                    offset += chunk.count
                    client.send(content: chunk, completion: .contentProcessed { _ in queue.asyncAfter(deadline: .now() + 0.01, execute: next) })
                }
                next()
                queue.asyncAfter(deadline: .now() + 5) { once.resume(nil); client.cancel() }
            }
            listener.start(queue: queue)
        }
        return result ?? nil
    }
}

/// Resumes a continuation once, whichever of the reply or the timeout comes first.
private final class OnceBox: @unchecked Sendable {
    private var continuation: CheckedContinuation<Data??, Never>?
    private let lock = NSLock()
    init(_ continuation: CheckedContinuation<Data??, Never>) { self.continuation = continuation }
    func resume(_ value: Data?) {
        lock.lock(); defer { lock.unlock() }
        continuation?.resume(returning: .some(value))
        continuation = nil
    }
}

@Suite("Timbre for Safari link: a round trip")
struct WebLinkExchangeTests {
    @Test("exchange sends a framed request on loopback and returns the reply; nobody listening is nil")
    func exchangeOverLoopback() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            WebPlayerLink.receive(on: connection) { body in
                let reply = WebPlayerLink.frame(body ?? Data("null".utf8))
                connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
        for _ in 0..<200 where listener.state != .ready || (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let port = try #require(listener.port?.rawValue)
        #expect(port != WebPlayerLink.port)

        let echoed: Data? = await withCheckedContinuation { continuation in
            WebPlayerLink.exchange(Data(#"{"kind":"wait"}"#.utf8), port: port, timeout: 3) { continuation.resume(returning: $0) }
        }
        #expect(echoed == Data(#"{"kind":"wait"}"#.utf8))
        listener.cancel()
        try await Task.sleep(for: .milliseconds(100))

        let nobody: Data? = await withCheckedContinuation { continuation in
            WebPlayerLink.exchange(Data("{}".utf8), port: port, timeout: 3) { continuation.resume(returning: $0) }
        }
        #expect(nobody == nil)
    }
}
