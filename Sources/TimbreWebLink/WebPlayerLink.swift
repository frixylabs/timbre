import Foundation
import Network
import Synchronization

/// The line between Timbre and its Safari extension: one JSON request, one JSON reply, over
/// the Mac's loopback interface only, so nothing on the network can reach it. Timbre also
/// checks the code signature of whoever connects (`LinkPeer`), so other apps on the Mac
/// can't use it either.
///
/// Each message is "TMBW", a 4-byte big-endian length, then that many bytes of JSON. The
/// magic and the length cap make anything else that knocks on the port, such as a web
/// page's HTTP request, fail on its first bytes.
///
/// Compiled into Timbre as a module and straight into the Safari extension's handler.
public enum WebPlayerLink {
    public static let port: UInt16 = 52731
    static let magic = Data("TMBW".utf8)
    static let maxLength = 2 << 20

    public static func frame(_ json: Data) -> Data {
        var data = magic
        withUnsafeBytes(of: UInt32(json.count).bigEndian) { data.append(contentsOf: $0) }
        data.append(json)
        return data
    }

    /// Reads one message; nil when the connection fails or sends anything else.
    public static func receive(on connection: NWConnection, completion: @escaping @Sendable (Data?) -> Void) {
        connection.receive(minimumIncompleteLength: 8, maximumLength: 8) { header, _, _, error in
            guard error == nil, let header, header.count == 8, header.prefix(4).elementsEqual(magic) else { return completion(nil) }
            let length = header.suffix(4).reduce(0) { $0 << 8 | Int($1) }
            guard length <= maxLength else { return completion(nil) }
            guard length > 0 else { return completion(Data()) }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, error in
                guard error == nil, let body, body.count == length else { return completion(nil) }
                completion(body)
            }
        }
    }

    /// Sends `json` to Timbre and hands back its reply: nil when Timbre isn't running or
    /// doesn't answer within `timeout` seconds.
    public static func exchange(_ json: Data, timeout: TimeInterval, completion: @escaping @Sendable (Data?) -> Void) {
        exchange(json, port: port, timeout: timeout, completion: completion)
    }

    /// `exchange` with a loopback port of the caller's choosing (tests).
    public static func exchange(_ json: Data, port: UInt16, timeout: TimeInterval, completion: @escaping @Sendable (Data?) -> Void) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: parameters)
        let queue = DispatchQueue(label: "app.timbre.weblink")
        let done = Mutex(false)
        let finish: @Sendable (Data?) -> Void = { reply in
            guard done.withLock({ finished in defer { finished = true }; return !finished }) else { return }
            connection.cancel()
            completion(reply)
        }
        queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: frame(json), completion: .contentProcessed { error in
                    if error != nil { finish(nil) }
                })
                receive(on: connection, completion: finish)
            // Refused (Timbre isn't running) shows up as waiting.
            case .waiting, .failed: finish(nil)
            default: break
            }
        }
        connection.start(queue: queue)
    }
}
