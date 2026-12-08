import Foundation

public enum HeadphoneModel: String, Sendable, CaseIterable {
    case xm5 = "WH-1000XM5"
    case xm6 = "WH-1000XM6"

    public static func identify(name: String, vendor: UInt16? = nil, product: UInt16? = nil) -> Self? {
        if vendor == 0x054c && product == 0x0f8a { return .xm6 }
        return allCases.first { name.localizedCaseInsensitiveContains($0.rawValue) }
    }
    public var equalizerSubtype: UInt8 { self == .xm5 ? 0x00 : 0x04 }
    public var ambientSubtype: UInt8 { self == .xm5 ? 0x17 : 0x19 }
    public var bandCount: Int { self == .xm5 ? 6 : 10 }
    public var gainRange: ClosedRange<Int> { self == .xm5 ? -10...10 : -6...6 }
    public var equalizerPresets: [EqualizerPreset] {
        self == .xm5
            ? [.off, .bright, .excited, .mellow, .relaxed, .vocal, .trebleBoost, .bassBoost, .speech, .custom, .custom1, .custom2]
            : [.off, .heavy, .clear, .hard, .soft, .custom]
    }
    /// The XM5 has no headphone-volume command; its volume follows the Mac's
    /// Bluetooth (AVRCP absolute) volume instead.
    public var hasVolumeCommand: Bool { self == .xm6 }
    public var bandLabels: [String] {
        self == .xm5 ? ["Bass", "400", "1k", "2.5k", "6.3k", "16k"] : (1...10).map(String.init)
    }
}
