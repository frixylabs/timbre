import Foundation

/// The last stage: a stereo-linked look-ahead peak limiter, so no combination of
/// effects can clip. Audio is delayed by about 3 ms and the gain is lowered smoothly
/// just ahead of each peak instead of reshaping the waveform. Peaks that fall
/// between samples, which the Bluetooth codec would still clip, are estimated too.
///
/// Below the ceiling the gain is exactly 1, so the output is the input, delayed.
final class MasterLimiter {
    /// −1 dBFS, the usual ceiling for audio that is encoded again (AAC, LDAC).
    static let ceiling: Float = 0.891
    private static let lookAheadSeconds = 0.003
    private static let releaseSeconds = 0.12
    private static let capacity = 1 << 11
    private static let mask = capacity - 1

    /// Ramp length for the gain (B); peaks are held one sample longer than the
    /// audio is delayed (D = H = B + 1), so the gain is always down in time.
    private var ramp = 144
    private(set) var latencyFrames = 145
    private var release: Float = 0

    private let delay = (UnsafeMutablePointer<Float>.allocate(capacity: capacity),
                         UnsafeMutablePointer<Float>.allocate(capacity: capacity))
    // Sliding-window minimum of the gain each sample needs (a monotonic queue).
    private let windowValue = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    private let windowIndex = UnsafeMutablePointer<Int>.allocate(capacity: capacity)
    private var windowHead = 0, windowCount = 0
    // Moving average of the released gain, which turns steps into smooth ramps.
    private let rampValues = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
    private var rampSum: Double = 0
    private var envelope: Float = 1
    private var index = 0
    // The last three samples per channel, for the between-sample estimate.
    private var history = (SIMD4<Float>(), SIMD4<Float>())

    init() {
        delay.0.initialize(repeating: 0, count: Self.capacity)
        delay.1.initialize(repeating: 0, count: Self.capacity)
        windowValue.initialize(repeating: 1, count: Self.capacity)
        windowIndex.initialize(repeating: 0, count: Self.capacity)
        rampValues.initialize(repeating: 1, count: Self.capacity)
    }

    deinit {
        delay.0.deallocate(); delay.1.deallocate()
        windowValue.deallocate(); windowIndex.deallocate(); rampValues.deallocate()
    }

    func prepare(sampleRate: Double) {
        ramp = max(1, min(Self.capacity / 2, Int(Self.lookAheadSeconds * sampleRate)))
        latencyFrames = ramp + 1
        release = Float(1 - exp(-1 / (Self.releaseSeconds * sampleRate)))
        delay.0.update(repeating: 0, count: Self.capacity)
        delay.1.update(repeating: 0, count: Self.capacity)
        rampValues.update(repeating: 1, count: Self.capacity)
        rampSum = Double(ramp)
        windowHead = 0; windowCount = 0; envelope = 1; index = 0
        history = (SIMD4<Float>(), SIMD4<Float>())
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        let mask = Self.mask, hold = latencyFrames
        for i in 0..<frames {
            let l = left[i], r = right[i]
            history.0 = SIMD4(history.0[1], history.0[2], history.0[3], l)
            history.1 = SIMD4(history.1[1], history.1[2], history.1[3], r)
            let peak = max(max(abs(l), abs(r)), max(abs(Self.between(history.0)), abs(Self.between(history.1))))
            let needed = peak > Self.ceiling ? Self.ceiling / peak : 1

            while windowCount > 0, windowValue[(windowHead + windowCount - 1) & mask] >= needed { windowCount -= 1 }
            windowValue[(windowHead + windowCount) & mask] = needed
            windowIndex[(windowHead + windowCount) & mask] = index
            windowCount += 1
            while windowIndex[windowHead & mask] < index - hold { windowHead += 1; windowCount -= 1 }
            let target = windowValue[windowHead & mask]

            // Drop at once (the ramp below smooths it); recover over the release time.
            envelope = target < envelope ? target : envelope + (target - envelope) * release
            let slot = index & mask
            rampSum += Double(envelope) - Double(rampValues[(index - ramp) & mask])
            rampValues[slot] = envelope
            let gain = min(1, Float(rampSum / Double(ramp)))

            delay.0[slot] = l; delay.1[slot] = r
            let outL = delay.0[(index - hold) & mask], outR = delay.1[(index - hold) & mask]
            index += 1
            left[i] = gain == 1 ? outL : max(-1, min(1, outL * gain))
            right[i] = gain == 1 ? outR : max(-1, min(1, outR * gain))
        }
        // Keep the running sum exact over long sessions.
        if index & 0xFFFF < frames {
            var sum: Double = 0
            for k in 0..<ramp { sum += Double(rampValues[(index - 1 - k) & mask]) }
            rampSum = sum
        }
    }

    /// The waveform's value halfway between the middle two samples (4-point cubic).
    @inline(__always) private static func between(_ x: SIMD4<Float>) -> Float {
        (9 * (x[1] + x[2]) - x[0] - x[3]) / 16
    }
}
