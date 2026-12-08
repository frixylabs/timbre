import CoreAudio
import Darwin

/// Settings the UI writes and the audio thread reads, lock-free.
public final class EffectParameters: Sendable {
    /// Pitch shift in cents; 0 is off.
    public let pitchCents = AtomicFloat(0)
    /// 1 uses the natural-voice pitch engine (formants kept in place, no "chipmunk"
    /// voices); 0 uses the precise engine (exactly in tune, less delay).
    public let pitchKeepsVoice = AtomicInt(0)
    /// Bass boost in dB, 0…18; 0 is off.
    public let bassGain = AtomicFloat(0)
    /// Graphic equalizer gains in dB, one per band (31 Hz…16 kHz); all 0 is off.
    public let equalizerGains = (0..<EffectsChain.equalizerBands).map { _ in AtomicFloat(0) }
    /// 1 when spatial sound is on.
    public let spatialEnabled = AtomicInt(0)
    /// Reverb amount, 0…1; 0 is off.
    public let reverbAmount = AtomicFloat(0)
    public let reverbPreset = AtomicInt(ReverbPreset.hall.rawValue)
    public let reverbEngine = AtomicInt(ReverbEngineKind.convolution.index)

    public var preset: ReverbPreset {
        get { ReverbPreset(rawValue: reverbPreset.value) ?? .hall }
        set { reverbPreset.value = newValue.rawValue }
    }
    public var engine: ReverbEngineKind {
        get { ReverbEngineKind(index: reverbEngine.value) }
        set { reverbEngine.value = newValue.index }
    }
}

/// Everything Timbre does to the Mac's sound, in order:
/// pitch → equalizer → bass → spatial → reverb → master limiter.
///
/// `render` runs on Core Audio's real-time thread and never allocates, locks or
/// waits. The UI only writes `parameters`; each stage glides to new values and
/// crossfades when switched on or off, so no change ever clicks, and the limiter
/// at the end keeps any combination from clipping.
public final class EffectsChain: @unchecked Sendable {
    public let parameters = EffectParameters()
    /// The largest block the stages process at once; bigger I/O buffers are split.
    public static let blockFrames = Block.capacity
    /// Bands in the graphic equalizer.
    public static let equalizerBands = EqualizerStage.bandCount

    private let pitch = PitchStage()
    private let equalizer = EqualizerStage()
    private let bass = BassStage()
    private let spatial = SpatialStage()
    private let reverb = ReverbStage()
    private let limiter = MasterLimiter()
    private let left = UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity)
    private let right = UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity)

    public private(set) var sampleRate: Double = 0

    public init() {
        left.initialize(repeating: 0, count: Block.capacity)
        right.initialize(repeating: 0, count: Block.capacity)
    }

    deinit { left.deallocate(); right.deallocate() }

    /// Sets every stage up for this sample rate. Call while audio is stopped.
    public func prepare(sampleRate: Double) {
        self.sampleRate = sampleRate
        pitch.prepare(sampleRate: sampleRate)
        equalizer.prepare(sampleRate: sampleRate)
        bass.prepare(sampleRate: sampleRate)
        spatial.prepare(sampleRate: sampleRate)
        reverb.prepare(sampleRate: sampleRate)
        limiter.prepare(sampleRate: sampleRate)
    }

    /// Frames of delay the chain adds with every effect off (the limiter's look-ahead).
    public var latencyFrames: Int { limiter.latencyFrames }

    /// Moves the spatial stage. Safe to call from the main thread while rendering.
    public func place(_ scene: SpatialScene) { spatial.place(scene) }

    /// Turns the spatial stage's own distance room on or off (on by default). The app
    /// leaves it on: spatial and the reverb each keep exactly what the user set. Main thread.
    public func setSpatialRoom(_ enabled: Bool) { spatial.setRoom(enabled) }

    /// Reads stereo from `input` (the system-audio tap) and writes the processed sound to `output`.
    public func render(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>) {
        #if arch(x86_64)
        // Intel processors slow down sharply on denormal numbers, which fading tails produce.
        withUnsafePointer(to: _FE_DFL_DISABLE_SSE_DENORMS_ENV) { _ = fesetenv($0) }
        #endif
        let ins = UnsafeMutablePointer(mutating: input)
        guard let outLeft = Channel(output, 0) else { return }
        let outRight = Channel(output, 1)
        let inLeft = Channel(ins, 0)
        let inRight = Channel(ins, 1) ?? inLeft
        let total = outLeft.frames

        var offset = 0
        while offset < total {
            let frames = min(Block.capacity, total - offset)
            for i in 0..<frames {
                let frame = offset + i
                left[i] = inLeft.map { frame < $0.frames ? $0.data[frame * $0.stride] : 0 } ?? 0
                right[i] = inRight.map { frame < $0.frames ? $0.data[frame * $0.stride] : 0 } ?? 0
            }
            process(left, right, frames: frames)
            for i in 0..<frames {
                let frame = offset + i
                if let outRight {
                    outLeft.data[frame * outLeft.stride] = left[i]
                    outRight.data[frame * outRight.stride] = right[i]
                } else {
                    outLeft.data[frame * outLeft.stride] = (left[i] + right[i]) * 0.5
                }
            }
            offset += frames
        }
    }

    /// Processes planar stereo in place, `frames` ≤ `blockFrames`. Used by `render` and for offline rendering.
    public func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        let p = parameters
        pitch.process(left, right, frames: frames, cents: p.pitchCents.value, keepVoice: p.pitchKeepsVoice.value != 0)
        equalizer.process(left, right, frames: frames, gains: p.equalizerGains)
        bass.process(left, right, frames: frames, gain: p.bassGain.value)
        spatial.process(left, right, frames: frames, enabled: p.spatialEnabled.value != 0)
        reverb.process(left, right, frames: frames, amount: p.reverbAmount.value, preset: p.preset, kind: p.engine)
        limiter.process(left, right, frames: frames)
    }
}
