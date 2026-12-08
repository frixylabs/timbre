import Foundation

/// Clean bass boost that never pumps the rest of the mix.
///
/// A 28 Hz high-pass removes inaudible rumble and a 110 Hz low shelf adds the bass,
/// as before; the difference between that and the original is the *added* bass.
/// When the result would go over full scale, only the added bass is turned down
/// (never below the original), so vocals and everything above the bass keep a
/// steady level instead of ducking on every kick. A small fixed trim leaves the
/// boost some room; the master limiter catches anything that remains. The boost
/// glides to new settings and the stage crossfades in and out, so nothing clicks.
final class BassStage {
    static let maxGain: Float = 18
    /// Samples between filter updates while the boost glides.
    private static let updateInterval = 32
    private static let glideSeconds: Float = 0.08
    /// Where the added bass starts being held back: just under the master limiter's
    /// ceiling, so kicks never make the master limiter duck the whole mix.
    private static let ceiling: Float = 0.87
    private static let releaseSeconds: Float = 0.15

    private var sampleRate: Float = 48_000
    private var glide: Float = 1
    /// The boost currently applied, in dB, gliding toward the setting.
    private var current: Float = 0
    private var trim: Float = 1
    private var shelf = Biquad(), rumble = Biquad()
    private var shelfState = (BiquadState(), BiquadState())
    private var rumbleState = (BiquadState(), BiquadState())
    /// How much of the added bass is let through, 0…1.
    private var bassGain: Float = 1
    private var release: Float = 0
    private let crossfade = Crossfader(curve: .linear)

    func prepare(sampleRate: Double) {
        self.sampleRate = Float(sampleRate)
        glide = 1 - expf(-Float(Self.updateInterval) / (Self.glideSeconds * self.sampleRate))
        release = 1 - expf(-1 / (Self.releaseSeconds * self.sampleRate))
        rumble = .highPass(frequency: 28, q: 0.707, sampleRate: self.sampleRate)
        crossfade.prepare(seconds: 0.04, sampleRate: sampleRate)
        reset(to: 0)
    }

    private func reset(to gain: Float) {
        shelfState = (BiquadState(), BiquadState())
        rumbleState = (BiquadState(), BiquadState())
        bassGain = 1
        setGain(gain)
    }

    private func setGain(_ gain: Float) {
        current = gain
        shelf = .lowShelf(frequency: 110, slope: 0.8, gainDB: gain, sampleRate: sampleRate)
        // A quarter of the boost as a fixed trim (−4.5 dB at +18 dB), for headroom.
        trim = powf(10, -0.25 * gain / 20)
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int, gain: Float) {
        let target = max(0, min(Self.maxGain, gain))
        let on = target >= 0.1
        if crossfade.isIdle(on: on) { return }
        if crossfade.isStarting(on: on) { reset(to: target) }
        // While fading out, keep the current boost rather than gliding it down too.
        let goal = on ? target : current
        crossfade.run(on: on, left, right, frames: frames) { l, r, n in boost(l, r, frames: n, toward: goal) }
    }

    private func boost(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int, toward goal: Float) {
        var start = 0
        while start < frames {
            let count = min(Self.updateInterval, frames - start)
            let previousTrim = trim
            if current != goal {
                let next = abs(goal - current) < 0.01 ? goal : current + (goal - current) * glide
                setGain(next)
            }
            // Ramp the trim across the interval so it never steps.
            let rampStep = (trim - previousTrim) / Float(count)
            var level = previousTrim
            for i in start..<(start + count) {
                level += rampStep
                let l = left[i] * level, r = right[i] * level
                // The bass this stage adds, on top of the (trimmed) original.
                let addedL = shelf.run(rumble.run(l, &rumbleState.0), &shelfState.0) - l
                let addedR = shelf.run(rumble.run(r, &rumbleState.1), &shelfState.1) - r
                let needed = min(Self.allowance(l, addedL), Self.allowance(r, addedR))
                // Held back at once (only the added bass, on the rising edge of a kick),
                // then let back in slowly, so later cycles of the kick stay clean.
                bassGain = needed < bassGain ? needed : bassGain + (needed - bassGain) * release
                left[i] = l + addedL * bassGain
                right[i] = r + addedR * bassGain
            }
            start += count
        }
    }

    /// The largest share (0…1) of `added` that keeps `dry + added` within the ceiling.
    @inline(__always) private static func allowance(_ dry: Float, _ added: Float) -> Float {
        let full = dry + added
        guard abs(full) > ceiling else { return 1 }
        guard abs(dry) < ceiling, added != 0 else { return 0 }
        let bound = full > 0 ? ceiling : -ceiling
        return max(0, min(1, (bound - dry) / added))
    }
}
