import Accelerate
import AVFoundation

/// Stereo convolution reverb.
///
/// True stereo: each side of the music drives its own side of the room (with some
/// of the other side mixed in, as a real room hears both speakers), so the reverb
/// keeps the music's stereo image instead of collapsing it to mono.
/// Uniformly partitioned overlap-save convolution: the reverb runs one block
/// (`blockSize` samples) behind, which simply adds to the pre-delay. Switching
/// rooms keeps the recent input and crossfades from the old room to the new one
/// over a few blocks, so the tail carries on instead of cutting off. Everything is
/// allocated in `prepare`; `process` only touches preallocated memory.
final class ConvolutionReverb: ReverbCore {
    let dryDuck: Float = 0.4
    let wetLevel: Float = 0.85

    private static let blockSize = 512
    private static let fftSize = blockSize * 2
    private static let half = fftSize / 2
    /// Blocks over which a room change crossfades (about 85 ms at 48 kHz).
    private static let switchBlocks = 8
    private let log2n = vDSP_Length(log2(Double(fftSize)))
    private let fft: FFTSetup

    private var responses = ContiguousArray<ImpulseSpectra>()
    private var preparedRate: Double = 0
    private var current: ImpulseSpectra?
    private var currentPreset: ReverbPreset?
    private var outgoing: ImpulseSpectra?
    private var switchBlock = 0

    // Frequency-domain delay line of past input blocks.
    private var historyCapacity = 1
    private var historyReal = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var historyImag = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var historyPosition = 0

    /// The last two input blocks, left then right (`fftSize` each).
    private let window = UnsafeMutablePointer<Float>.allocate(capacity: 2 * fftSize)
    private let work = Spectrum(count: half)
    private let accumulator = Spectrum(count: half)
    private let wetOut = (UnsafeMutablePointer<Float>.allocate(capacity: blockSize), UnsafeMutablePointer<Float>.allocate(capacity: blockSize))
    private let fadingOut = (UnsafeMutablePointer<Float>.allocate(capacity: blockSize), UnsafeMutablePointer<Float>.allocate(capacity: blockSize))
    private let timeScratch = UnsafeMutablePointer<Float>.allocate(capacity: fftSize)
    private var blockPosition = 0
    /// Eases the input in after a reset, so the room fills smoothly instead of starting with a jump.
    private var inputFade = Fade()

    init() {
        fft = vDSP_create_fftsetup(vDSP_Length(log2(Double(Self.fftSize))), FFTRadix(kFFTRadix2))!
        historyReal.initialize(to: 0); historyImag.initialize(to: 0)
        window.initialize(repeating: 0, count: 2 * Self.fftSize)
        timeScratch.initialize(repeating: 0, count: Self.fftSize)
        for buffer in [wetOut.0, wetOut.1, fadingOut.0, fadingOut.1] { buffer.initialize(repeating: 0, count: Self.blockSize) }
    }

    deinit {
        vDSP_destroy_fftsetup(fft)
        historyReal.deallocate(); historyImag.deallocate()
        window.deallocate(); timeScratch.deallocate()
        for buffer in [wetOut.0, wetOut.1, fadingOut.0, fadingOut.1] { buffer.deallocate() }
    }

    /// Builds every room's spectra for this sample rate.
    func prepare(sampleRate: Double) {
        if sampleRate != preparedRate {
            responses = ContiguousArray(ReverbPreset.allCases.map { preset in
                let response = ImpulseResponse.recorded(preset, sampleRate: sampleRate)
                    ?? ImpulseResponse.generated(preset, sampleRate: sampleRate)
                return ImpulseSpectra(response, blockSize: Self.blockSize, fft: fft, log2n: log2n)
            })
            let partitions = responses.map(\.partitions).max() ?? 1
            historyReal.deallocate(); historyImag.deallocate()
            historyCapacity = partitions
            historyReal = .allocate(capacity: 2 * partitions * Self.half)
            historyImag = .allocate(capacity: 2 * partitions * Self.half)
            historyReal.initialize(repeating: 0, count: 2 * partitions * Self.half)
            historyImag.initialize(repeating: 0, count: 2 * partitions * Self.half)
            preparedRate = sampleRate
        }
        inputFade.configure(seconds: 0.04, sampleRate: Float(sampleRate))
        reset()
    }

    func reset() {
        historyReal.update(repeating: 0, count: 2 * historyCapacity * Self.half)
        historyImag.update(repeating: 0, count: 2 * historyCapacity * Self.half)
        window.update(repeating: 0, count: 2 * Self.fftSize)
        wetOut.0.update(repeating: 0, count: Self.blockSize)
        wetOut.1.update(repeating: 0, count: Self.blockSize)
        historyPosition = 0
        blockPosition = 0
        current = nil; currentPreset = nil; outgoing = nil
        inputFade.restart()
    }

