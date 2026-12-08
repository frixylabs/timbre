import CoreAudio
import Foundation
import Testing
import TimbreAudio

/// Renders the chain offline. `events` change settings at the given second, between blocks.
func render(_ chain: EffectsChain, seconds: Double, rate: Double = 48_000, block: Int = 471,
                    events: [(at: Double, change: (EffectParameters) -> Void)] = [],
                    signal: (Int) -> (Float, Float)) -> (left: [Float], right: [Float]) {
    let total = Int(seconds * rate)
    var left = [Float](repeating: 0, count: total), right = left
    let l = UnsafeMutablePointer<Float>.allocate(capacity: block), r = UnsafeMutablePointer<Float>.allocate(capacity: block)
    defer { l.deallocate(); r.deallocate() }
    var pending = events.sorted { $0.at < $1.at }
    var start = 0
    while start < total {
        while let next = pending.first, Int(next.at * rate) <= start { next.change(chain.parameters); pending.removeFirst() }
        let frames = min(block, total - start)
        for i in 0..<frames { (l[i], r[i]) = signal(start + i) }
        var done = 0
        while done < frames {
            let n = min(EffectsChain.blockFrames, frames - done)
            chain.process(l + done, r + done, frames: n)
            done += n
        }
        for i in 0..<frames { left[start + i] = l[i]; right[start + i] = r[i] }
        start += frames
    }
    return (left, right)
}

private func sine(_ frequency: Double, _ amplitude: Float, rate: Double = 48_000) -> (Int) -> (Float, Float) {
    { n in let v = amplitude * Float(sin(2 * .pi * frequency * Double(n) / rate)); return (v, v) }
}

/// Largest second difference: tiny for smooth audio, large at any click or step.
private func roughness(_ x: [Float], _ range: Range<Int>) -> Float {
    var peak: Float = 0
    for n in max(2, range.lowerBound)..<min(x.count, range.upperBound) {
        peak = max(peak, abs(x[n] - 2 * x[n - 1] + x[n - 2]))
    }
    return peak
}

/// How much rougher the audio gets around `second` than in the steady audio on either side.
private func clickRatio(_ x: [Float], at second: Double, rate: Double = 48_000) -> Float {
    let at = Int(second * rate), span = Int(0.25 * rate)
    let steady = max(roughness(x, (at - span - Int(0.3 * rate))..<(at - Int(0.3 * rate))),
                     roughness(x, (at + Int(0.4 * rate))..<(at + Int(0.4 * rate) + span)))
    return roughness(x, (at - 64)..<(at + Int(0.35 * rate))) / max(steady, 1e-9)
}

@Suite("Effects chain")
struct EffectsChainTests {
    @Test("With every effect off, the output is the input, only delayed", arguments: [44_100.0, 48_000, 96_000])
    func neutralIsTransparent(rate: Double) {
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        var seed: UInt32 = 1
        let noise: (Int) -> (Float, Float) = { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let v = Float(seed >> 8) / Float(1 << 24) - 0.5
            return (v, -v * 0.5)
        }
        var input: [(Float, Float)] = []
        let out = render(chain, seconds: 0.5, rate: rate) { n in let s = noise(n); input.append(s); return s }
        let delay = chain.latencyFrames
        #expect(delay > 0 && Double(delay) < 0.005 * rate)
        for n in delay..<out.left.count {
            #expect(out.left[n] == input[n - delay].0 && out.right[n] == input[n - delay].1)
            if out.left[n] != input[n - delay].0 { break }
        }
    }

    @Test("Nothing ever goes above −1 dBFS, even fully loaded", arguments: [44_100.0, 48_000, 96_000])
    func neverClips(rate: Double) {
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        let p = chain.parameters
        p.bassGain.value = 18; p.reverbAmount.value = 1; p.spatialEnabled.value = 1; p.pitchCents.value = 300
        for gain in p.equalizerGains { gain.value = 10 }
        let out = render(chain, seconds: 3, rate: rate) { n in
            let t = Double(n) / rate
            // Full-scale kick-like bass under a bright tone: the worst case for a bass boost.
            let v = Float(0.6 * sin(2 * .pi * 50 * t) + 0.39 * sin(2 * .pi * 3_000 * t))
            return (v, v)
        }
        let peak = zip(out.left, out.right).map { max(abs($0), abs($1)) }.max() ?? 0
        #expect(peak <= 0.8911)
        #expect(peak > 0.5, "the limiter shouldn't be crushing the level")
    }

