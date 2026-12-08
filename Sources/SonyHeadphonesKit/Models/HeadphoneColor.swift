import Foundation

/// The finish the headphones report about themselves (device info type 0x03:
/// `[0x05, 0x03, series, colour]`). Verified live: a Platinum Silver WH-1000XM6
/// answers series 0x30, colour 0x03. Other codes follow Sony's colour table.
public enum HeadphoneColor: UInt8, Sendable, CaseIterable {
    case black = 0x01
    case white = 0x02
    case silver = 0x03
    case red = 0x04
    case blue = 0x05
    case pink = 0x06

    public var label: String {
        switch self {
        case .black: "Black"
        case .white: "White"
        case .silver: "Silver"
        case .red: "Red"
        case .blue: "Midnight Blue"
        case .pink: "Smoky Pink"
        }
    }
}