    func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, wetLeft: UnsafeMutablePointer<Float>,
                 wetRight: UnsafeMutablePointer<Float>, frames: Int, preset: ReverbPreset) {
        if preset != currentPreset, preset.rawValue < responses.count {
            outgoing = current
            switchBlock = 0
            current = responses[preset.rawValue]
            currentPreset = preset
        }
        let block = Self.blockSize
        for frame in 0..<frames {
            // Each side plus half of the other, scaled so a centred sound keeps its level.
            let fade = inputFade.advance(on: true) / 1.5
            window[block + blockPosition] = (left[frame] + 0.5 * right[frame]) * fade
            window[Self.fftSize + block + blockPosition] = (right[frame] + 0.5 * left[frame]) * fade
            wetLeft[frame] = wetOut.0[blockPosition]
            wetRight[frame] = wetOut.1[blockPosition]
            blockPosition += 1
            if blockPosition == block {
                convolveBlock()
                blockPosition = 0
            }
        }
    }

    private func convolveBlock() {
        let half = Self.half, block = Self.blockSize
        // Transform [previous block | current block] of each side and store it in its history.
        for side in 0..<2 {
            let samples = window + side * Self.fftSize
            samples.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                var split = DSPSplitComplex(realp: work.real, imagp: work.imag)
                vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
                vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
            let slot = (side * historyCapacity + historyPosition) * half
            (historyReal + slot).update(from: work.real, count: half)
            (historyImag + slot).update(from: work.imag, count: half)
            samples.update(from: samples + block, count: block)
        }

        if let current {
            convolve(current, into: wetOut)
            if let outgoing {
                // Equal-power crossfade from the old room to the new one across this block.
                convolve(outgoing, into: fadingOut)
                let total = Float(Self.switchBlocks * block)
                for i in 0..<block {
                    let g = Float(switchBlock * block + i + 1) / total
                    let incoming = sinf(g * .pi / 2), fading = cosf(g * .pi / 2)
                    wetOut.0[i] = wetOut.0[i] * incoming + fadingOut.0[i] * fading
                    wetOut.1[i] = wetOut.1[i] * incoming + fadingOut.1[i] * fading
                }
                switchBlock += 1
                if switchBlock >= Self.switchBlocks { self.outgoing = nil }
            }
        }
        historyPosition = (historyPosition + 1) % historyCapacity
    }

    private func convolve(_ response: ImpulseSpectra, into output: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>)) {
        let half = Self.half, block = Self.blockSize
        for channel in 0..<2 {
            let sum = accumulator
            sum.clear()
            var dc: Float = 0, nyquist: Float = 0
            var acc = DSPSplitComplex(realp: sum.real + 1, imagp: sum.imag + 1)
            for partition in 0..<min(response.partitions, historyCapacity) {
                // Each side of the room hears its own input history.
                let slot = channel * historyCapacity + (historyPosition - partition + historyCapacity) % historyCapacity
                let xr = historyReal + slot * half, xi = historyImag + slot * half
                let h = response.spectrum(channel: channel, partition: partition)
                // vDSP packs the real DC and Nyquist bins into element 0.
                dc += xr[0] * h.real[0]
                nyquist += xi[0] * h.imag[0]
                var x = DSPSplitComplex(realp: xr + 1, imagp: xi + 1)
                var hh = DSPSplitComplex(realp: h.real + 1, imagp: h.imag + 1)
                vDSP_zvma(&x, 1, &hh, 1, &acc, 1, &acc, 1, vDSP_Length(half - 1))
            }
            sum.real[0] = dc
            sum.imag[0] = nyquist
            var split = DSPSplitComplex(realp: sum.real, imagp: sum.imag)
            vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_INVERSE))
            timeScratch.withMemoryRebound(to: DSPComplex.self, capacity: half) { complex in
                vDSP_ztoc(&split, 1, complex, 2, vDSP_Length(half))
            }
            // Overlap-save: the second half is the valid linear-convolution output.
            var scale = 1 / Float(4 * Self.fftSize)
            vDSP_vsmul(timeScratch + block, 1, &scale, channel == 0 ? output.0 : output.1, 1, vDSP_Length(block))
        }
    }
}

