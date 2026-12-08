import Darwin
import Foundation
import Security
import Synchronization

/// Who is on the other end of a connection to the Safari link (`WebPlayerBridge`).
///
/// The port is on the loopback interface, so only programs on this Mac reach it, but any of
/// them could, App Store apps included. So Timbre finds the process that owns the other end
/// and checks its code signature: only Timbre's own Safari extension, signed by the same
/// team as Timbre, gets through.
enum LinkPeer {
    /// The extension's bundle IDs: built into Timbre, or the separate "Timbre for Safari" app.
    private static let extensionIDs = ["app.timbre.mac.safari", "app.timbre.safari.extension"]

    /// Signed by Timbre's own team (nil for an ad hoc or self-signed build).
    private static let team: String? = {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any] else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }()

    /// What the other end must satisfy: Apple-issued, signed by Timbre's own team, and one of
    /// the extension's bundle IDs. A build without a team (ad hoc or self-signed) can't ask
    /// for that, so it lets nobody in (fail closed); Safari wouldn't load its extension anyway.
    // Immutable once created, so sharing it across threads is fine.
    nonisolated(unsafe) private static let requirement: SecRequirement? = {
        guard let team else { return nil }
        let identifiers = extensionIDs.map { "identifier \"\($0)\"" }.joined(separator: " or ")
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and (\(identifiers))"
        var requirement: SecRequirement?
        return SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess ? requirement : nil
    }()

    /// A token bucket that bounds how often the expensive whole-process scan runs. Each
    /// scan walks every process on the Mac (`proc_listallpids` + `proc_pidpath`), so a flood
    /// of loopback connections, each triggering one, can pin a CPU core. The real extension
    /// opens only a couple of connections and reconnects rarely, so it is never throttled in
    /// normal use; once it has been validated its PID is cached and skips the bucket entirely.
    struct ScanThrottle {
        private let capacity: Double
        private let refillPerSecond: Double
        private var tokens: Double
        private var last: TimeInterval

        init(capacity: Double = 40, refillPerSecond: Double = 40, now: TimeInterval) {
            self.capacity = capacity
            self.refillPerSecond = refillPerSecond
            self.tokens = capacity
            self.last = now
        }

        /// Consumes one token, refilling for the time since the last call; false when empty.
        mutating func allow(now: TimeInterval) -> Bool {
            tokens = min(capacity, tokens + max(0, now - last) * refillPerSecond)
            last = now
            guard tokens >= 1 else { return false }
            tokens -= 1
            return true
        }
    }

    /// The scan throttle and the small cache of recently-validated extension PIDs, together
    /// under one lock. The cache is only an optimisation: a cached PID's signature is always
    /// re-checked, so a reused PID or a PID that is no longer the extension can never slip
    /// through.
    private struct Gate: Sendable { var throttle: ScanThrottle; var cache: [pid_t] }
    private static let gate = Mutex(Gate(throttle: ScanThrottle(now: Date().timeIntervalSinceReferenceDate), cache: []))
    private static let cacheLimit = 8

    /// True when the process holding the loopback socket whose local port is `peerPort`
    /// (connected to `serverPort`) is Timbre's Safari extension. Runs off the main thread:
    /// it looks through the extension's processes.
    nonisolated static func isTimbreExtension(peerPort: UInt16, serverPort: UInt16) -> Bool {
        guard let requirement else { return false }
        // Fast path: a process validated moments ago that still holds this connection. This
        // avoids the whole-process scan for the extension's own reconnects, and means a
        // connection flood can't starve the already-paired extension by draining the bucket.
        for pid in gate.withLock({ $0.cache }) where owns(pid: pid, localPort: peerPort, remotePort: serverPort) {
            if validate(pid: pid, requirement: requirement) { return true }
        }
        // Otherwise the expensive scan runs only while the bucket has a token.
        let now = Date().timeIntervalSinceReferenceDate
        guard gate.withLock({ $0.throttle.allow(now: now) }) else { return false }
        for pid in candidatePIDs() where owns(pid: pid, localPort: peerPort, remotePort: serverPort) {
            let ok = validate(pid: pid, requirement: requirement)
            if ok {
                gate.withLock {
                    if !$0.cache.contains(pid) {
                        $0.cache.append(pid)
                        if $0.cache.count > cacheLimit { $0.cache.removeFirst() }
                    }
                }
            }
            return ok
        }
        return false
    }

    /// Whether `pid` is a process that satisfies `requirement` (Timbre's own team and the
    /// extension's identifier, anchored to Apple).
    private static func validate(pid: pid_t, requirement: SecRequirement) -> Bool {
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// Processes running an app extension (the cheap first filter; the signature decides).
    private static func candidatePIDs() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard filled > 0 else { return [] }
        var path = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        return pids.prefix(Int(filled)).filter { pid in
            guard pid > 0, proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
            return String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self).contains(".appex/")
        }
    }

    /// Whether `pid` has a TCP socket from `localPort` to `remotePort`.
    private static func owns(pid: pid_t, localPort: UInt16, remotePort: UInt16) -> Bool {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return false }
        let capacity = Int(size) / MemoryLayout<proc_fdinfo>.stride
        var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, size)
        guard filled > 0 else { return false }
        for fd in fds.prefix(Int(filled) / MemoryLayout<proc_fdinfo>.stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let read = proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &info, Int32(MemoryLayout<socket_fdinfo>.stride))
            guard read == Int32(MemoryLayout<socket_fdinfo>.stride), info.psi.soi_kind == SOCKINFO_TCP else { continue }
            let tcp = info.psi.soi_proto.pri_tcp.tcpsi_ini
            // Ports are in network byte order in the low 16 bits.
            let local = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.insi_lport))
            let remote = UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.insi_fport))
            if local == localPort && remote == remotePort { return true }
        }
        return false
    }
}
