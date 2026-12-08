import CryptoKit
import Foundation

enum RemoteCryptoError: Error, Equatable {
    case badCommitment, badKey, badMessage
}

/// The cryptography behind iPhone Remote: X25519 key agreement for pairing, a
/// short code both screens show, and per-session ChaCha20-Poly1305 keys.
enum RemoteCrypto {
    static func commitment(to publicKey: Data) -> Data { Data(SHA256.hash(data: publicKey)) }

    /// The key a Mac and an iPhone share from a pairing on.
    static func pairingKey(own: Curve25519.KeyAgreement.PrivateKey, peer: Data, phonePublic: Data, macPublic: Data) throws -> SymmetricKey {
        guard let peerKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peer) else { throw RemoteCryptoError.badKey }
        let secret = try own.sharedSecretFromKeyAgreement(with: peerKey)
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: phonePublic + macPublic,
                                              sharedInfo: Data("timbre-remote-pairing-v1".utf8), outputByteCount: 32)
    }

    /// The six-digit code both screens show for a pairing, e.g. "482 913".
    static func code(for key: SymmetricKey) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("timbre-remote-code".utf8), using: key)
        let value = Data(mac).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        let digits = String(format: "%06u", value)
        return digits.prefix(3) + " " + digits.suffix(3)
    }

    /// One session's keys, one per direction, from the pairing key and both sides' nonces.
    static func sessionKeys(pairingKey: SymmetricKey, phoneNonce: Data, macNonce: Data, isPhone: Bool) -> (send: SymmetricKey, receive: SymmetricKey) {
        func derive(_ label: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: pairingKey, salt: phoneNonce + macNonce,
                                   info: Data("timbre-remote-\(label)-v1".utf8), outputByteCount: 32)
        }
        let toMac = derive("to-mac"), toPhone = derive("to-phone")
        return isPhone ? (toMac, toPhone) : (toPhone, toMac)
    }

    static func randomNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }
}

/// Seals and opens one session's messages. Each direction numbers its messages, and
/// the number is the nonce: a message replayed, dropped or reordered fails to open.
struct SessionCipher {
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private var sent: UInt64 = 0
    private var received: UInt64 = 0

    init(keys: (send: SymmetricKey, receive: SymmetricKey)) {
        sendKey = keys.send
        receiveKey = keys.receive
    }

    private static func nonce(_ counter: UInt64) -> ChaChaPoly.Nonce {
        var bytes = [UInt8](repeating: 0, count: 12)
        withUnsafeBytes(of: counter.bigEndian) { bytes.replaceSubrange(4..<12, with: $0) }
        return try! ChaChaPoly.Nonce(data: bytes)
    }

    mutating func seal(_ message: RemoteMessage) throws -> Data {
        let plain = try JSONEncoder().encode(message)
        let box = try ChaChaPoly.seal(plain, using: sendKey, nonce: Self.nonce(sent))
        sent += 1
        return box.ciphertext + box.tag
    }

    /// Opens the next message. Throws if it wasn't sealed with this session's key (or
    /// arrived out of order); returns nil for a genuine message of a kind this version
    /// doesn't know yet, so newer and older apps keep talking.
    mutating func open(_ sealed: Data) throws -> RemoteMessage? {
        guard sealed.count >= 16 else { throw RemoteCryptoError.badMessage }
        let box = try ChaChaPoly.SealedBox(nonce: Self.nonce(received), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16))
        let plain = try ChaChaPoly.open(box, using: receiveKey)
        received += 1
        return try? JSONDecoder().decode(RemoteMessage.self, from: plain)
    }
}