/// Split-complex scratch storage.
private final class Spectrum {
    let real: UnsafeMutablePointer<Float>
    let imag: UnsafeMutablePointer<Float>
    let count: Int
    init(count: Int) {
        self.count = count
        real = .allocate(capacity: count); real.initialize(repeating: 0, count: count)
        imag = .allocate(capacity: count); imag.initialize(repeating: 0, count: count)
    }
    func clear() { real.update(repeating: 0, count: count); imag.update(repeating: 0, count: count) }
    deinit { real.deallocate(); imag.deallocate() }
}

/// The impulse response split into blocks, each transformed once up front.
private final class ImpulseSpectra {
    let partitions: Int
    private let half: Int
    private let real: UnsafeMutablePointer<Float>
    private let imag: UnsafeMutablePointer<Float>

    init(_ response: ImpulseResponse, blockSize: Int, fft: FFTSetup, log2n: vDSP_Length) {
        half = blockSize
        partitions = max(1, (response.left.count + blockSize - 1) / blockSize)
        let count = 2 * partitions * half
        real = .allocate(capacity: count); imag = .allocate(capacity: count)
        let padded = UnsafeMutablePointer<Float>.allocate(capacity: 2 * blockSize)
        defer { padded.deallocate() }
        for (channel, samples) in [response.left, response.right].enumerated() {
            for partition in 0..<partitions {
                padded.initialize(repeating: 0, count: 2 * blockSize)
                let start = partition * blockSize
                for i in 0..<min(blockSize, samples.count - start) { padded[i] = samples[start + i] }
                let offset = (channel * partitions + partition) * half
                var split = DSPSplitComplex(realp: real + offset, imagp: imag + offset)
                padded.withMemoryRebound(to: DSPComplex.self, capacity: blockSize) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(blockSize)) }
                vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }
    }

    func spectrum(channel: Int, partition: Int) -> (real: UnsafeMutablePointer<Float>, imag: UnsafeMutablePointer<Float>) {
        let offset = (channel * partitions + partition) * half
        return (real + offset, imag + offset)
    }

    deinit { real.deallocate(); imag.deallocate() }
}

/// What a reverb room is built from, for tests and diagnostics.
public enum ReverbRooms {
    /// Overrides where recorded rooms are loaded from (call before `prepare`).
    public static func useRecordings(in directory: URL) { ImpulseResponse.directory = directory }

    /// Whether `preset` uses a recording at this rate, and how long its response is.
    public static func describe(_ preset: ReverbPreset, sampleRate: Double) -> (recorded: Bool, seconds: Double) {
        if let response = ImpulseResponse.recorded(preset, sampleRate: sampleRate) {
            return (true, Double(response.left.count) / sampleRate)
        }
        return (false, Double(ImpulseResponse.generated(preset, sampleRate: sampleRate).left.count) / sampleRate)
    }
}

/// A stereo impulse response normalized to unit energy per channel.
struct ImpulseResponse {
    var left: [Float]
    var right: [Float]

    /// Where recorded rooms (`ir-room.wav`, `ir-hall.wav`) are looked for; the app's
    /// resources unless set (tests point it at the source folder).
    nonisolated(unsafe) static var directory: URL? = nil