    @Test("Turning effects on and off, and moving sliders, never clicks")
    func switchingIsSmooth() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        let events: [(at: Double, change: (EffectParameters) -> Void)] = [
            (1.0, { $0.bassGain.value = 9 }),
            (2.5, { $0.bassGain.value = 18 }),
            (4.0, { $0.bassGain.value = 0 }),
            (5.5, { $0.spatialEnabled.value = 1 }),
            (7.0, { $0.spatialEnabled.value = 0 }),
        ]
        let out = render(chain, seconds: 8, events: events, signal: sine(80, 0.25))
        for event in events {
            let ratio = clickRatio(out.left, at: event.at)
            #expect(ratio < 2.5, "click at \(event.at) s: \(ratio)× rougher than steady audio")
        }
    }

    @Test("Pitch switches in and out without a click")
    func pitchIsSmooth() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        let events: [(at: Double, change: (EffectParameters) -> Void)] = [
            (1.0, { $0.pitchCents.value = 300 }),
            (2.5, { $0.pitchCents.value = 0 }),
        ]
        let out = render(chain, seconds: 3.5, events: events, signal: sine(110, 0.25))
        for event in events {
            let ratio = clickRatio(out.left, at: event.at)
            #expect(ratio < 3, "click at \(event.at) s: \(ratio)× rougher than steady audio")
        }
    }

    @Test("Switching rooms and reverb engines crossfades instead of cutting the tail", arguments: [false, true])
    func reverbSwitchIsSmooth(switchEngine: Bool) {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        chain.parameters.reverbAmount.value = 0.8
        let at = 4.0
        let event: (at: Double, change: (EffectParameters) -> Void) = switchEngine
            ? (at, { $0.engine = .algorithmic })
            : (at, { $0.preset = .room })
        // A steady tone: once the hall has filled, the reverb is a steady tone too.
        let out = render(chain, seconds: 6, events: [event], signal: sine(220, 0.2))
        let ratio = clickRatio(out.left, at: at)
        #expect(ratio < 2.5, "\(ratio)× rougher than steady audio")
    }

    @Test("All effects together use a small fraction of one core")
    func performance() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        let p = chain.parameters
        p.bassGain.value = 12; p.reverbAmount.value = 0.8; p.spatialEnabled.value = 1; p.pitchCents.value = 200
        let seconds = 20.0
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = render(chain, seconds: seconds, block: 512, signal: sine(440, 0.3)) }
        let load = (Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18) / seconds
        print("Effects chain, everything on: \(String(format: "%.2f", load * 100))% of one core")
        #if !DEBUG
        #expect(load < 0.05)
        #endif
    }

    @Test("The real-time entry point handles interleaved buffers larger than a block")
    func renderEntryPoint() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        let frames = 1_300
        let input = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        let output = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        defer { input.deallocate(); output.deallocate() }
        for n in 0..<frames { input[2 * n] = Float(n % 50) / 100; input[2 * n + 1] = -Float(n % 50) / 100 }
        var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
            mDataByteSize: UInt32(frames * 8), mData: input))
        var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2,
            mDataByteSize: UInt32(frames * 8), mData: output))
        chain.render(input: &inList, output: &outList)
        let delay = chain.latencyFrames
        for n in delay..<frames {
            #expect(output[2 * n] == input[2 * (n - delay)] && output[2 * n + 1] == input[2 * (n - delay) + 1])
            if output[2 * n] != input[2 * (n - delay)] { break }
        }
    }
}

