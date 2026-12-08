import CoreAudio
import Synchronization

/// A Float the UI writes and the audio thread reads, without locks or torn values.
public final class AtomicFloat: Sendable {
    private let bits: Atomic<UInt32>
    public init(_ value: Float) { bits = Atomic(value.bitPattern) }
    public var value: Float {
        get { Float(bitPattern: bits.load(ordering: .relaxed)) }
        set { bits.store(newValue.bitPattern, ordering: .relaxed) }
    }
}

/// An Int the UI writes and the audio thread reads, without locks.
public final class AtomicInt: Sendable {
    private let storage: Atomic<Int>
    public init(_ value: Int) { storage = Atomic(value) }
    public var value: Int {
        get { storage.load(ordering: .relaxed) }
        set { storage.store(newValue, ordering: .relaxed) }
    }
}

/// The largest block any stage processes at once; the chain splits bigger I/O buffers.
enum Block {
    static let capacity = 512
}

/// A level that ramps linearly between 0 and 1 over a fixed time.
struct Fade {
    private(set) var level: Float = 0
    private var step: Float = 1

    mutating func configure(seconds: Float, sampleRate: Float) {
        step = 1 / max(1, seconds * sampleRate)
        level = 0
    }

    /// Starts again from 0.
    mutating func restart() { level = 0 }

    /// Goes straight to fully on or off.
    mutating func jump(on: Bool) { level = on ? 1 : 0 }

    @inline(__always) mutating func advance(on: Bool) -> Float {
        level = on ? min(1, level + step) : max(0, level - step)
        return level
    }
}

/// Switches a stage in and out by crossfading its output with its own input, so
/// turning an effect on or off never clicks. While the stage is fully on it costs
/// nothing extra; while fully off the stage isn't run at all.
final class Crossfader {
    enum Curve {
        /// For outputs that stay in step with the input (filters): no level bump mid-fade.
        /// S-shaped, so the fade has no corner where it starts or ends.
        case linear
        /// For outputs that drift from the input (pitch, time shifts): constant power.
        case equalPower
    }

    private let curve: Curve
    private var fade = Fade()
    private let dry = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                       UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))

    init(curve: Curve) {
        self.curve = curve
        dry.0.initialize(repeating: 0, count: Block.capacity)
        dry.1.initialize(repeating: 0, count: Block.capacity)
    }

    deinit { dry.0.deallocate(); dry.1.deallocate() }

    func prepare(seconds: Float, sampleRate: Double) { fade.configure(seconds: seconds, sampleRate: Float(sampleRate)) }

    /// True when the stage is fully off and should be skipped.
    func isIdle(on: Bool) -> Bool { !on && fade.level == 0 }
    /// True on the first block after the stage was idle, before any fading.
    func isStarting(on: Bool) -> Bool { on && fade.level == 0 }

    /// Runs `process` on the block in place, blending with the dry input while fading.
    func run(on: Bool, _ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int,
             _ process: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>, Int) -> Void) {
        if isIdle(on: on) { return }
        if on && fade.level == 1 { process(left, right, frames); return }
        dry.0.update(from: left, count: frames)
        dry.1.update(from: right, count: frames)
        process(left, right, frames)
        for i in 0..<frames {
            let g = fade.advance(on: on)
            let (wet, keep): (Float, Float)
            switch curve {
            case .linear:
                let eased = g * g * (3 - 2 * g)
                (wet, keep) = (eased, 1 - eased)
            case .equalPower: (wet, keep) = (sinf(g * .pi / 2), cosf(g * .pi / 2))
            }
            left[i] = dry.0[i] * keep + left[i] * wet
            right[i] = dry.1[i] * keep + right[i] * wet
        }
    }
}

/// One channel's samples inside an AudioBufferList, interleaved or not.
///
/// Reads the list with plain pointer arithmetic: the CoreAudio overlay's buffer-list
/// collection is generic across modules and costs runtime metadata lookups on every
/// real-time callback (found by inspecting the compiled binary).
struct Channel {
    let data: UnsafeMutablePointer<Float>
    let stride: Int
    let frames: Int

    /// Byte offset of `mBuffers` in AudioBufferList (a UInt32 count, padded to the
    /// 8-byte alignment of AudioBuffer). Checked by the tests.
    static let buffersOffset = 8

    init?(_ list: UnsafeMutablePointer<AudioBufferList>, _ channel: Int) {
        let count = Int(list.pointee.mNumberBuffers)
        let buffers = (UnsafeMutableRawPointer(list) + Self.buffersOffset).assumingMemoryBound(to: AudioBuffer.self)
        var remaining = channel
        for index in 0..<count {
            let buffer = buffers[index]
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let raw = buffer.mData else { continue }
            if remaining < channels {
                data = raw.assumingMemoryBound(to: Float.self) + remaining
                stride = channels
                frames = Int(buffer.mDataByteSize) / (MemoryLayout<Float>.size * channels)
                return
            }
            remaining -= channels
        }
        return nil
    }
}

