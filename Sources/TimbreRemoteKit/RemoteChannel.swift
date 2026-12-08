import CryptoKit
import Foundation
import Network

/// One frame on the wire: 4-byte length, 1-byte kind, payload.
enum Frame: Equatable {
    case handshake(Handshake)
    case sealed(Data)
}

/// Length-prefixed frames over a TCP connection. Callbacks arrive on the main actor.
@MainActor
final class FrameConnection {
    private let connection: NWConnection
    private var buffer = Data()
    private var closed = false
    var onReady: (() -> Void)?
    var onFrame: ((Frame) -> Void)?
    var onClose: (() -> Void)?
    /// Until set, a sealed frame closes the connection on its header, before any of it
    /// is buffered: nothing encrypted is expected before the handshake.
    var acceptsSealed = true

    /// Handshake frames are small; sealed ones carry the stage picture at most.
    private static let maxHandshake = 4_096
    /// The largest sealed frame this end accepts: the iPhone takes pictures (8 MB), the
    /// Mac only commands (`RemoteHostSession` passes 64 KB).
    private let maxSealed: Int

    init(_ connection: NWConnection, maxSealed: Int = 8 << 20) {
        self.connection = connection
        self.maxSealed = maxSealed
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: self?.onReady?()
                case .failed, .cancelled: self?.finish()
                // Refused, timed out or no route: Network would retry quietly forever, and the
                // iPhone would sit on "Connecting…". Its callers retry in their own way.
                case .waiting: self?.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
        receive()
    }

    /// Sends `frame`, then closes the connection once it has gone out.
    func sendThenClose(_ frame: Frame) {
        send(frame) { [weak self] in self?.close() }
    }

    func send(_ frame: Frame, then: (@MainActor () -> Void)? = nil) {
        guard !closed else { return }
        let (kind, payload): (UInt8, Data)
        switch frame {
        case .handshake(let message): (kind, payload) = (0, (try? JSONEncoder().encode(message)) ?? Data())
        case .sealed(let data): (kind, payload) = (1, data)
        }
        var header = withUnsafeBytes(of: UInt32(payload.count + 1).bigEndian) { Data($0) }
        header.append(kind)
        connection.send(content: header + payload, completion: .contentProcessed { _ in
            guard let then else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { then() } }
        })
    }

    func close() {
        guard !closed else { return }
        connection.cancel()
        finish()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        onClose?()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data { self.buffer.append(data) }
                guard self.drain() else { self.close(); return }
                if isComplete || error != nil { self.close() } else { self.receive() }
            }
        }
    }

    /// Delivers every complete frame in the buffer; false on a malformed one.
    private func drain() -> Bool {
        while buffer.count >= 5 {
            let length = Int(buffer.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
            let kind = buffer[buffer.startIndex + 4]
            guard length >= 1, length - 1 <= (kind == 0 ? Self.maxHandshake : maxSealed), kind == 0 || (kind == 1 && acceptsSealed) else { return false }
            guard buffer.count >= 4 + length else { return true }
            let payload = buffer.subdata(in: (buffer.startIndex + 5)..<(buffer.startIndex + 4 + length))
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + 4 + length))
            if kind == 0 {
                guard let message = try? JSONDecoder().decode(Handshake.self, from: payload) else { return false }
                onFrame?(.handshake(message))
            } else {
                onFrame?(.sealed(payload))
            }
            if closed { return true }
        }
        return true
    }
}

// MARK: - iPhone side

/// The iPhone's end of a connection to a Mac: pairs (numeric comparison) or resumes
/// with the key from an earlier pairing, then exchanges encrypted messages.
@MainActor
public final class RemoteLink {
    public enum Event {
        /// Show this code; the person checks it matches the Mac's and allows it there.
        case pairingCode(String)
        /// Pairing done: keep `key` (in the Keychain) to reconnect later.
        case paired(macID: String, macName: String, key: Data)
        /// Encrypted session established: the Mac has proved it holds the key.
        case connected
        case message(RemoteMessage)
        /// Pairing declined on the Mac.
        case refused(String)
        /// A reconnect was turned away. This comes in the clear, so anyone on the network
        /// can send it: show it, but keep the pairing until the person removes it.
        case notRecognized
        /// Timbre is starting on the Mac (its helper answered); connect again shortly.
        case launching
        case closed
    }