/// Amplitude of `frequency` in `x[range]` (Hann-windowed Goertzel, so loud bass doesn't leak in).
private func level(of frequency: Double, in x: [Float], _ range: Range<Int>, rate: Double = 48_000) -> Double {
    let w = 2 * Double.pi * frequency / rate, c = 2 * cos(w)
    var s1 = 0.0, s2 = 0.0
    let count = Double(range.count)
    for (k, n) in range.enumerated() {
        let hann = 0.5 - 0.5 * cos(2 * .pi * Double(k) / count)
        let s0 = Double(x[n]) * hann + c * s1 - s2; s2 = s1; s1 = s0
    }
    let power = s1 * s1 + s2 * s2 - c * s1 * s2
    return 4 * sqrt(max(0, power)) / count
}

/// The frequency of the strongest component within ±3% of `near` (scan, then a parabola
/// through the top three points), precise to a fraction of a cent over a 1 s window.
private func peakFrequency(near: Double, in x: [Float], _ range: Range<Int>) -> Double {
    func scan(_ from: Double, _ to: Double, _ step: Double) -> (f: Double, step: Double, levels: (Double, Double, Double)) {
        var best = from, bestLevel = -1.0
        var f = from
        while f <= to { let l = level(of: f, in: x, range); if l > bestLevel { bestLevel = l; best = f }; f += step }
        return (best, step, (level(of: best - step, in: x, range), bestLevel, level(of: best + step, in: x, range)))
    }
    let coarse = scan(near * 0.97 - 1, near * 1.03 + 1, 0.25)
    let fine = scan(coarse.f - 0.3, coarse.f + 0.3, 0.05)
    let (a, b, c) = (log(fine.levels.0), log(fine.levels.1), log(fine.levels.2))
    return fine.f + 0.5 * (a - c) / (a - 2 * b + c) * fine.step
}

private func rms(_ x: [Float], _ range: Range<Int>) -> Double {
    sqrt(range.reduce(0.0) { $0 + Double(x[$1]) * Double(x[$1]) } / Double(range.count))
}

@Suite("Sound quality")
struct SoundQualityTests {
    @Test("Core Audio's buffer list layout matches what the engine reads")
    func bufferListLayout() {
        #expect(MemoryLayout<AudioBufferList>.offset(of: \.mBuffers) == 8)
    }