    /// A recorded response bundled as `ir-<preset>.wav`, resampled to the device rate.
    static func recorded(_ preset: ReverbPreset, sampleRate: Double) -> ImpulseResponse? {
        let name = "ir-\(preset)"
        guard let url = directory.map({ $0.appendingPathComponent(name + ".wav") })
                ?? Bundle.main.url(forResource: name, withExtension: "wav"),
              FileManager.default.fileExists(atPath: url.path),
              let file = try? AVAudioFile(forReading: url),
              let target = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: source)) != nil,
              let converter = AVAudioConverter(from: file.processingFormat, to: target) else { return nil }
        if file.processingFormat.channelCount == 1 { converter.channelMap = [0, 0] }
        let capacity = AVAudioFrameCount(Double(file.length) * sampleRate / file.processingFormat.sampleRate) + 1024
        guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var supplied = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if supplied { status.pointee = .endOfStream; return nil }
            supplied = true; status.pointee = .haveData; return source
        }
        guard error == nil, let data = converted.floatChannelData, converted.frameLength > 0 else { return nil }
        let frames = Int(converted.frameLength)
        var response = ImpulseResponse(left: Array(UnsafeBufferPointer(start: data[0], count: frames)),
                                       right: Array(UnsafeBufferPointer(start: data[1], count: frames)))
        response.trimSilence()
        response.normalize()
        return response
    }

    /// A synthetic room: sparse early reflections, then a dense, decorrelated tail.
    /// The tail is built in four frequency bands, each with its own decay, because a
    /// real hall absorbs treble far faster than bass (air and soft surfaces): the top
    /// end dies in under a second while the lows ring on. A single broadband decay
    /// leaves a long bright wash that sounds like hiss on "s" sounds and cymbals.
    static func generated(_ preset: ReverbPreset, sampleRate: Double) -> ImpulseResponse {
        let p: (rt60: Double, preDelay: Double, reflections: Int, reflectionSpan: Double, buildUp: Double, reflectionLevel: Float)
        switch preset {
        case .room: p = (0.8, 0.003, 10, 0.022, 0.008, 0.9)
        case .hall: p = (2.4, 0.016, 16, 0.060, 0.025, 0.7)
        }
        let rate = sampleRate
        let length = Int((p.preDelay + p.rt60 * 1.15) * rate)
        // (lower edge Hz, upper edge Hz, decay as a share of rt60, level)
        let bands: [(Float, Float, Double, Float)] = [
            (35, 250, 1.12, 1.0),
            (250, 2_000, 1.0, 1.0),
            (2_000, 6_000, 0.6, 1.0),
            (6_000, Float(rate) * 0.45, 0.3, 0.8),
        ]
        var random = SplitMix(seed: 0x584D36 &+ UInt64(preset.rawValue))
        func tail(_ seed: UInt64) -> [Float] {
            var rng = SplitMix(seed: seed)
            let start = Int(p.preDelay * rate)
            var noise = [Float](repeating: 0, count: length)
            for i in start..<length { noise[i] = Float((rng.unit() + rng.unit() + rng.unit() - 1.5) * 2) }
            var out = [Float](repeating: 0, count: length)
            for (low, high, share, level) in bands {
                // A band of the noise: two high-passes and two low-passes (fourth-order edges).
                let hp = Biquad.highPass(frequency: low, q: 0.707, sampleRate: Float(rate))
                let lp = Biquad.lowPass(frequency: min(high, Float(rate) * 0.45), q: 0.707, sampleRate: Float(rate))
                var states = (BiquadState(), BiquadState(), BiquadState(), BiquadState())
                let rt = p.rt60 * share
                for i in start..<length {
                    let t = Double(i - start) / rate
                    var x = hp.run(hp.run(noise[i], &states.0), &states.1)
                    x = lp.run(lp.run(x, &states.2), &states.3)
                    let envelope = exp(-6.907755 * t / rt) * (1 - exp(-t / p.buildUp))
                    out[i] += x * level * Float(envelope)
                }
            }
            return out
        }
        var left = tail(random.next()), right = tail(random.next())
        var energy: Float = 0
        vDSP_svesq(left, 1, &energy, vDSP_Length(left.count))
        let tailRMS = sqrt(energy / Float(max(1, Int(p.rt60 * rate / 6))))
        for k in 0..<p.reflections {
            let fraction = (Double(k) + random.unit()) / Double(p.reflections)
            let time = p.preDelay * 0.6 + fraction * fraction * p.reflectionSpan
            let gain = p.reflectionLevel * tailRMS * Float(1.4 / (1 + 6 * fraction)) * (random.unit() < 0.5 ? -1 : 1)
            let spread = Int(random.unit() * 0.0012 * rate)
            let index = Int(time * rate)
            if index + spread + 1 < length {
                left[index] += gain
                right[index + spread] += gain * Float(0.7 + 0.3 * random.unit())
            }
        }
        // Air absorption: the early reflections lose their very top too.
        let air = Biquad.lowPass(frequency: 12_000, q: 0.6, sampleRate: Float(rate))
        var airState = (BiquadState(), BiquadState())
        for i in 0..<length {
            left[i] = air.run(left[i], &airState.0)
            right[i] = air.run(right[i], &airState.1)
        }
        var response = ImpulseResponse(left: left, right: right)
        response.normalize()
        return response
    }

    mutating func normalize() {
        var l: Float = 0, r: Float = 0
        vDSP_svesq(left, 1, &l, vDSP_Length(left.count))
        vDSP_svesq(right, 1, &r, vDSP_Length(right.count))
        var scale = 1 / max(1e-9, sqrt((l + r) / 2))
        vDSP_vsmul(left, 1, &scale, &left, 1, vDSP_Length(left.count))
        vDSP_vsmul(right, 1, &scale, &right, 1, vDSP_Length(right.count))
    }

    mutating func trimSilence() {
        let threshold: Float = 1e-4
        let last = max(left.lastIndex { abs($0) > threshold } ?? 0, right.lastIndex { abs($0) > threshold } ?? 0)
        left = Array(left.prefix(last + 1)); right = Array(right.prefix(last + 1))
    }
}

private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}
