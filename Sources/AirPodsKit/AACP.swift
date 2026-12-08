import Foundation

/// Noise control on AirPods, as the protocol numbers it.
public enum AirPodsListeningMode: UInt8, Sendable, CaseIterable {
    case off = 1
    case noiseCancellation = 2
    case transparency = 3
    case adaptive = 4
}

/// One battery in a set of AirPods.
public struct AirPodsBattery: Equatable, Sendable {
    public enum Component: UInt8, Sendable { case single = 0x01, right = 0x02, left = 0x04, chargingCase = 0x08 }
    public var component: Component
    /// 0…100.
    public var level: Int
    public var isCharging: Bool
}

/// Where each earbud is, as AirPods report it.
public enum AirPodsPlacement: UInt8, Sendable {
    case inEar = 0, outOfEar = 1, inCase = 2
}

/// A decoded message from the AirPods' control channel.
public enum AACPEvent: Equatable, Sendable {
    case listeningMode(AirPodsListeningMode)
    case battery([AirPodsBattery])
    case placement(primary: AirPodsPlacement?, secondary: AirPodsPlacement?)
}

/// The AirPods control protocol (AACP), carried on L2CAP PSM 0x1001.
///
/// Every message after the handshake starts `04 00 04 00` followed by a
/// little-endian opcode. Only the messages Timbre needs are decoded; the rest,
/// including the one carrying the serial number, are skipped unread.
public enum AACP {
    public static let psm: UInt16 = 0x1001

    /// Opens a session on the channel.
    public static let handshake: [UInt8] = [0x00, 0x00, 0x04, 0x00, 0x01, 0x00, 0x02, 0x00,
                                            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    /// Declares which features this session understands. AirPods answer nothing on
    /// a new session until they've had it (measured on AirPods Pro 2).
    public static let setFeatures: [UInt8] = [0x04, 0x00, 0x04, 0x00, 0x4d, 0x00, 0xff, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
    /// Asks the AirPods to report their state and every later change.
    public static let requestNotifications: [UInt8] = [0x04, 0x00, 0x04, 0x00, 0x0f, 0x00, 0xff, 0xff, 0xff, 0xff]

    public static func setListeningMode(_ mode: AirPodsListeningMode) -> [UInt8] {
        control(Control.listeningMode, mode.rawValue)
    }

    private enum Opcode {
        static let battery: UInt8 = 0x04
        static let placement: UInt8 = 0x06
        static let control: UInt8 = 0x09
    }

    private enum Control {
        static let listeningMode: UInt8 = 0x0d
    }

    private static let header: [UInt8] = [0x04, 0x00, 0x04, 0x00]

    private static func control(_ identifier: UInt8, _ value: UInt8) -> [UInt8] {
        header + [Opcode.control, 0x00, identifier, value, 0x00, 0x00, 0x00]
    }

    /// Decodes everything Timbre understands in one read from the channel.
    /// A read can hold several messages back to back, so they are split first.
    public static func decode(_ bytes: [UInt8]) -> [AACPEvent] {
        split(bytes).compactMap(decodeMessage)
    }

    /// Splits a read into messages. Known messages have a fixed length; anything
    /// else runs up to the next message header.
    static func split(_ bytes: [UInt8]) -> [ArraySlice<UInt8>] {
        var messages: [ArraySlice<UInt8>] = []
        var start = 0
        while start < bytes.count {
            let rest = bytes[start...]
            var end = knownLength(rest).map { min(bytes.count, start + $0) }
            if end == nil {
                end = nextHeader(in: bytes, after: start + header.count) ?? bytes.count
            }
            messages.append(bytes[start..<end!])
            start = end!
        }
        return messages
    }

    private static func isHeader(_ bytes: ArraySlice<UInt8>) -> Bool {
        bytes.count >= 6 && bytes.prefix(4).elementsEqual(header)
    }

    private static func knownLength(_ message: ArraySlice<UInt8>) -> Int? {
        guard isHeader(message) else { return nil }
        let opcode = message[message.startIndex + 4]
        switch opcode {
        case Opcode.control: return 11
        case Opcode.placement: return 8
        case Opcode.battery:
            guard message.count > 6 else { return nil }
            return 7 + Int(message[message.startIndex + 6]) * 5
        default: return nil
        }
    }

    private static func nextHeader(in bytes: [UInt8], after index: Int) -> Int? {
        var i = index
        while i + header.count <= bytes.count {
            if bytes[i] == 0x04, bytes[i + 1] == 0x00, bytes[i + 2] == 0x04, bytes[i + 3] == 0x00 { return i }
            i += 1
        }
        return nil
    }

    private static func decodeMessage(_ message: ArraySlice<UInt8>) -> AACPEvent? {
        guard isHeader(message), message[message.startIndex + 5] == 0x00 else { return nil }
        let body = Array(message.dropFirst(6))
        switch message[message.startIndex + 4] {
        case Opcode.control:
            guard body.count >= 2, body[0] == Control.listeningMode,
                  let mode = AirPodsListeningMode(rawValue: body[1]) else { return nil }
            return .listeningMode(mode)
        case Opcode.battery:
            guard let count = body.first, body.count >= 1 + Int(count) * 5 else { return nil }
            let batteries: [AirPodsBattery] = (0..<Int(count)).compactMap { index in
                let entry = body[(1 + index * 5)..<(6 + index * 5)]
                let base = entry.startIndex
                guard let component = AirPodsBattery.Component(rawValue: entry[base]) else { return nil }
                let status = entry[base + 3]
                // Status 4: that part isn't connected, so its level means nothing.
                guard status != 0x04, entry[base + 2] <= 100 else { return nil }
                return AirPodsBattery(component: component, level: Int(entry[base + 2]), isCharging: status == 0x01)
            }
            return batteries.isEmpty ? nil : .battery(batteries)
        case Opcode.placement:
            guard body.count >= 2 else { return nil }
            return .placement(primary: AirPodsPlacement(rawValue: body[0]), secondary: AirPodsPlacement(rawValue: body[1]))
        default:
            return nil
        }
    }
}