    @Test("Bass boost holds back only the bass: the rest of the mix doesn't pump on kicks")
    func bassDoesNotPump() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        chain.parameters.bassGain.value = 15
        let rate = 48_000.0, beat = 0.5
        // A loud kick every half second under a steady 1 kHz "vocal".
        let out = render(chain, seconds: 4) { n in
            let t = Double(n) / rate, sinceKick = t.truncatingRemainder(dividingBy: beat)
            let kick = 0.65 * exp(-sinceKick * 9) * sin(2 * .pi * 55 * t)
            let v = Float(kick + 0.3 * sin(2 * .pi * 1_000 * t))
            return (v, v)
        }
        // The 1 kHz level in 20 ms windows across two seconds of steady playing.
        let window = 960
        let levels = stride(from: Int(1.5 * rate), to: Int(3.5 * rate), by: window).map {
            level(of: 1_000, in: out.left, $0..<($0 + window))
        }
        let swing = 20 * log10(levels.max()! / levels.min()!)
        #expect(swing < 0.5, "the 1 kHz tone moves by \(swing) dB with the kicks")
    }

    @Test("Spatial keeps the bass whole instead of thinning it")
    func spatialKeepsBass() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        chain.place(.studio)
        chain.setSpatialRoom(false)
        chain.parameters.spatialEnabled.value = 1
        let out = render(chain, seconds: 2, signal: sine(45, 0.3))
        let range = 48_000..<96_000
        let gain = 20 * log10(level(of: 45, in: out.left, range) / 0.3)
        // The studio stage is 1.6 m away: the renderer's distance rolloff is about −0.9 dB.
        #expect(abs(gain + 0.9) < 1.5, "45 Hz comes out at \(gain) dB")
    }

    @Test("Turning on spatial sound keeps the reverb exactly as set")
    func spatialKeepsReverb() {
        func tail(spatial: Bool) -> Double {
            let chain = EffectsChain()
            chain.prepare(sampleRate: 48_000)
            chain.parameters.reverbAmount.value = 0.8
            chain.parameters.spatialEnabled.value = spatial ? 1 : 0
            var seed: UInt32 = 3
            let out = render(chain, seconds: 3) { n in
                guard n >= 48_000, n < 72_000 else { return (0, 0) }
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let v = (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.5; return (v, v)
            }
            return 20 * log10(rms(out.left, 76_800..<100_800))
        }
        let off = tail(spatial: false), on = tail(spatial: true)
        // The tail after the sound stops is the reverb: it must not drop when spatial turns on.
        #expect(on > off - 1.5, "reverb tail \(off) dB without spatial, \(on) dB with")
    }

    @Test("Reverb keeps the stereo image: a sound on the left fills the left of the room more")
    func reverbIsStereo() {
        func render(amount: Float) -> (left: [Float], right: [Float]) {
            let chain = EffectsChain()
            chain.prepare(sampleRate: 48_000)
            chain.parameters.reverbAmount.value = amount
            var seed: UInt32 = 7
            return TimbreTests.render(chain, seconds: 3) { _ in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return ((Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.4, 0)
            }
        }
        let wet = render(amount: 1), dry = render(amount: 0)
        let range = 96_000..<144_000
        // Left output = dry ducked by the reverb, plus the left of the room.
        let roomLeft = zip(wet.left[range], dry.left[range]).map { $0 - 0.6 * $1 }
        let roomRight = Array(wet.right[range])
        let ratio = rms(roomLeft, 0..<roomLeft.count) / rms(roomRight, 0..<roomRight.count)
        #expect(ratio > 1.6, "left/right room level is \(ratio)")
        #expect(rms(roomRight, 0..<roomRight.count) > 0.005, "the right of the room should still hear it")
    }
}

/// Lets the suite above call the file's private `render`.
private enum TimbreTests {
    static func render(_ chain: EffectsChain, seconds: Double, signal: (Int) -> (Float, Float)) -> (left: [Float], right: [Float]) {
        AudioTests.render(chain, seconds: seconds, signal: signal)
    }
}

@Suite("Equalizer")
struct EqualizerTests {
    /// Level of a steady sine through the chain, in dB relative to the input.
    private func gain(at frequency: Double, _ setup: (EffectParameters) -> Void) -> Double {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        setup(chain.parameters)
        let out = render(chain, seconds: 1.5) { n in
            let v = Float(0.1 * sin(2 * .pi * frequency * Double(n) / 48_000)); return (v, v)
        }
        let tail = out.left[48_000..<72_000]
        let rms = sqrt(tail.reduce(0) { $0 + Double($1 * $1) } / Double(tail.count))
        return 20 * log10(rms / (0.1 / 2.0.squareRoot()))
    }

    @Test("A band boosts its own frequency and leaves distant ones alone (after the headroom trim)")
    func bandBoosts() {
        // +6 dB at 1 kHz; the stage lowers everything by half the largest boost (3 dB).
        let boosted = gain(at: 1_000) { $0.equalizerGains[5].value = 6 }
        let distant = gain(at: 100) { $0.equalizerGains[5].value = 6 }
        #expect(abs(boosted - 3) < 0.5, "1 kHz changed by \(boosted) dB")
        #expect(abs(distant + 3) < 0.5, "100 Hz changed by \(distant) dB")
    }

    @Test("A cut lowers its band without touching the overall level")
    func bandCuts() {
        let cut = gain(at: 4_000) { $0.equalizerGains[7].value = -8 }
        let elsewhere = gain(at: 250) { $0.equalizerGains[7].value = -8 }
        #expect(abs(cut + 8) < 0.7, "4 kHz changed by \(cut) dB")
        #expect(abs(elsewhere) < 0.3, "250 Hz changed by \(elsewhere) dB")
    }

    @Test("Changing and switching the equalizer never clicks")
    func switchingIsSmooth() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        let events: [(at: Double, change: (EffectParameters) -> Void)] = [
            (1.0, { $0.equalizerGains[3].value = 8 }),
            (2.5, { p in for g in p.equalizerGains { g.value = -6 } }),
            (4.0, { p in for g in p.equalizerGains { g.value = 0 } }),
        ]
        let out = render(chain, seconds: 5, events: events, signal: sine(200, 0.25))
        for event in events {
            let ratio = clickRatio(out.left, at: event.at)
            #expect(ratio < 2.5, "click at \(event.at) s: \(ratio)× rougher than steady audio")
        }
    }
}

