import Foundation

/// Equalizer presets. The WH-1000XM6 (firmware 3.0.0+) accepts only 0x30-0x33 plus
/// Custom (0xA0) and Off; the WH-1000XM5 uses the classic table 0x10-0x17 with
/// Custom/Manual (0xA0) and two saved user curves (0xA1, 0xA2). See `HeadphoneModel`.
public enum EqualizerPreset: UInt8, CaseIterable, Sendable, Identifiable {
    case off = 0x00
    case heavy = 0x30
    case clear = 0x31
    case hard = 0x32
    case soft = 0x33
    case bright = 0x10
    case excited = 0x11
    case mellow = 0x12
    case relaxed = 0x13
    case vocal = 0x14
    case trebleBoost = 0x15
    case bassBoost = 0x16
    case speech = 0x17
    case custom = 0xa0
    case custom1 = 0xa1
    case custom2 = 0xa2

    public var id: UInt8 { rawValue }

    public var label: String {
        switch self {
        case .off: return "Off"
        case .heavy: return "Heavy"
        case .clear: return "Clear"
        case .hard: return "Hard"
        case .soft: return "Soft"
        case .bright: return "Bright"
        case .excited: return "Excited"
        case .mellow: return "Mellow"
        case .relaxed: return "Relaxed"
        case .vocal: return "Vocal"
        case .trebleBoost: return "Treble Boost"
        case .bassBoost: return "Bass Boost"
        case .speech: return "Speech"
        case .custom: return "Custom"
        case .custom1: return "Custom 1"
        case .custom2: return "Custom 2"
        }
    }
}

/// Decoded equalizer state.
public struct EqualizerState: Equatable, Sendable {
    /// Raw preset code as reported by the device. May be a value outside
    /// `EqualizerPreset` (e.g. a personalized/user preset id).
    public var presetCode: UInt8
    /// Raw band values as reported (10 bands on XM6, offset already removed).
    public var bands: [Int]
    /// The EQEBB inquired-type byte the device used (XM6: 0x04). Echoed on writes.
    public var subtype: UInt8

    public var preset: EqualizerPreset? { EqualizerPreset(rawValue: presetCode) }

    public init(presetCode: UInt8, bands: [Int] = [], subtype: UInt8 = 0x04) {
        self.presetCode = presetCode
        self.bands = bands
        self.subtype = subtype
    }
}