    public var onEvent: ((Event) -> Void)?
    private let frames: FrameConnection
    private let phoneID: String
    private let phoneName: String
    private var pairingKey: SymmetricKey?
    private var ephemeral: Curve25519.KeyAgreement.PrivateKey?
    private var resumeNonce = Data()
    private var cipher: SessionCipher?
    private var awaitingPaired = false
    /// After a reconnect, until the Mac's first message opens with this session's key.
    private var awaitingMacProof = false

    /// `key` from an earlier pairing reconnects; nil starts a new pairing.
    public init(connection: NWConnection, phoneID: String, phoneName: String, key: Data?) {
        frames = FrameConnection(connection)
        self.phoneID = phoneID
        self.phoneName = phoneName
        pairingKey = key.map { SymmetricKey(data: $0) }
    }

    public func start() {
        frames.onReady = { [weak self] in self?.begin() }
        frames.onFrame = { [weak self] frame in self?.handle(frame) }
        frames.onClose = { [weak self] in self?.onEvent?(.closed) }
        frames.start()
    }

    public func send(_ command: RemoteCommand) {
        guard var cipher, !awaitingPaired, !awaitingMacProof, let sealed = try? cipher.seal(.command(command)) else { return }
        self.cipher = cipher
        frames.send(.sealed(sealed))
    }

    public func close() { frames.close() }

    private func begin() {
        if pairingKey != nil {
            resumeNonce = RemoteCrypto.randomNonce()
            frames.send(.handshake(.resume(phoneID: phoneID, nonce: resumeNonce)))
        } else {
            let key = Curve25519.KeyAgreement.PrivateKey()
            ephemeral = key
            frames.send(.handshake(.pair(phoneID: phoneID, phoneName: phoneName,
                                         commitment: RemoteCrypto.commitment(to: key.publicKey.rawRepresentation))))
        }
    }

    private func handle(_ frame: Frame) {
        switch frame {
        case .handshake(.pairKey(_, _, let macPublic)):
            guard let ephemeral, cipher == nil else { return fail() }
            let phonePublic = ephemeral.publicKey.rawRepresentation
            guard let key = try? RemoteCrypto.pairingKey(own: ephemeral, peer: macPublic, phonePublic: phonePublic, macPublic: macPublic) else { return fail() }
            pairingKey = key
            cipher = SessionCipher(keys: RemoteCrypto.sessionKeys(pairingKey: key, phoneNonce: RemoteCrypto.commitment(to: phonePublic),
                                                                   macNonce: macPublic, isPhone: true))
            awaitingPaired = true
            frames.send(.handshake(.reveal(publicKey: phonePublic)))
            onEvent?(.pairingCode(RemoteCrypto.code(for: key)))
        case .handshake(.resumed(let macNonce)):
            guard let pairingKey, cipher == nil, ephemeral == nil, macNonce.count == 32 else { return fail() }
            var cipher = SessionCipher(keys: RemoteCrypto.sessionKeys(pairingKey: pairingKey, phoneNonce: resumeNonce, macNonce: macNonce, isPhone: true))
            // Proves this iPhone holds the key (the Mac sends nothing until it opens), and
            // the Mac's first message proves the same back before this reports `.connected`.
            guard let hello = try? cipher.seal(.hello) else { return fail() }
            self.cipher = cipher
            awaitingMacProof = true
            frames.send(.sealed(hello))
        case .handshake(.refused(let reason)):
            if ephemeral == nil {
                onEvent?(.notRecognized)
            } else {
                // Shown on screen, and unauthenticated: one short line at most.
                var shown = String.UnicodeScalarView()
                shown.append(contentsOf: reason.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(120))
                onEvent?(.refused(String(shown)))
            }
            frames.close()
        case .handshake(.launching):
            onEvent?(.launching)
            frames.close()
        case .sealed(let data):
            guard var cipher else { return fail() }
            let opened: RemoteMessage?
            do { opened = try cipher.open(data) } catch { return fail() }
            self.cipher = cipher
            if awaitingMacProof {
                awaitingMacProof = false
                onEvent?(.connected)
            }
            guard let message = opened, message != .hello else { return } // or a kind this version doesn't know
            if awaitingPaired {
                // The first sealed message proves the Mac holds the same key.
                guard case .paired(let macID, let macName) = message, let pairingKey else { return fail() }
                awaitingPaired = false
                onEvent?(.paired(macID: macID, macName: macName, key: pairingKey.withUnsafeBytes { Data($0) }))
                onEvent?(.connected)
            } else {
                onEvent?(.message(message))
            }
        default:
            fail()
        }
    }