@Suite("Pitch quality")
struct PitchQualityTests {
    /// Shifts `tones` up 3 semitones and reports how much of the output is exactly the shifted tones.
    static func purity(_ tones: [Double], voice: Bool = false) -> (purity: Double, latencyMs: Double) {
        let rate = 48_000.0
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        chain.parameters.pitchCents.value = 300
        chain.parameters.pitchKeepsVoice.value = voice ? 1 : 0
        let start = Int(0.5 * rate)
        let out = render(chain, seconds: 3) { n in
            guard n >= start else { return (0, 0) }
            let t = Double(n) / rate
            let v = Float(tones.reduce(0) { $0 + 0.25 * sin(2 * .pi * $1 * t) })
            return (v, v)
        }
        let range = Int(2.0 * rate)..<Int(2.8 * rate)
        let shifted = tones.map { $0 * pow(2, 3.0 / 12) }
        let tonal = shifted.reduce(0.0) { $0 + pow(level(of: $1, in: out.left, range), 2) / 2 }
        let total = pow(rms(out.left, range), 2)
        let threshold = Float(0.05)
        let first = out.left.indices.first { $0 >= start && abs(out.left[$0]) > threshold } ?? start
        return (tonal / total, Double(first - start) / rate * 1000)
    }

    /// Short 2 kHz clicks every 250 ms: the share of output energy within ±10 ms of each hit.
    static func transientSharpness(voice: Bool = false) -> Double {
        let rate = 48_000.0
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        chain.parameters.pitchCents.value = 300
        chain.parameters.pitchKeepsVoice.value = voice ? 1 : 0
        let period = Int(0.25 * rate), burst = Int(0.002 * rate)
        let out = render(chain, seconds: 4) { n in
            guard n >= Int(0.5 * rate) else { return (0, 0) }
            let k = n % period
            guard k < burst else { return (0, 0) }
            let env = sin(.pi * Double(k) / Double(burst))
            let v = Float(0.5 * env * sin(2 * .pi * 2_000 * Double(n) / rate))
            return (v, v)
        }
        var near = 0.0, total = 0.0
        let window = Int(0.010 * rate)
        for start in stride(from: Int(2.0 * rate), to: Int(3.75 * rate), by: period) {
            let slice = start..<(start + period)
            let peak = slice.max { abs(out.left[$0]) < abs(out.left[$1]) }!
            for n in slice {
                let e = Double(out.left[n] * out.left[n])
                total += e
                if abs(n - peak) <= window { near += e }
            }
        }
        return near / total
    }

    /// A voice-like tone (8 harmonics) gliding 180 → 240 Hz: the share of output energy on the
    /// correctly shifted harmonics, in 40 ms windows. Smearing and warble lower it.
    static func glideTracking(voice: Bool = false) -> Double {
        let rate = 48_000.0
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        chain.parameters.pitchCents.value = 300
        chain.parameters.pitchKeepsVoice.value = voice ? 1 : 0
        func f0(_ t: Double) -> Double { 180 + 60 * max(0, min(1, (t - 0.5) / 3)) }
        var phase = 0.0
        let out = render(chain, seconds: 4) { n in
            let t = Double(n) / rate
            phase += 2 * .pi * f0(t) / rate
            let v = Float((1...8).reduce(0.0) { $0 + 0.08 / Double($1) * sin(Double($1) * phase) })
            return (v, v)
        }
        let window = Int(0.04 * rate)
        var on = 0.0, total = 0.0
        for start in stride(from: Int(1.5 * rate), to: Int(3.4 * rate), by: window) {
            let range = start..<(start + window)
            // The shifted output lags by the latency; follow what was played then.
            let t = (Double(start + window / 2) / rate) - 0.09
            let shifted = f0(t) * pow(2, 3.0 / 12)
            on += (1...8).reduce(0.0) { $0 + pow(level(of: shifted * Double($1), in: out.left, range), 2) / 2 }
            total += pow(rms(out.left, range), 2)
        }
        return on / total
    }

