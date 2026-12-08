import Foundation

public enum ReverbPreset: Int, CaseIterable, Identifiable, Sendable {
    case room, hall
    public var id: Int { rawValue }
    public var label: String {
        switch self {
        case .room: "Room"
        case .hall: "Hall"
        }
    }
}

/// The two interchangeable reverb engines.
public enum ReverbEngineKind: String, CaseIterable, Identifiable, Sendable {
    case convolution, algorithmic
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .convolution: "Convolution"
        case .algorithmic: "Classic"
        }
    }
    var index: Int { self == .convolution ? 0 : 1 }
    init(index: Int) { self = index == 1 ? .algorithmic : .convolution }
}

/// A reverb engine. It only produces the reverb; the stage mixes it with the dry sound.
protocol ReverbCore: AnyObject {
    /// How far the dry sound is lowered at full amount, and the reverb's level.
    var dryDuck: Float { get }
    var wetLevel: Float { get }
    func prepare(sampleRate: Double)
    /// Clears every tail, before the core is used again after a pause.
    func reset()
    /// Writes the reverb of the stereo input to `wetLeft`/`wetRight`.
    func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, wetLeft: UnsafeMutablePointer<Float>,
                 wetRight: UnsafeMutablePointer<Float>, frames: Int, preset: ReverbPreset)
}

/// Mixes the selected reverb engine into the sound. The amount glides; switching
/// engines crossfades between them; at zero the engines stop running.
final class ReverbStage {
    // Held directly (not as `[any ReverbCore]`): the compiled binary showed that path
    // retaining, releasing and type-checking the engine on every block.
    private let convolution = ConvolutionReverb()
    private let algorithmic = AlgorithmicReverb()

    private func reset(_ index: Int) { index == 0 ? convolution.reset() : algorithmic.reset() }
    private func dryDuck(_ index: Int) -> Float { index == 0 ? convolution.dryDuck : algorithmic.dryDuck }
    private func wetLevel(_ index: Int) -> Float { index == 0 ? convolution.wetLevel : algorithmic.wetLevel }
    private func run(_ index: Int, _ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>,
                     into out: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>), frames: Int, preset: ReverbPreset) {
        if index == 0 {
            convolution.process(left: left, right: right, wetLeft: out.0, wetRight: out.1, frames: frames, preset: preset)
        } else {
            algorithmic.process(left: left, right: right, wetLeft: out.0, wetRight: out.1, frames: frames, preset: preset)
        }
    }
    private var activeKind = 0
    private var previousKind: Int?
    private var kindFade = Fade()
    private var running = false
    private var mix: Float = 0
    private var smoothing: Float = 0
    private var sampleRate: Float = 48_000

    private let wet = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                       UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))
    private let fadingWet = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                             UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))

    init() {
        for buffer in [wet.0, wet.1, fadingWet.0, fadingWet.1] { buffer.initialize(repeating: 0, count: Block.capacity) }
    }

    deinit {
        for buffer in [wet.0, wet.1, fadingWet.0, fadingWet.1] { buffer.deallocate() }
    }

    func prepare(sampleRate: Double) {
        convolution.prepare(sampleRate: sampleRate)
        algorithmic.prepare(sampleRate: sampleRate)
        self.sampleRate = Float(sampleRate)
        smoothing = Float(1 - exp(-1 / (0.04 * sampleRate)))
        running = false; mix = 0; previousKind = nil
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int,
                 amount: Float, preset: ReverbPreset, kind: ReverbEngineKind) {
        let target = max(0, min(1, amount))
        if !running {
            guard target > 0.0005 else { activeKind = kind.index; return }
            activeKind = kind.index
            previousKind = nil
            reset(activeKind)
            mix = 0
            running = true
        } else if target <= 0.0005 && mix < 0.0001 {
            running = false
            return
        }
        if kind.index != activeKind {
            // The incoming engine starts from silence; the outgoing one fades over the switch.
            previousKind = activeKind
            activeKind = kind.index
            reset(activeKind)
            kindFade.configure(seconds: 0.15, sampleRate: sampleRate)
        }

        run(activeKind, left, right, into: wet, frames: frames, preset: preset)
        let outgoing = previousKind
        if let outgoing { run(outgoing, left, right, into: fadingWet, frames: frames, preset: preset) }

        let incomingDuck = dryDuck(activeKind), incomingLevel = wetLevel(activeKind)
        let outgoingDuck = outgoing.map(dryDuck) ?? 0, outgoingLevel = outgoing.map(wetLevel) ?? 0
        for i in 0..<frames {
            mix += (target - mix) * smoothing
            var duck = incomingDuck, level = incomingLevel
            var wl = wet.0[i], wr = wet.1[i]
            if outgoing != nil {
                let g = kindFade.advance(on: true)
                let incoming = sinf(g * .pi / 2), fading = cosf(g * .pi / 2)
                wl = wl * incoming * level + fadingWet.0[i] * fading * outgoingLevel
                wr = wr * incoming * level + fadingWet.1[i] * fading * outgoingLevel
                duck = outgoingDuck + (duck - outgoingDuck) * g
                level = 1
            }
            left[i] = left[i] * (1 - duck * mix) + wl * level * mix
            right[i] = right[i] * (1 - duck * mix) + wr * level * mix
        }
        if outgoing != nil, kindFade.level >= 1 { previousKind = nil }
    }
}