    private func fail() { frames.close() }
}

// MARK: - Mac side

/// The Mac's end of one iPhone's connection.
@MainActor
public final class RemoteHostSession {
    public enum Event {
        /// A new iPhone wants to pair. Show `code`, ask the person, then call `decide`.
        case pairingRequest(phoneName: String, code: String, decide: (Bool) -> Void)
        /// A pairing was allowed: keep `key` for `phoneID`.
        case paired(phoneID: String, phoneName: String, key: Data)
        /// The iPhone proved it holds its key; messages can flow.
        case authenticated(phoneID: String)
        case message(RemoteMessage)
        case closed
    }

    public var onEvent: ((Event) -> Void)?
    private let frames: FrameConnection
    private let macID: String
    private let macName: String
    private let keyForPhone: (String) -> Data?
    private var cipher: SessionCipher?
    private var pairing: (phoneID: String, phoneName: String, commitment: Data, key: Curve25519.KeyAgreement.PrivateKey)?
    private var decided = false
    /// After a reconnect, until the iPhone's first message opens with this session's key.
    private var awaitingProof = false
    /// Set once the person is being asked about a pairing (they have a minute).
    private var asking = false
    public private(set) var phoneID: String?

    /// How long a connection may take to reconnect or reach the pairing question.
    static var handshakeTimeout: Duration = .seconds(10)
    /// An iPhone only ever sends commands.
    static let maxInbound = 64 << 10

    public init(connection: NWConnection, macID: String, macName: String, keyForPhone: @escaping (String) -> Data?) {
        frames = FrameConnection(connection, maxSealed: Self.maxInbound)
        frames.acceptsSealed = false
        self.macID = macID
        self.macName = macName
        self.keyForPhone = keyForPhone
    }

