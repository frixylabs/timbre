import Foundation

/// Stereo feedback-delay-network reverb with one tank per room. Switching rooms
/// lets the old room's tail ring out and fade while the new room takes the input,
/// instead of cutting the tail off.
final class AlgorithmicReverb: ReverbCore {
    let dryDuck: Float = 0.45
    let wetLevel: Float = 0.9

    private let tanks = ContiguousArray(ReverbPreset.allCases.map { FDNTank(shape: AlgorithmicReverb.shape($0)) })
    private var current: Int?
    private var outgoing: Int?
    private var outgoingGain: Float = 0
    private var outgoingStep: Float = 0
    /// Eases the input into a freshly cleared room, so it fills smoothly instead of starting with a jump.
    private var inputFade = Fade()

    func prepare(sampleRate: Double) {
        for tank in tanks { tank.prepare(sampleRate: Float(min(192_000, max(8_000, sampleRate)))) }
        outgoingStep = Float(1 / (0.3 * sampleRate))
        inputFade.configure(seconds: 0.04, sampleRate: Float(sampleRate))
        reset()
    }

    func reset() {
        current = nil; outgoing = nil
    }

    func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, wetLeft: UnsafeMutablePointer<Float>,
                 wetRight: UnsafeMutablePointer<Float>, frames: Int, preset: ReverbPreset) {
        if current != preset.rawValue {
            outgoing = current
            outgoingGain = 1
            tanks[preset.rawValue].clear()
            inputFade.restart()
            current = preset.rawValue
        }
        let tank = tanks[preset.rawValue]
        let fading = outgoing.map { tanks[$0] }
        for i in 0..<frames {
            var (l, r) = tank.tick((left[i] + right[i]) * 0.5 * inputFade.advance(on: true))
            if let fading {
                // The old room gets no new input; its tail rings on and fades over 0.3 s.
                let (fl, fr) = fading.tick(0)
                l += fl * outgoingGain; r += fr * outgoingGain
                outgoingGain = max(0, outgoingGain - outgoingStep)
            }
            wetLeft[i] = l; wetRight[i] = r
        }
        if fading != nil, outgoingGain == 0 { outgoing = nil }
    }

    /// (delay-length scale, RT60 seconds, high-frequency damping 0…1, pre-delay seconds)
    private static func shape(_ preset: ReverbPreset) -> FDNTank.Shape {
        switch preset {
        case .room: FDNTank.Shape(size: 0.55, rt60: 0.9, damping: 0.30, preDelay: 0.006)
        case .hall: FDNTank.Shape(size: 1.15, rt60: 2.6, damping: 0.38, preDelay: 0.020)
        }
    }
}

/// One room: pre-delay, input diffusion, and eight damped delay lines mixed through
/// an orthogonal Hadamard matrix. Memory is sized for the room in `prepare`.
private final class FDNTank {
    struct Shape { let size, rt60, damping, preDelay: Float }

    private static let lineCount = 8
    private static let baseLengths: [Float] = [0.0297, 0.0371, 0.0411, 0.0437, 0.0533, 0.0599, 0.0677, 0.0793]
    private static let allpassLengths: [Float] = [0.00477, 0.00359, 0.01273, 0.00930]

    private let shape: Shape
    private var lineCapacity = 1, allpassCapacity = 1, preDelayCapacity = 1
    private var lines = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var allpasses = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private var preDelay = UnsafeMutablePointer<Float>.allocate(capacity: 1)
    private let lineLength = UnsafeMutablePointer<Int>.allocate(capacity: lineCount)
    private let lineGain = UnsafeMutablePointer<Float>.allocate(capacity: lineCount)
    private let lineFilter = UnsafeMutablePointer<Float>.allocate(capacity: lineCount)
    private let allpassLength = UnsafeMutablePointer<Int>.allocate(capacity: 4)
    private var lineWrite = 0, allpassWrite = 0, preDelayWrite = 0, preDelayLength = 1

    init(shape: Shape) {
        self.shape = shape
        lines.initialize(to: 0); allpasses.initialize(to: 0); preDelay.initialize(to: 0)
        lineLength.initialize(repeating: 1, count: Self.lineCount)
        lineGain.initialize(repeating: 0, count: Self.lineCount)
        lineFilter.initialize(repeating: 0, count: Self.lineCount)
        allpassLength.initialize(repeating: 1, count: 4)
    }

    deinit {
        lines.deallocate(); allpasses.deallocate(); preDelay.deallocate()
        lineLength.deallocate(); lineGain.deallocate(); lineFilter.deallocate(); allpassLength.deallocate()
    }

    private static func powerOfTwo(above n: Int) -> Int { var c = 1; while c <= n { c <<= 1 }; return c }

