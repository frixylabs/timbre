import CryptoKit
import Foundation
import Network
import Testing
@testable import TimbreRemoteKit

/// A raw TCP peer that speaks bytes, not the protocol: someone else on the Wi-Fi.
@MainActor
final class RawPeer {
    let connection: NWConnection
    private(set) var received = Data()
    private(set) var closed = false

    init(port: NWEndpoint.Port) {
        connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .failed, .cancelled: self?.closed = true
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data { self.received.append(data) }
                if complete || error != nil { self.closed = true } else { self.receive() }
            }
        }
    }

    func send(_ data: Data) { connection.send(content: data, completion: .contentProcessed { _ in }) }
    func send(_ handshake: Handshake) { send(Self.frame(kind: 0, try! JSONEncoder().encode(handshake))) }
    func close() { connection.cancel() }

    nonisolated static func header(length: UInt32, kind: UInt8) -> Data {
        withUnsafeBytes(of: length.bigEndian) { Data($0) } + Data([kind])
    }

    nonisolated static func frame(kind: UInt8, _ payload: Data) -> Data { header(length: UInt32(payload.count + 1), kind: kind) + payload }

    /// The complete frames received so far.
    var frames: [(kind: UInt8, payload: Data)] {
        var result: [(UInt8, Data)] = []
        var rest = received[...]
        while rest.count >= 5 {
            let length = Int(rest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            guard length >= 1, rest.count >= 4 + length else { break }
            let kind = rest[rest.startIndex + 4]
            result.append((kind, Data(rest[(rest.startIndex + 5)..<(rest.startIndex + 4 + length)])))
            rest = rest.dropFirst(4 + length)
        }
        return result
    }

    var handshakes: [Handshake] { frames.filter { $0.kind == 0 }.compactMap { try? JSONDecoder().decode(Handshake.self, from: $0.payload) } }
    var sealedCount: Int { frames.filter { $0.kind == 1 }.count }
}

/// Polls `condition` for up to `seconds`.
@MainActor
func eventually(_ seconds: Double = 3, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
}