    public func start() {
        frames.onFrame = { [weak self] frame in self?.handle(frame) }
        frames.onClose = { [weak self] in self?.onEvent?(.closed) }
        frames.start()
        // A connection that neither proves a key nor reaches the pairing question in time
        // is dropped, so idle connections can't hold the Mac's few iPhone slots.
        let timeout = Self.handshakeTimeout
        Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !self.isAuthenticated, !self.asking else { return }
            self.fail()
        }
    }

    public var isAuthenticated: Bool { cipher != nil && phoneID != nil && pairing == nil && !awaitingProof }

    public func send(_ message: RemoteMessage) {
        guard isAuthenticated, var cipher, let sealed = try? cipher.seal(message) else { return }
        self.cipher = cipher
        frames.send(.sealed(sealed))
    }

    public func close() { frames.close() }

    private func handle(_ frame: Frame) {
        switch frame {
        case .handshake(.pair(let phoneID, let phoneName, let commitment)):
            guard pairing == nil, cipher == nil, commitment.count == 32 else { return fail() }
            let key = Curve25519.KeyAgreement.PrivateKey()
            pairing = (phoneID, String(phoneName.prefix(64)), commitment, key)
            frames.send(.handshake(.pairKey(macID: macID, macName: macName, publicKey: key.publicKey.rawRepresentation)))
        case .handshake(.reveal(let phonePublic)):
            guard let pairing, cipher == nil, RemoteCrypto.commitment(to: phonePublic) == pairing.commitment else { return fail() }
            let macPublic = pairing.key.publicKey.rawRepresentation
            guard let key = try? RemoteCrypto.pairingKey(own: pairing.key, peer: phonePublic, phonePublic: phonePublic, macPublic: macPublic) else { return fail() }
            cipher = SessionCipher(keys: RemoteCrypto.sessionKeys(pairingKey: key, phoneNonce: pairing.commitment, macNonce: macPublic, isPhone: false))
            asking = true
            onEvent?(.pairingRequest(phoneName: pairing.phoneName, code: RemoteCrypto.code(for: key)) { [weak self] allowed in
                self?.decide(allowed, key: key)
            })
        case .handshake(.resume(let phoneID, let nonce)):
            guard pairing == nil, cipher == nil, nonce.count == 32 else { return fail() }
            guard let stored = keyForPhone(phoneID) else {
                return frames.sendThenClose(.handshake(.refused(reason: "This iPhone isn’t paired with this Mac any more.")))
            }
            let macNonce = RemoteCrypto.randomNonce()
            cipher = SessionCipher(keys: RemoteCrypto.sessionKeys(pairingKey: SymmetricKey(data: stored), phoneNonce: nonce,
                                                                   macNonce: macNonce, isPhone: false))
            self.phoneID = phoneID
            // Knowing the ID isn't enough (it travels in the clear): the iPhone's first
            // sealed message must open with this session's key before anything is sent.
            awaitingProof = true
            frames.acceptsSealed = true
            frames.send(.handshake(.resumed(nonce: macNonce)))
        case .sealed(let data):
            // Before the person allows a pairing, nothing from the iPhone is accepted.
            guard isAuthenticated || awaitingProof, var cipher, let phoneID else { return fail() }
            let opened: RemoteMessage?
            do { opened = try cipher.open(data) } catch { return fail() }
            self.cipher = cipher
            if awaitingProof {
                awaitingProof = false
                send(.hello) // and the Mac proves the same back
                onEvent?(.authenticated(phoneID: phoneID))
            }
            if let message = opened, message != .hello { onEvent?(.message(message)) }
        default:
            fail()
        }
    }

    private func decide(_ allowed: Bool, key: SymmetricKey) {
        guard !decided, let pairing else { return }
        decided = true
        guard allowed else {
            return frames.sendThenClose(.handshake(.refused(reason: "Pairing wasn’t allowed on the Mac.")))
        }
        self.pairing = nil
        phoneID = pairing.phoneID
        frames.acceptsSealed = true
        onEvent?(.paired(phoneID: pairing.phoneID, phoneName: pairing.phoneName, key: key.withUnsafeBytes { Data($0) }))
        send(.paired(macID: macID, macName: macName))
        onEvent?(.authenticated(phoneID: pairing.phoneID))
    }

    private func fail() { frames.close() }
}

// MARK: - Mac helper

/// What the Mac's helper does while Timbre isn't running: when a paired iPhone reconnects,
/// tells it that Timbre is starting and calls `launch`; anyone else is hung up on. It
/// knows no keys, so it can't control anything itself.
@MainActor
public enum RemoteLaunchAnswer {
    /// `isPaired` says whether a phone ID is one Timbre paired with.
    public static func answer(_ connection: NWConnection, isPaired: @escaping (String) -> Bool, launch: @escaping () -> Void) {
        let frames = FrameConnection(connection, maxSealed: 0)
        frames.acceptsSealed = false
        frames.onFrame = { [weak frames] frame in
            guard let frames else { return }
            switch frame {
            case .handshake(.resume(let phoneID, let nonce)) where nonce.count == 32 && isPaired(phoneID):
                frames.sendThenClose(.handshake(.launching))
                launch()
            case .handshake(.pair):
                frames.sendThenClose(.handshake(.refused(reason: "Open Timbre on the Mac to pair.")))
            default:
                frames.close()
            }
        }
        frames.start()
        // Gone after ten seconds whatever happens.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { frames.close() }
    }
}
