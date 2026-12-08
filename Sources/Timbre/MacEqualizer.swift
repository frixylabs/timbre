import Observation
import SonyHeadphonesKit
import SwiftUI
import TimbreDesign

/// Where the equalizer panel reads and writes: the headphones' own equalizer (Sony),
/// or Timbre's equalizer on the Mac (AirPods, the Mac's speakers, anything else).
@MainActor
protocol EqualizerSource: AnyObject {
    var equalizerLayout: EqualizerLayout { get }
    var equalizerReady: Bool { get }
    var equalizer: EqualizerState? { get }
    /// A short line under the bands: the preset, or what the equalizer is waiting for.
    var equalizerStatus: String { get }
    func setEqualizerBands(_ bands: [Int])
    func setEqualizerPreset(_ preset: EqualizerPreset)
    func refreshEqualizer()
}

extension HeadphonesController: EqualizerSource {
    var equalizerStatus: String {
        guard connectionState == .connected else { return "Waiting for your headphones…" }
        guard let state = equalizer else { return "Reading your equalizer…" }
        if state.bands.count != model.bandCount { return "Waiting for a compatible EQ response…" }
        return state.preset?.label ?? "Personalized preset"
    }
}

/// Timbre's own 10-band equalizer, run in its effects on the Mac. One curve for
/// everything that isn't Sony headphones, remembered across launches.
@MainActor
@Observable
final class MacEqualizer: EqualizerSource {
    private(set) var equalizer: EqualizerState?
    /// Why it isn't running when it isn't (no audio-recording permission, for example).
    var note: String?

    var equalizerLayout: EqualizerLayout { .mac }
    var equalizerReady: Bool { true }
    var equalizerStatus: String {
        if let note, curve.contains(where: { $0 != 0 }) { return note }
        return "\(equalizer?.preset?.label ?? "Custom") · on your Mac"
    }

    /// dB per band; all zeros is off.
    var curve: [Int] { equalizer?.bands ?? Array(repeating: 0, count: EqualizerLayout.mac.bandCount) }

    init() { load() }

    func setEqualizerBands(_ bands: [Int]) {
        let range = EqualizerLayout.mac.gainRange
        UserDefaults.standard.set(bands.map { max(range.lowerBound, min(range.upperBound, $0)) }, forKey: "macEqualizerCustom")
        select(.custom)
    }

    func setEqualizerPreset(_ preset: EqualizerPreset) {
        guard EqualizerLayout.mac.presets.contains(preset) else { return }
        select(preset)
    }

    func refreshEqualizer() {}

    private func select(_ preset: EqualizerPreset) {
        UserDefaults.standard.set(Int(preset.rawValue), forKey: "macEqualizerPreset")
        load()
    }

    private func load() {
        let defaults = UserDefaults.standard
        let code = (defaults.object(forKey: "macEqualizerPreset") as? Int).map(UInt8.init) ?? EqualizerPreset.off.rawValue
        let preset = EqualizerPreset(rawValue: code) ?? .off
        let custom = (defaults.array(forKey: "macEqualizerCustom") as? [Int]) ?? Array(repeating: 0, count: EqualizerLayout.mac.bandCount)
        equalizer = EqualizerState(presetCode: preset.rawValue, bands: EqualizerLayout.macCurve(preset) ?? custom, subtype: 0)
    }
}

/// What the Mac plays through decides which controls apply: Sony headphones bring
/// their own equalizer and volume; everything else uses Timbre's on the Mac.
@MainActor
enum SoundOutput {
    /// True while the Mac plays through something other than supported headphones.
    static func isMac(_ playback: PlaybackMonitor) -> Bool { playback.outputKind == .other }

    /// True when the Mac equalizer shapes the sound: anything but Sony headphones.
    static func usesMacEqualizer(_ playback: PlaybackMonitor) -> Bool { playback.outputKind != .sony }

    /// Keeps the effects' equalizer in step with the Mac equalizer and the output.
    static func route(_ equalizer: MacEqualizer, playback: PlaybackMonitor, reverb: ReverbEngine) {
        withObservationTracking {
            reverb.macEqualizer = usesMacEqualizer(playback) ? equalizer.curve
                                                              : Array(repeating: 0, count: EqualizerLayout.mac.bandCount)
            equalizer.note = reverb.shortNote
            reverb.audioPlaying = playback.isPlaying
        } onChange: {
            Task { @MainActor in route(equalizer, playback: playback, reverb: reverb) }
        }
    }
}