/// A two-buffer AudioBufferList written with plain pointers, for handing planar
/// stereo to Apple's audio units on the real-time thread.
struct StereoBufferList {
    let list: UnsafeMutablePointer<AudioBufferList>

    init() {
        let size = Channel.buffersOffset + 2 * MemoryLayout<AudioBuffer>.stride
        list = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8).bindMemory(to: AudioBufferList.self, capacity: 1)
        list.pointee.mNumberBuffers = 2
    }

    func free() { UnsafeMutableRawPointer(list).deallocate() }

    /// Points the list at `left` and `right`, `frames` samples each.
    func point(at left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        list.pointee.mNumberBuffers = 2
        let buffers = (UnsafeMutableRawPointer(list) + Channel.buffersOffset).assumingMemoryBound(to: AudioBuffer.self)
        buffers[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: left)
        buffers[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(frames * 4), mData: right)
    }
}

struct BiquadState { var z1: Float = 0, z2: Float = 0 }

/// RBJ cookbook biquad, transposed direct form II.
struct Biquad {
    var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

    @inline(__always) func run(_ x: Float, _ s: inout BiquadState) -> Float {
        let y = b0 * x + s.z1
        s.z1 = b1 * x - a1 * y + s.z2
        s.z2 = b2 * x - a2 * y
        return y
    }

    static func lowShelf(frequency: Float, slope: Float, gainDB: Float, sampleRate: Float) -> Biquad {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * frequency / sampleRate
        let cosw = cosf(w0)
        let alpha = sinf(w0) / 2 * sqrtf((a + 1 / a) * (1 / slope - 1) + 2)
        let root = 2 * sqrtf(a) * alpha
        let a0 = (a + 1) + (a - 1) * cosw + root
        return Biquad(b0: a * ((a + 1) - (a - 1) * cosw + root) / a0,
                      b1: 2 * a * ((a - 1) - (a + 1) * cosw) / a0,
                      b2: a * ((a + 1) - (a - 1) * cosw - root) / a0,
                      a1: -2 * ((a - 1) + (a + 1) * cosw) / a0,
                      a2: ((a + 1) + (a - 1) * cosw - root) / a0)
    }

    static func highShelf(frequency: Float, slope: Float, gainDB: Float, sampleRate: Float) -> Biquad {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * frequency / sampleRate
        let cosw = cosf(w0)
        let alpha = sinf(w0) / 2 * sqrtf((a + 1 / a) * (1 / slope - 1) + 2)
        let root = 2 * sqrtf(a) * alpha
        let a0 = (a + 1) - (a - 1) * cosw + root
        return Biquad(b0: a * ((a + 1) + (a - 1) * cosw + root) / a0,
                      b1: -2 * a * ((a - 1) + (a + 1) * cosw) / a0,
                      b2: a * ((a + 1) + (a - 1) * cosw - root) / a0,
                      a1: 2 * ((a - 1) - (a + 1) * cosw) / a0,
                      a2: ((a + 1) - (a - 1) * cosw - root) / a0)
    }

    static func peaking(frequency: Float, q: Float, gainDB: Float, sampleRate: Float) -> Biquad {
        let a = powf(10, gainDB / 40)
        let w0 = 2 * Float.pi * frequency / sampleRate
        let cosw = cosf(w0), alpha = sinf(w0) / (2 * q)
        let a0 = 1 + alpha / a
        return Biquad(b0: (1 + alpha * a) / a0, b1: -2 * cosw / a0, b2: (1 - alpha * a) / a0,
                      a1: -2 * cosw / a0, a2: (1 - alpha / a) / a0)
    }

    static func lowPass(frequency: Float, q: Float, sampleRate: Float) -> Biquad {
        let w0 = 2 * Float.pi * frequency / sampleRate
        let cosw = cosf(w0), alpha = sinf(w0) / (2 * q)
        let a0 = 1 + alpha
        return Biquad(b0: (1 - cosw) / 2 / a0, b1: (1 - cosw) / a0, b2: (1 - cosw) / 2 / a0,
                      a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
    }

    static func highPass(frequency: Float, q: Float, sampleRate: Float) -> Biquad {
        let w0 = 2 * Float.pi * frequency / sampleRate
        let cosw = cosf(w0), alpha = sinf(w0) / (2 * q)
        let a0 = 1 + alpha
        return Biquad(b0: (1 + cosw) / 2 / a0, b1: -(1 + cosw) / a0, b2: (1 + cosw) / 2 / a0,
                      a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
    }
}
