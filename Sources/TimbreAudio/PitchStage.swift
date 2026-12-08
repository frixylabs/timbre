import Foundation
import SignalsmithBridge

/// Pitch shift at the same speed, so timing never drifts. Both settings run Signalsmith
/// Stretch (MIT; modified so every note stays within a cent of the right pitch, bass
/// included), about 125 ms behind, chosen by measurement (see the "Pitch quality" tests):
///
/// - **Precise** (default): the whole sound moves, a voice's formants with it.
/// - **Natural voice**: formants stay where they were (a "true envelope" estimate that
///   follows the singer's pitch), so a shifted singer still sounds like themselves.
///
/// Both read a ring of recent audio, so switching on starts from audio that just played.
/// The stage crossfades in and out, changing the setting crossfades between two shifters
/// (never shifting twice), and pitch changes glide.
final class PitchStage {
    private let ring = PitchRing()
    private let precise: Shifter
    private let voice: Shifter
    private let crossfade = Crossfader(curve: .equalPower)
    private var engineFade = Fade()
    private var appliedCents: Float = 0

    init() {
        precise = Shifter(ring: ring, keepFormants: false)
        voice = Shifter(ring: ring, keepFormants: true)
    }

    func prepare(sampleRate: Double) {
        ring.clear()
        precise.prepare(sampleRate: sampleRate)
        voice.prepare(sampleRate: sampleRate)
        crossfade.prepare(seconds: 0.05, sampleRate: sampleRate)
        engineFade.configure(seconds: 0.25, sampleRate: Float(sampleRate))
        appliedCents = 0
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int,
                 cents: Float, keepVoice: Bool) {
        ring.record(left, right, frames: frames)
        let on = abs(cents) >= 1
        if crossfade.isIdle(on: on) { precise.stop(); voice.stop(); return }
        // While fading out, hold the last pitch rather than gliding back to normal.
        let target = on ? cents : appliedCents
        // A shifter that wasn't running first catches up on recent audio, a few blocks per
        // call (Shifter.prime), and is heard once it has: the audio stays as it is until then.
        var towardVoice = keepVoice
        if crossfade.isStarting(on: on) {
            // Switching on starts with the chosen setting, without a crossfade between the two.
            engineFade.jump(on: keepVoice)
            guard (keepVoice ? voice : precise).prime(before: frames, cents: target) else { return }
        } else if on {
            // Changing the setting: the current shifter carries on until the other is ready.
            if !(keepVoice ? voice : precise).prime(before: frames, cents: target) { towardVoice = !keepVoice }
        } else {
            // Fading out: finish with the shifter that's playing.
            towardVoice = engineFade.level > 0.5
        }
        appliedCents = target
        crossfade.run(on: on, left, right, frames: frames) { l, r, n in
            let usePrecise = !towardVoice || engineFade.level < 1
            let useVoice = towardVoice || engineFade.level > 0
            if usePrecise { precise.render(l, r, frames: n, cents: target) }
            if useVoice { voice.render(l, r, frames: n, cents: target) }
            for i in 0..<n {
                let g = engineFade.advance(on: towardVoice)
                let a = usePrecise ? cosf(g * .pi / 2) : 0, v = useVoice ? sinf(g * .pi / 2) : 0
                l[i] = (usePrecise ? precise.output.0[i] * a : 0) + (useVoice ? voice.output.0[i] * v : 0)
                r[i] = (usePrecise ? precise.output.1[i] * a : 0) + (useVoice ? voice.output.1[i] * v : 0)
            }
            if engineFade.level == 0 { voice.fadedOut() }
            if engineFade.level == 1 { precise.fadedOut() }
        }
    }
}

/// The last ~0.7 s of input, which the shifters warm up from.
private final class PitchRing {
    static let capacity = 1 << 15
    static let mask = capacity - 1
    let left = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    private(set) var writeIndex = 0

    init() {
        left.initialize(repeating: 0, count: Self.capacity)
        right.initialize(repeating: 0, count: Self.capacity)
    }

    deinit { left.deallocate(); right.deallocate() }

    func clear() {
        left.update(repeating: 0, count: Self.capacity)
        right.update(repeating: 0, count: Self.capacity)
        writeIndex = 0
    }

    func record(_ l: UnsafeMutablePointer<Float>, _ r: UnsafeMutablePointer<Float>, frames: Int) {
        for i in 0..<frames {
            left[(writeIndex + i) & Self.mask] = l[i]
            right[(writeIndex + i) & Self.mask] = r[i]
        }
        writeIndex += frames
    }
}

private func glideCoefficient(_ sampleRate: Double) -> Float {
    1 - expf(-Float(Block.capacity) / (0.06 * Float(sampleRate)))
}

/// One Signalsmith Stretch shifter, keeping formants in place or not.
private final class Shifter {
    /// The analysis window: 0.1 s keeps bass notes in tune with the least delay (measured;
    /// 0.08 s starts to mistune the lowest notes, longer only adds delay).
    private static let blockSeconds = 0.1