    /// A voice-like tone (150 Hz) whose harmonics follow a resonance at 1 kHz. After a +3 semitone
    /// shift, returns where that resonance sits: about 1 kHz keeps the voice natural, about
    /// 1.19 kHz is the "chipmunk" effect.
    static func formantCentre(voice: Bool = false) -> Double {
        let rate = 48_000.0
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        chain.parameters.pitchCents.value = 300
        chain.parameters.pitchKeepsVoice.value = voice ? 1 : 0
        func resonance(_ f: Double) -> Double { exp(-pow(log2(f / 1_000) / 0.35, 2)) }
        let out = render(chain, seconds: 3) { n in
            let t = Double(n) / rate
            let v = Float((1...40).reduce(0.0) { $0 + 0.05 * resonance(150 * Double($1)) * sin(2 * .pi * 150 * Double($1) * t) })
            return (v, v)
        }
        let range = Int(1.5 * rate)..<Int(2.5 * rate)
        let f0 = 150 * pow(2, 3.0 / 12)
        var weighted = 0.0, sum = 0.0
        for k in 1...40 {
            let e = pow(level(of: f0 * Double(k), in: out.left, range), 2)
            weighted += log2(f0 * Double(k)) * e; sum += e
        }
        return pow(2, weighted / sum)
    }

    /// A bass-guitar-like note (fundamental and five harmonics) shifted by `cents`: how far
    /// the output's fundamental is from the right pitch, in cents.
    static func tuningError(note: Double, cents: Double, voice: Bool) -> Double {
        let rate = 48_000.0
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        chain.parameters.pitchCents.value = Float(cents)
        chain.parameters.pitchKeepsVoice.value = voice ? 1 : 0
        let out = render(chain, seconds: 3) { n in
            let t = Double(n) / rate
            let v = Float((1...6).reduce(0.0) { $0 + 0.15 / Double($1) * sin(2 * .pi * Double($1) * note * t) })
            return (v, v)
        }
        let target = note * pow(2, cents / 1200)
        return 1200 * log2(peakFrequency(near: target, in: out.left, Int(2.0 * rate)..<Int(3.0 * rate)) / target)
    }

    /// The vowel "ah" (three formants) sung at 150 Hz, shifted up 3 semitones: how far the
    /// output's harmonics are from the same vowel sung at the new pitch (RMS, dB, ignoring
    /// overall level). Keeping the vowel scores low; moving it up with the pitch scores high.
    static func vowelError(voice: Bool) -> Double {
        let rate = 48_000.0, f0 = 150.0, ratio = pow(2, 3.0 / 12)
        let formants: [(f: Double, bw: Double)] = [(730, 90), (1_090, 110), (2_440, 160)]
        func vowel(_ f: Double) -> Double {
            formants.reduce(1.0) { g, F in
                let b = F.bw / 2
                return g * (F.f * F.f + b * b) / sqrt(((f - F.f) * (f - F.f) + b * b) * ((f + F.f) * (f + F.f) + b * b))
            }
        }
        let chain = EffectsChain()
        chain.prepare(sampleRate: rate)
        chain.parameters.pitchCents.value = 300
        chain.parameters.pitchKeepsVoice.value = voice ? 1 : 0
        let harmonics = (1...40).map { k in 0.02 * vowel(Double(k) * f0) / Double(k) }
        let out = render(chain, seconds: 3) { n in
            let t = Double(n) / rate
            let v = Float(harmonics.enumerated().reduce(0.0) { $0 + $1.element * sin(2 * .pi * Double($1.offset + 1) * f0 * t) })
            return (v, v)
        }
        let range = Int(1.8 * rate)..<Int(2.8 * rate)
        var errors: [Double] = []
        let ideal = (1...26).map { k in vowel(Double(k) * f0 * ratio) / Double(k) }
        let loudest = ideal.max()!
        for k in 1...26 where ideal[k - 1] > loudest * 0.01 {
            errors.append(20 * log10(level(of: Double(k) * f0 * ratio, in: out.left, range) / ideal[k - 1]))
        }
        let mean = errors.reduce(0, +) / Double(errors.count)
        return sqrt(errors.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(errors.count))
    }