    func prepare(sampleRate: Float) {
        var longest = 1
        for i in 0..<Self.lineCount {
            let length = max(1, Int(Self.baseLengths[i] * shape.size * sampleRate))
            lineLength[i] = length
            longest = max(longest, length)
            // Per-line gain so every line decays 60 dB in RT60 seconds.
            lineGain[i] = powf(10, -3 * Float(length) / (shape.rt60 * sampleRate))
        }
        var longestAllpass = 1
        for i in 0..<4 {
            allpassLength[i] = max(1, Int(Self.allpassLengths[i] * max(1, shape.size * 0.8) * sampleRate))
            longestAllpass = max(longestAllpass, allpassLength[i])
        }
        preDelayLength = max(1, Int(shape.preDelay * sampleRate))

        lines.deallocate(); allpasses.deallocate(); preDelay.deallocate()
        lineCapacity = Self.powerOfTwo(above: longest)
        allpassCapacity = Self.powerOfTwo(above: longestAllpass)
        preDelayCapacity = Self.powerOfTwo(above: preDelayLength)
        lines = .allocate(capacity: Self.lineCount * lineCapacity)
        allpasses = .allocate(capacity: 4 * allpassCapacity)
        preDelay = .allocate(capacity: preDelayCapacity)
        lines.initialize(repeating: 0, count: Self.lineCount * lineCapacity)
        allpasses.initialize(repeating: 0, count: 4 * allpassCapacity)
        preDelay.initialize(repeating: 0, count: preDelayCapacity)
        clear()
    }

    func clear() {
        lines.update(repeating: 0, count: Self.lineCount * lineCapacity)
        allpasses.update(repeating: 0, count: 4 * allpassCapacity)
        preDelay.update(repeating: 0, count: preDelayCapacity)
        lineFilter.update(repeating: 0, count: Self.lineCount)
    }

    @inline(__always) func tick(_ x: Float) -> (Float, Float) {
        // Pre-delay separates the dry sound from the room, which reads as distance.
        let preMask = preDelayCapacity - 1
        preDelay[preDelayWrite] = x
        var signal = preDelay[(preDelayWrite - preDelayLength) & preMask]
        preDelayWrite = (preDelayWrite + 1) & preMask

        // Input diffusion smears transients before they reach the tank.
        let apMask = allpassCapacity - 1
        for i in 0..<4 {
            let base = allpasses + i * allpassCapacity
            let delayed = base[(allpassWrite - allpassLength[i]) & apMask]
            let v = signal + 0.62 * delayed
            signal = delayed - 0.62 * v
            base[allpassWrite] = v
        }
        allpassWrite = (allpassWrite + 1) & apMask

        // Read, damp, mix through an orthogonal Hadamard matrix, feed back.
        let lineMask = lineCapacity - 1
        var s = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
        withUnsafeMutableBytes(of: &s) { raw in
            let v = raw.bindMemory(to: Float.self)
            for i in 0..<Self.lineCount {
                let line = lines + i * lineCapacity
                let read = line[(lineWrite - lineLength[i]) & lineMask]
                lineFilter[i] = read + shape.damping * (lineFilter[i] - read)
                v[i] = lineFilter[i]
            }
        }
        let outL = s.0 - s.2 + s.4 - s.6 + 0.5 * (s.1 + s.5)
        let outR = s.1 - s.3 + s.5 - s.7 + 0.5 * (s.2 + s.6)
        let a0 = s.0 + s.1, a1 = s.0 - s.1, a2 = s.2 + s.3, a3 = s.2 - s.3
        let a4 = s.4 + s.5, a5 = s.4 - s.5, a6 = s.6 + s.7, a7 = s.6 - s.7
        let b0 = a0 + a2, b1 = a1 + a3, b2 = a0 - a2, b3 = a1 - a3
        let b4 = a4 + a6, b5 = a5 + a7, b6 = a4 - a6, b7 = a5 - a7
        let norm: Float = 0.35355339 // 1/sqrt(8)
        var mixed = ((b0 + b4), (b1 + b5), (b2 + b6), (b3 + b7), (b0 - b4), (b1 - b5), (b2 - b6), (b3 - b7))
        withUnsafeBytes(of: &mixed) { raw in
            let m = raw.bindMemory(to: Float.self)
            for i in 0..<Self.lineCount {
                let line = lines + i * lineCapacity
                let injected = signal * (i & 1 == 0 ? 0.5 : -0.5)
                line[lineWrite] = injected + m[i] * norm * lineGain[i]
            }
        }
        lineWrite = (lineWrite + 1) & lineMask
        return (outL * 0.45, outR * 0.45)
    }
}