    private let ring: PitchRing
    private let keepFormants: Bool
    private var shifter: OpaquePointer?
    private var latency = 0
    /// Audio fed on top of the delay's worth when starting, so the first output already
    /// has full window overlap (less starts rough: measured).
    private var warmUpExtra = Block.capacity
    /// Most audio fed per call while catching up, so starting never costs one audio
    /// callback more than a few blocks' work.
    private static let primeBudget = 4 * Block.capacity
    private var appliedCents: Float = 0
    private var glide: Float = 1
    /// Running and caught up with the audio: `render` continues from the last block.
    private(set) var active = false
    private var priming = false
    private var primePosition = 0
    private let input = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                         UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))
    let output = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                  UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))
    private let inputs = UnsafeMutablePointer<UnsafePointer<Float>?>.allocate(capacity: 2)
    private let outputs = UnsafeMutablePointer<UnsafeMutablePointer<Float>?>.allocate(capacity: 2)

    init(ring: PitchRing, keepFormants: Bool) {
        self.ring = ring
        self.keepFormants = keepFormants
        for buffer in [input.0, input.1, output.0, output.1] { buffer.initialize(repeating: 0, count: Block.capacity) }
        inputs.initialize(to: UnsafePointer(input.0)); (inputs + 1).initialize(to: UnsafePointer(input.1))
        outputs.initialize(to: output.0); (outputs + 1).initialize(to: output.1)
    }

    deinit {
        if let shifter { ssb_destroy(shifter) }
        for buffer in [input.0, input.1, output.0, output.1] { buffer.deallocate() }
        inputs.deallocate(); outputs.deallocate()
    }

    func prepare(sampleRate: Double) {
        if let shifter { ssb_destroy(shifter) }
        let shifter = ssb_create(2, sampleRate, Self.blockSeconds)
        self.shifter = shifter
        latency = Int(ssb_latency(shifter))
        warmUpExtra = Int(sampleRate * Self.blockSeconds * 0.75) + Block.capacity
        glide = glideCoefficient(sampleRate)
        stop()
        appliedCents = 0
        // Run a second of busy audio through it now, off the audio thread, so any
        // internal buffer that grows on first use has already done so.
        ssb_set_transpose(shifter, 3, keepFormants)
        var seed: UInt32 = 1
        for _ in 0..<Int(sampleRate) / Block.capacity {
            for i in 0..<Block.capacity {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                input.0[i] = Float(seed >> 8) / Float(1 << 24) - 0.5
                input.1[i] = input.0[i]
            }
            ssb_process(shifter, inputs, outputs, Int32(Block.capacity))
        }
        ssb_reset(shifter)
    }

    /// Not needed for now; the next use starts afresh.
    func stop() { active = false; priming = false }
    /// No longer heard; a catch-up under way carries on.
    func fadedOut() { active = false }

    /// Catches up on the audio that played before the block of `frames` just recorded,
    /// at most `primeBudget` frames per call. True once caught up (then `active`).
    func prime(before frames: Int, cents: Float) -> Bool {
        guard let shifter else { return false }
        if active { return true }
        let end = ring.writeIndex - frames
        // No further back than the ring holds (only matters at very high sample rates).
        let start = max(0, end - min(latency + warmUpExtra, PitchRing.capacity - 4 * Block.capacity))
        // A catch-up left unfinished long ago starts again from recent audio.
        if !priming || primePosition < start - 8 * Block.capacity {
            ssb_reset(shifter)
            primePosition = start
            priming = true
        }
        ssb_set_transpose(shifter, cents / 100, keepFormants)
        var budget = Self.primeBudget
        while primePosition < end && budget > 0 {
            let count = min(Block.capacity, end - primePosition, budget)
            feed(from: primePosition, count: count, into: shifter)
            primePosition += count
            budget -= count
        }
        guard primePosition >= end else { return false }
        priming = false
        active = true
        appliedCents = cents
        return true
    }

    /// Shifts the block in `left`/`right` into `output` (the inputs are left untouched).
    func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int, cents: Float) {
        guard let shifter else {
            output.0.update(repeating: 0, count: frames); output.1.update(repeating: 0, count: frames); return
        }
        if !active {
            // Not primed (shouldn't happen): catch up all at once.
            priming = false
            while !prime(before: frames, cents: cents) {}
        } else if cents != appliedCents {
            appliedCents += (cents - appliedCents) * glide
            if abs(cents - appliedCents) < 0.5 { appliedCents = cents }
            ssb_set_transpose(shifter, appliedCents / 100, keepFormants)
        }
        input.0.update(from: left, count: frames)
        input.1.update(from: right, count: frames)
        ssb_process(shifter, inputs, outputs, Int32(frames))
    }

    /// Feeds recorded audio from `position` (discarding the output).
    private func feed(from position: Int, count: Int, into shifter: OpaquePointer) {
        for i in 0..<count {
            input.0[i] = ring.left[(position + i) & PitchRing.mask]
            input.1[i] = ring.right[(position + i) & PitchRing.mask]
        }
        ssb_process(shifter, inputs, outputs, Int32(count))
    }
}