    @Test("Precise engine: pure, in tune, transients kept")
    func preciseEngine() {
        let single = Self.purity([440]), chord = Self.purity([261.63, 329.63, 392.0])
        let glide = Self.glideTracking(), transients = Self.transientSharpness(), formant = Self.formantCentre()
        print("Precise: tone \(Self.pct(single.purity)), chord \(Self.pct(chord.purity)), gliding voice \(Self.pct(glide)), transients \(Self.pct(transients)), voice resonance 1000 → \(Int(formant)) Hz, latency \(Int(single.latencyMs)) ms")
        #expect(single.purity > 0.95 && chord.purity > 0.95 && glide > 0.97 && transients > 0.95)
        #expect(single.latencyMs < 140)
    }

    @Test("Bass notes stay in tune, shifted up or down", arguments: [false, true])
    func bassInTune(voice: Bool) {
        var worst = 0.0
        for note in [41.2, 55.0, 98.0] {
            for cents in [-500.0, 300, 700] {
                let error = Self.tuningError(note: note, cents: cents, voice: voice)
                worst = max(worst, abs(error))
                #expect(abs(error) < 2, "\(note) Hz shifted \(Int(cents)) cents is \(String(format: "%.1f", error)) cents off")
            }
        }
        print("\(voice ? "Natural voice" : "Precise"): bass notes within \(String(format: "%.2f", worst)) cents")
    }

    @Test("Natural voice keeps a sung vowel's shape")
    func vowelKept() {
        let natural = Self.vowelError(voice: true), precise = Self.vowelError(voice: false)
        print("Vowel \"ah\" up 3 semitones, off from the same vowel sung there: natural voice \(String(format: "%.1f", natural)) dB, precise \(String(format: "%.1f", precise)) dB")
        // Measured 3.7 dB. The earlier natural-voice engine (peak-hold envelope) scored 26 dB
        // here, worse than not keeping formants at all.
        #expect(natural < 4.5)
        #expect(precise > 5, "the precise engine moves formants, so this should catch a vowel that isn't kept")
    }

    @Test("Natural-voice engine keeps a voice's resonance in place")
    func naturalVoiceEngine() {
        let glide = Self.glideTracking(voice: true), transients = Self.transientSharpness(voice: true)
        let formant = Self.formantCentre(voice: true), single = Self.purity([440], voice: true)
        print("Natural voice: gliding voice \(Self.pct(glide)), transients \(Self.pct(transients)), voice resonance 1000 → \(Int(formant)) Hz, latency \(Int(single.latencyMs)) ms")
        // The precise engine moves it to about 1190 Hz; natural voice keeps it within ±6%.
        #expect(abs(formant - 1_000) < 60)
        #expect(glide > 0.97 && transients > 0.95)
        #expect(single.latencyMs < 140)
    }

    @Test("Switching pitch engines mid-song doesn't click")
    func engineSwitchIsSmooth() {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        chain.parameters.pitchCents.value = 300
        let events: [(at: Double, change: (EffectParameters) -> Void)] = [
            (1.5, { $0.pitchKeepsVoice.value = 1 }),
            (3.0, { $0.pitchKeepsVoice.value = 0 }),
        ]
        let out = render(chain, seconds: 4.5, events: events, signal: sine(110, 0.25))
        for event in events {
            let ratio = clickRatio(out.left, at: event.at)
            #expect(ratio < 3, "click at \(event.at) s: \(ratio)× rougher than steady audio")
        }
    }

