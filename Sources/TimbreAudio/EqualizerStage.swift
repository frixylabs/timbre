import Foundation

/// A 10-band graphic equalizer, for headphones whose own equalizer Timbre can't
/// reach (AirPods).
///
/// Octave bands from 31 Hz to 16 kHz: shelves at both ends and peaking filters in
/// between. Band gains glide to new settings, the stage crossfades in and out, and
/// boosts lower the overall level by half the largest boost so the master limiter
/// rarely has to step in.
final class EqualizerStage {
    static let frequencies: [Float] = [31, 62, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    static let bandCount = frequencies.count
    static let maxGain: Float = 12
    /// Samples between filter updates while gains glide: every sample, because a
    /// shelf's output steps with each coefficient change (measured: 32-sample steps
    /// made the top band tick). Only gliding bands are recomputed, and only while they glide.
    private static let updateInterval = 1
    private static let glideSeconds: Float = 0.06

    private var sampleRate: Float = 48_000
    private var glide: Float = 1
    private var current = [Float](repeating: 0, count: bandCount)
    private var filters = [Biquad](repeating: Biquad(), count: bandCount)
    private var states = [(BiquadState, BiquadState)](repeating: (BiquadState(), BiquadState()), count: bandCount)
    private var trim: Float = 1
    private var targets = [Float](repeating: 0, count: bandCount)
    private let crossfade = Crossfader(curve: .linear)

    func prepare(sampleRate: Double) {
        self.sampleRate = Float(sampleRate)
        glide = 1 - expf(-Float(Self.updateInterval) / (Self.glideSeconds * self.sampleRate))
        crossfade.prepare(seconds: 0.04, sampleRate: sampleRate)
        reset()
    }

    private func reset() {
        for band in 0..<Self.bandCount { states[band] = (BiquadState(), BiquadState()) }
        for band in 0..<Self.bandCount { setGain(targets[band], band: band) }
        updateTrim()
    }

    private func setGain(_ gain: Float, band: Int) {
        current[band] = gain
        // Above about 0.45 of the sample rate a band can't be placed; it stays flat.
        let frequency = min(Self.frequencies[band], sampleRate * 0.45)
        filters[band] = switch band {
        case 0: .lowShelf(frequency: frequency * 1.4, slope: 1, gainDB: gain, sampleRate: sampleRate)
        case Self.bandCount - 1: .highShelf(frequency: frequency * 0.7, slope: 1, gainDB: gain, sampleRate: sampleRate)
        default: .peaking(frequency: frequency, q: 1.2, gainDB: gain, sampleRate: sampleRate)
        }
    }

    private func updateTrim() {
        let boost = current.max() ?? 0
        trim = powf(10, -0.5 * max(0, boost) / 20)
    }

    /// `gains` in dB per band; the stage is off when every band is flat.
    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int, gains: [AtomicFloat]) {
        var on = false
        for band in 0..<Self.bandCount {
            let gain = max(-Self.maxGain, min(Self.maxGain, gains[band].value))
            on = on || abs(gain) >= 0.05
            targets[band] = gain
        }
        if crossfade.isIdle(on: on) { return }
        if crossfade.isStarting(on: on) { reset() }
        crossfade.run(on: on, left, right, frames: frames) { l, r, n in equalize(l, r, frames: n, glideTo: on) }
    }

    private func equalize(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int, glideTo on: Bool) {
        var start = 0
        while start < frames {
            let count = min(Self.updateInterval, frames - start)
            let previousTrim = trim
            // While fading out, keep the curve rather than gliding it flat too.
            if on {
                var changed = false
                for band in 0..<Self.bandCount where current[band] != targets[band] {
                    let difference = targets[band] - current[band]
                    setGain(abs(difference) < 0.01 ? targets[band] : current[band] + difference * glide, band: band)
                    changed = true
                }
                if changed { updateTrim() }
            }
            let rampStep = (trim - previousTrim) / Float(count)
            var level = previousTrim
            for i in start..<(start + count) {
                level += rampStep
                var l = left[i] * level, r = right[i] * level
                for band in 0..<Self.bandCount {
                    l = filters[band].run(l, &states[band].0)
                    r = filters[band].run(r, &states[band].1)
                }
                left[i] = l
                right[i] = r
            }
            start += count
        }
    }
}