extension Loopback {
    var port: NWEndpoint.Port {
        get async throws {
            while listener.state != .ready || (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
            return listener.port!
        }
    }
}

/// Byte strings someone might send instead of the protocol.
let junkOpenings: [(String, Data)] = {
    let enc = JSONEncoder()
    func hs(_ handshake: Handshake) -> Data { RawPeer.frame(kind: 0, try! enc.encode(handshake)) }
    let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
    return [
        ("HTTP request", Data("GET / HTTP/1.1\r\nHost: mac.local\r\n\r\n".utf8)),
        ("TLS client hello", Data([0x16, 0x03, 0x01, 0x02, 0x00, 0x01, 0x00, 0x01, 0xfc, 0x03, 0x03])),
        ("zero length", RawPeer.header(length: 0, kind: 0)),
        ("unknown frame kind", RawPeer.frame(kind: 9, Data("x".utf8))),
        ("handshake longer than 4 KB", RawPeer.header(length: 5_000, kind: 0)),
        ("2 GB frame", RawPeer.header(length: 0x7fff_ffff, kind: 1)),
        ("handshake that isn't JSON", RawPeer.frame(kind: 0, Data("not json".utf8))),
        ("handshake of an unknown kind", RawPeer.frame(kind: 0, Data(#"{"hello":{}}"#.utf8))),
        ("the Mac's own pairKey", hs(.pairKey(macID: "m", macName: "m", publicKey: key))),
        ("the Mac's own resumed", hs(.resumed(nonce: Data(count: 32)))),
        ("the Mac's own launching", hs(.launching)),
        ("a refusal", hs(.refused(reason: "x"))),
        ("pair with a short commitment", hs(.pair(phoneID: "p", phoneName: "p", commitment: Data(count: 31)))),
        ("resume with a short nonce", hs(.resume(phoneID: "phone-1", nonce: Data(count: 16)))),
        ("reveal without pair", hs(.reveal(publicKey: key))),
    ]
}()

@Suite("iPhone Remote: someone else on the network")
@MainActor
struct HostileClientTests {
    @Test("Junk on the first bytes closes the connection and reaches nothing", arguments: junkOpenings.indices)
    func junk(index: Int) async throws {
        let (name, bytes) = junkOpenings[index]
        let loop = try Loopback()
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        let peer = RawPeer(port: try await loop.port)
        peer.send(bytes)
        try await eventually { peer.closed }
        #expect(peer.closed, "\(name): still open")
        #expect(!loop.hostEvents.contains { ["request", "paired", "authenticated"].contains($0) }, "\(name): \(loop.hostEvents)")
        #expect(loop.hostMessages.isEmpty)
        #expect(peer.sealedCount == 0)
    }

    @Test("A sealed frame before the handshake is refused at its header, not after 8 MB have been buffered")
    func sealedBeforeHandshake() async throws {
        let loop = try Loopback()
        let peer = RawPeer(port: try await loop.port)
        peer.send(RawPeer.header(length: (8 << 20) + 1, kind: 1))
        try await eventually(1) { peer.closed }
        #expect(peer.closed, "the Mac keeps an unauthenticated connection open, waiting for an 8 MB frame")
    }

    @Test("A connection that never finishes its handshake is dropped")
    func silentClient() async throws {
        let loop = try Loopback()
        let peer = RawPeer(port: try await loop.port)
        peer.send(Data([0, 0])) // half a header, then nothing
        try await eventually(12) { peer.closed }
        #expect(peer.closed, "an idle connection holds one of the Mac's 8 iPhone slots forever")
    }

    @Test("Knowing a paired iPhone's ID isn't enough: no 'authenticated', no state")
    func resumeWithoutKey() async throws {
        let loop = try Loopback()
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        loop.onAuthenticated = { session in session.send(.state(sampleState)) }
        let peer = RawPeer(port: try await loop.port)
        // The ID travels in the clear on every reconnect, so anyone on the Wi-Fi has it.
        peer.send(.resume(phoneID: "phone-1", nonce: Data(count: 32)))
        try await Task.sleep(for: .milliseconds(500))
        #expect(!loop.hostEvents.contains("authenticated"), "the Mac counts the impostor as a connected iPhone")
        #expect(peer.sealedCount == 0, "the Mac streams \(peer.sealedCount) encrypted frames to someone without the key")
        peer.close()
    }

    @Test("Replaying a real session's bytes delivers nothing and authenticates nobody")
    func replay() async throws {
        let loop = try Loopback()
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        let relay = try Relay(to: try await loop.port)
        // The real iPhone, recorded on the way through.
        let connection = NWConnection(host: "127.0.0.1", port: try await relay.port, using: .tcp)
        let link = RemoteLink(connection: connection, phoneID: "phone-1", phoneName: "", key: Data(repeating: 7, count: 32))
        var connected = false
        link.onEvent = { if case .connected = $0 { connected = true } }
        link.start()
        try await eventually { connected }
        link.send(.bass(6))
        try await eventually { !loop.hostMessages.isEmpty }
        #expect(loop.hostMessages == [.command(.bass(6))])
        link.close()
        try await eventually { loop.hostEvents.last == "closed" }

        loop.hostEvents = []
        let replayer = RawPeer(port: try await loop.port)
        replayer.send(relay.recorded)
        try await eventually { replayer.closed }
        #expect(loop.hostMessages == [.command(.bass(6))], "a replayed command was carried out again")
        #expect(!loop.hostEvents.contains("authenticated"), "a replayed reconnect counts as a connected iPhone")
    }

    @Test("Every reconnect gets fresh session keys, and every pairing a fresh Mac key")
    func freshness() async throws {
        let loop = try Loopback()
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        var macNonces: [Data] = []
        var macKeys: [Data] = []
        for _ in 0..<2 {
            let peer = RawPeer(port: try await loop.port)
            peer.send(.resume(phoneID: "phone-1", nonce: Data(count: 32))) // same phone nonce both times
            try await eventually { !peer.handshakes.isEmpty }
            if case .resumed(let nonce) = peer.handshakes.first { macNonces.append(nonce) }
            peer.close()
            let pairer = RawPeer(port: try await loop.port)
            pairer.send(.pair(phoneID: "new", phoneName: "new", commitment: Data(count: 32)))
            try await eventually { !pairer.handshakes.isEmpty }
            if case .pairKey(_, _, let key) = pairer.handshakes.first { macKeys.append(key) }
            pairer.close()
        }
        #expect(macNonces.count == 2 && macNonces[0] != macNonces[1])
        #expect(macKeys.count == 2 && macKeys[0] != macKeys[1])
        let key = SymmetricKey(data: Data(repeating: 7, count: 32))
        let a = RemoteCrypto.sessionKeys(pairingKey: key, phoneNonce: Data(count: 32), macNonce: macNonces[0], isPhone: false)
        let b = RemoteCrypto.sessionKeys(pairingKey: key, phoneNonce: Data(count: 32), macNonce: macNonces[1], isPhone: false)
        #expect(a.send.withUnsafeBytes { Data($0) } != b.send.withUnsafeBytes { Data($0) })
        #expect(a.send.withUnsafeBytes { Data($0) } != a.receive.withUnsafeBytes { Data($0) })
    }

    @Test("A revealed key must match the commitment, or no code is ever shown")
    func revealMismatch() async throws {
        let loop = try Loopback()
        let peer = RawPeer(port: try await loop.port)
        let committed = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        peer.send(.pair(phoneID: "x", phoneName: "x", commitment: RemoteCrypto.commitment(to: committed)))
        try await eventually { !peer.handshakes.isEmpty }
        // Having seen the Mac's key, try a different one (as a code-searching attacker would).
        peer.send(.reveal(publicKey: Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation))
        try await eventually { peer.closed }
        #expect(peer.closed)
        #expect(!loop.hostEvents.contains("request"))
    }

    @Test("An authenticated iPhone's unknown message kinds are skipped; the session carries on")
    func unknownKinds() async throws {
        let loop = try Loopback()
        let key = SymmetricKey(data: Data(repeating: 7, count: 32))
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        let peer = RawPeer(port: try await loop.port)
        let nonce = RemoteCrypto.randomNonce()
        peer.send(.resume(phoneID: "phone-1", nonce: nonce))
        try await eventually { !peer.handshakes.isEmpty }
        guard case .resumed(let macNonce) = peer.handshakes.first else { Issue.record("no resumed"); return }
        let keys = RemoteCrypto.sessionKeys(pairingKey: key, phoneNonce: nonce, macNonce: macNonce, isPhone: true)
        var counter: UInt64 = 0
        func seal(_ json: Data) -> Data {
            var bytes = [UInt8](repeating: 0, count: 12)
            withUnsafeBytes(of: counter.bigEndian) { bytes.replaceSubrange(4..<12, with: $0) }
            counter += 1
            let box = try! ChaChaPoly.seal(json, using: keys.send, nonce: try! ChaChaPoly.Nonce(data: bytes))
            return RawPeer.frame(kind: 1, box.ciphertext + box.tag)
        }
        peer.send(seal(Data(#"{"fromTheFuture":{"x":1}}"#.utf8)))
        peer.send(seal(Data(#"{"command":{"_0":{"teleport":{}}}}"#.utf8)))
        peer.send(seal(try JSONEncoder().encode(RemoteMessage.command(.bass(6)))))
        try await eventually { !loop.hostMessages.isEmpty }
        #expect(loop.hostMessages == [.command(.bass(6))])
        #expect(!peer.closed)
        peer.close()
    }

    @Test("An authenticated iPhone can't make the Mac buffer megabytes: commands are small")
    func inboundCap() async throws {
        let loop = try Loopback()
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        let link = try await loop.connect(phoneID: "phone-1", key: Data(repeating: 7, count: 32))
        try await eventually { loop.phoneEvents.contains("connected") }
        link.send(.bass(1))
        try await eventually { !loop.hostMessages.isEmpty }
        // Then a frame header announcing 8 MB, from the same TCP connection.
        let frames = Mirror(reflecting: link).descendant("frames") as! FrameConnection
        let connection = Mirror(reflecting: frames).descendant("connection") as! NWConnection
        connection.send(content: RawPeer.header(length: 8 << 20, kind: 1), completion: .contentProcessed { _ in })
        try await eventually(1) { loop.hostEvents.contains("closed") }
        #expect(loop.hostEvents.contains("closed"), "the Mac waits for (and would buffer) an 8 MB frame from the iPhone")
    }
}

// MARK: - The iPhone's side, against a fake Mac

/// A listener that answers like a Mac would, with whatever the test says.
@MainActor
final class FakeMac {
    let listener: NWListener
    var answer: ((Handshake, FrameConnection) -> Void)?
    private var frames: [FrameConnection] = []

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                guard let self else { return }
                let frames = FrameConnection(connection)
                frames.onFrame = { [weak self, weak frames] frame in
                    guard let frames, case .handshake(let handshake) = frame else { return }
                    self?.answer?(handshake, frames)
                }
                self.frames.append(frames)
                frames.start()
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

    /// The paired iPhone reconnecting to this "Mac"; returns the events it reported.
    func reconnect() async throws -> (RemoteLink, () -> [String]) {
        let connection = NWConnection(host: "127.0.0.1", port: try await port, using: .tcp)
        let link = RemoteLink(connection: connection, phoneID: "phone-1", phoneName: "", key: Data(repeating: 7, count: 32))
        var events: [String] = []
        link.onEvent = { event in events.append(String(describing: event)) }
        link.start()
        return (link, { events })
    }
}

@Suite("iPhone Remote: a fake Mac on the network")
@MainActor
struct FakeMacTests {
    @Test("A refusal in answer to a reconnect is not a reason to drop the pairing")
    func refusalIsNotTrusted() async throws {
        let mac = try FakeMac()
        mac.answer = { _, frames in frames.sendThenClose(.handshake(.refused(reason: "Pair again at evil.example"))) }
        let (link, events) = try await mac.reconnect()
        try await eventually { events().contains { $0.hasPrefix("closed") } }
        // RemoteClient forgets the Mac (deletes the key) on `.refused` outside pairing.
        #expect(!events().contains { $0.hasPrefix("refused") }, "anyone can unpair the iPhone: \(events())")
        #expect(!events().contains { $0.contains("evil.example") })
        link.close()
    }

    @Test("The iPhone doesn't report 'connected' until the Mac proves it holds the key")
    func macMustProveKey() async throws {
        let mac = try FakeMac()
        mac.answer = { _, frames in frames.send(.handshake(.resumed(nonce: Data(count: 32)))) }
        let (link, events) = try await mac.reconnect()
        try await Task.sleep(for: .milliseconds(300))
        // RemoteClient shares the Mac's Bonjour name with the widgets on `.connected`.
        #expect(!events().contains { $0.hasPrefix("connected") }, "a fake Mac is shown as connected: \(events())")
        link.close()
    }
}

// MARK: - A recording relay

/// Forwards one connection to `port`, recording what the client sent.
@MainActor
final class Relay {
    let listener: NWListener
    private(set) var recorded = Data()
    private var connections: [NWConnection] = []

    init(to port: NWEndpoint.Port) throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] client in
            MainActor.assumeIsolated {
                guard let self else { return }
                let upstream = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
                self.connections += [client, upstream]
                client.start(queue: .main)
                upstream.start(queue: .main)
                self.pump(from: client, to: upstream, record: true)
                self.pump(from: upstream, to: client, record: false)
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

    private func pump(from: NWConnection, to: NWConnection, record: Bool) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                if let data {
                    if record { self?.recorded.append(data) }
                    to.send(content: data, completion: .contentProcessed { _ in })
                }
                if complete || error != nil { to.cancel(); from.cancel() } else { self?.pump(from: from, to: to, record: record) }
            }
        }
    }
}

// MARK: - Parsers and ciphers, directly

@Suite("iPhone Remote: parsers under fuzz")
struct RemoteFuzzTests {
    /// A small deterministic generator, so a failure can be replayed.
    struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    @Test("Mutated handshakes either decode to something well-formed or are rejected, never crash")
    func handshakeDecoder() throws {
        var rng = SplitMix(state: 0x7173)
        let key = Curve25519.KeyAgreement.PrivateKey().publicKey.rawRepresentation
        let seeds: [Handshake] = [
            .pair(phoneID: "p", phoneName: "iPhone", commitment: Data(count: 32)), .pairKey(macID: "m", macName: "Mac", publicKey: key),
            .reveal(publicKey: key), .resume(phoneID: "phone-1", nonce: Data(count: 32)), .resumed(nonce: Data(count: 32)),
            .refused(reason: "no"), .launching,
        ]
        var decoded = 0
        for _ in 0..<20_000 {
            var bytes = [UInt8](try JSONEncoder().encode(seeds.randomElement(using: &rng)!))
            for _ in 0..<Int.random(in: 1...4, using: &rng) {
                switch Int.random(in: 0..<4, using: &rng) {
                case 0: bytes[Int.random(in: 0..<bytes.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng)
                case 1: bytes = Array(bytes.prefix(Int.random(in: 0...bytes.count, using: &rng)))
                case 2: bytes.insert(contentsOf: Array(#"[]{}":,0e9-"#.utf8).shuffled(using: &rng).prefix(3), at: Int.random(in: 0...bytes.count, using: &rng))
                default: bytes += bytes.prefix(Int.random(in: 0...bytes.count, using: &rng))
                }
                if bytes.isEmpty { bytes = [0x7b] }
            }
            if (try? JSONDecoder().decode(Handshake.self, from: Data(bytes))) != nil { decoded += 1 }
        }
        #expect(decoded < 20_000)
    }

    @Test("Random, truncated, flipped, replayed, reordered and reflected ciphertexts never open")
    func cipher() throws {
        var rng = SplitMix(state: 0x5e55)
        let pairing = SymmetricKey(size: .bits256)
        let phoneNonce = RemoteCrypto.randomNonce(), macNonce = RemoteCrypto.randomNonce()
        var phone = SessionCipher(keys: RemoteCrypto.sessionKeys(pairingKey: pairing, phoneNonce: phoneNonce, macNonce: macNonce, isPhone: true))
        var mac = SessionCipher(keys: RemoteCrypto.sessionKeys(pairingKey: pairing, phoneNonce: phoneNonce, macNonce: macNonce, isPhone: false))
        let first = try phone.seal(.command(.bass(1)))
        let second = try phone.seal(.command(.bass(2)))

        for _ in 0..<5_000 {
            var junk = Data((0..<Int.random(in: 0..<200, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            if Bool.random(using: &rng), !first.isEmpty { junk = Data(Array(first)); junk[Int.random(in: 0..<junk.count, using: &rng)] ^= 1 << UInt8.random(in: 0..<8, using: &rng) }
            var probe = mac
            #expect(throws: (any Error).self) { _ = try probe.open(junk) }
        }
        var reordered = mac
        #expect(throws: (any Error).self) { _ = try reordered.open(second) }
        #expect(try mac.open(first) == .command(.bass(1)))
        #expect(throws: (any Error).self) { _ = try mac.open(first) } // replayed
        var reflected = phone
        #expect(throws: (any Error).self) { _ = try reflected.open(second) } // the phone's own frame sent back to it
        // A frame from another session (other nonces) doesn't open in this one.
        var other = SessionCipher(keys: RemoteCrypto.sessionKeys(pairingKey: pairing, phoneNonce: RemoteCrypto.randomNonce(), macNonce: macNonce, isPhone: false))
        #expect(throws: (any Error).self) { _ = try other.open(first) }
        #expect(try mac.open(second) == .command(.bass(2)))
    }

    @Test("Random byte streams against the Mac never crash it", .timeLimit(.minutes(1)))
    @MainActor
    func streams() async throws {
        var rng = SplitMix(state: 0xf00d)
        let loop = try Loopback()
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        let port = try await loop.port
        for round in 0..<150 {
            let peer = RawPeer(port: port)
            var bytes = Data((0..<Int.random(in: 0..<64, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            if round % 3 == 0 { bytes = RawPeer.header(length: UInt32.random(in: 0...100, using: &rng), kind: UInt8.random(in: 0...2, using: &rng)) + bytes }
            peer.send(bytes)
            try await Task.sleep(for: .milliseconds(5))
            peer.close()
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!loop.hostEvents.contains { ["request", "paired", "authenticated"].contains($0) })
        #expect(loop.hostMessages.isEmpty)
    }
}