    static func pct(_ x: Double) -> String { String(format: "%.1f%%", x * 100) }
}

@Suite("Recorded rooms")
struct RecordedRoomTests {
    static let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Sources/Timbre/Resources").standardizedFileURL

    @Test("The Room preset loads the bundled recording at common device rates", arguments: [44_100.0, 48_000, 96_000])
    func roomLoads(rate: Double) {
        ReverbRooms.useRecordings(in: Self.resources)
        let room = ReverbRooms.describe(.room, sampleRate: rate)
        #expect(room.recorded)
        #expect(room.seconds > 0.4 && room.seconds < 1.0, "room response is \(room.seconds) s")
    }

    @Test("The recorded room reverberates cleanly: no clipping, decays to silence")
    func roomRenders() {
        ReverbRooms.useRecordings(in: Self.resources)
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        chain.parameters.preset = .room
        chain.parameters.reverbAmount.value = 1
        // A short burst, then silence: the room's tail must fade out, not hiss on.
        let out = render(chain, seconds: 3) { n in
            guard n >= 24_000, n < 26_400 else { return (0, 0) }
            let v = Float(0.4 * sin(2 * .pi * 300 * Double(n) / 48_000)); return (v, v)
        }
        let peak = out.left.map(abs).max() ?? 0
        #expect(peak <= 0.8911 && peak.isFinite)
        let tail = rms(out.left, 96_000..<144_000)
        #expect(tail < 1e-4, "after 1.5 s the room should be silent, measured \(tail)")
    }
}

@Suite("Reverb tone")
struct ReverbToneTests {
    /// Energy above 5 kHz relative to 300 Hz–2 kHz in the reverb, `ms` after a click.
    static func brightness(_ preset: ReverbPreset, _ engine: ReverbEngineKind, at ms: Int) -> Double {
        let chain = EffectsChain()
        chain.prepare(sampleRate: 48_000)
        chain.parameters.preset = preset; chain.parameters.engine = engine; chain.parameters.reverbAmount.value = 1
        let out = render(chain, seconds: 3) { n in n == 48_000 ? (0.9, 0.9) : (0, 0) }
        func onePole(_ x: [Float], _ f: Double, high: Bool) -> [Float] {
            let a = Float(exp(-2 * .pi * f / 48_000)); var y: Float = 0; var out = [Float](repeating: 0, count: x.count)
            for i in x.indices { y = (1 - a) * x[i] + a * y; out[i] = high ? x[i] - y : y }
            return out
        }
        var hi = out.left; for _ in 0..<4 { hi = onePole(hi, 5_000, high: true) }
        var mid = out.left; for _ in 0..<2 { mid = onePole(mid, 300, high: true) }; for _ in 0..<2 { mid = onePole(mid, 2_000, high: false) }
        let r = (48_000 + ms * 48)..<(48_000 + ms * 48 + 2_400)
        let eh = r.reduce(0.0) { $0 + Double(hi[$1] * hi[$1]) }, em = r.reduce(0.0) { $0 + Double(mid[$1] * mid[$1]) }
        return 10 * log10(eh / em)
    }

    @Test("The Hall's treble dies away like a real hall's, so it doesn't hiss", arguments: [ReverbEngineKind.convolution, .algorithmic])
    func hallDoesNotHiss(engine: ReverbEngineKind) {
        let early = Self.brightness(.hall, engine, at: 30), late = Self.brightness(.hall, engine, at: 1_000)
        print("\(engine) Hall — treble vs mids: \(String(format: "%.0f", early)) dB early, \(String(format: "%.0f", late)) dB after 1 s")
        #expect(late < -30, "a bright tail reads as hiss")
        #expect(early > -20, "but the start shouldn't be dull")
    }
}
