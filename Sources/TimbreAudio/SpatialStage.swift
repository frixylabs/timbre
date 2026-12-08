import AVFoundation

/// Where the music sits around the listener.
public struct SpatialScene: Equatable, Sendable {
    /// Direction of the sound stage in degrees: 0 front, 90 right, 180 behind, 270 left.
    public var azimuth: Double
    /// Distance of the stage in metres; farther sounds more "out of the head".
    public var distance: Double
    /// Angle between the left and right virtual speakers, in degrees.
    public var width: Double

    public init(azimuth: Double = 0, distance: Double = 1.6, width: Double = 60) {
        self.azimuth = azimuth
        self.distance = distance
        self.width = width
    }

    public static let studio = SpatialScene(azimuth: 0, distance: 1.6, width: 60)
    public static let surround = SpatialScene(azimuth: 0, distance: 1.3, width: 150)
    public static let behind = SpatialScene(azimuth: 180, distance: 1.6, width: 60)
}

/// Binaural rendering: the stereo input becomes two virtual speakers placed around
/// the listener with Apple's high-quality HRTF (AVAudioEnvironmentNode), rendered
/// through an AVAudioEngine in real-time manual rendering mode so it runs inside
/// the chain. Crossfades in and out; skipped entirely while off.
final class SpatialStage: @unchecked Sendable {
    private var engine: AVAudioEngine?
    private var speakers: [AVAudioSourceNode] = []
    private var renderBlock: AVAudioEngineManualRenderingBlock?
    private var scene = SpatialScene.studio
    private var room = true
    /// Bass stays out of the 3D rendering: it carries almost no direction, and the
    /// HRTF would only smear and thin it. It is split off below this frequency,
    /// kept centred and punchy, and only scaled for distance.
    private static let bassSplit: Float = 120
    private var bassFilter = Biquad()
    private var bassState = (BiquadState(), BiquadState())
    /// The level the renderer gives a source at this distance (its inverse rolloff).
    private let bassLevel = AtomicFloat(1)
    private let bass = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                        UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))
    private let crossfade = Crossfader(curve: .linear)

    // The block being rendered, read by the source nodes during rendering.
    private var inputLeft: UnsafeMutablePointer<Float>?
    private var inputRight: UnsafeMutablePointer<Float>?
    private var inputFrames = 0

    private let output = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                          UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))
    private let outList = StereoBufferList()

    /// Recent input, run through the renderer (and discarded) when it switches on, so
    /// its output is already flowing when the crossfade begins instead of starting with a jump.
    private static let warmUpFrames = 2048
    private static let historyCapacity = 4096
    private let history = (UnsafeMutablePointer<Float>.allocate(capacity: historyCapacity),
                           UnsafeMutablePointer<Float>.allocate(capacity: historyCapacity))
    private let warmUp = (UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity),
                          UnsafeMutablePointer<Float>.allocate(capacity: Block.capacity))
    private var historyWrite = 0

    init() {
        for buffer in [output.0, output.1, warmUp.0, warmUp.1, bass.0, bass.1] { buffer.initialize(repeating: 0, count: Block.capacity) }
        history.0.initialize(repeating: 0, count: Self.historyCapacity)
        history.1.initialize(repeating: 0, count: Self.historyCapacity)
    }

    deinit {
        engine?.stop()
        for buffer in [output.0, output.1, warmUp.0, warmUp.1, history.0, history.1, bass.0, bass.1] { buffer.deallocate() }
        outList.free()
    }

    func prepare(sampleRate: Double) {
        engine?.stop()
        engine = nil; speakers = []; renderBlock = nil
        crossfade.prepare(seconds: 0.06, sampleRate: sampleRate)
        bassFilter = .lowPass(frequency: Self.bassSplit, q: 0.707, sampleRate: Float(sampleRate))
        bassState = (BiquadState(), BiquadState())
        guard let stereo = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let mono = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        let engine = AVAudioEngine()
        do {
            try engine.enableManualRenderingMode(.realtime, format: stereo, maximumFrameCount: AVAudioFrameCount(Block.capacity))
        } catch { return }
        let environment = AVAudioEnvironmentNode()
        engine.attach(environment)
        environment.renderingAlgorithm = .HRTFHQ
        // Distance cues: a gentle level drop plus a hall that grows with distance
        // (each source's reverb blend, set in `place`), so far sounds far, not just quiet.
        environment.reverbParameters.enable = true
        environment.reverbParameters.loadFactoryReverbPreset(.largeHall)
        environment.reverbParameters.level = -4
        environment.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        environment.distanceAttenuationParameters.referenceDistance = 1
        environment.distanceAttenuationParameters.maximumDistance = 12
        environment.distanceAttenuationParameters.rolloffFactor = 0.18
        environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        environment.outputVolume = 1

        for channel in 0..<2 {
            let node = AVAudioSourceNode(format: mono, renderBlock: Self.sourceBlock(self, channel: channel))
            engine.attach(node)
            engine.connect(node, to: environment, format: mono)
            node.renderingAlgorithm = .HRTFHQ
            node.sourceMode = .pointSource
            speakers.append(node)
        }
        engine.connect(environment, to: engine.mainMixerNode, format: stereo)
        do { try engine.start() } catch { return }
        self.engine = engine
        renderBlock = engine.manualRenderingBlock
        place(scene)
    }

    /// Turns the renderer's own room (its distance reverb) on or off. Main thread.
    func setRoom(_ enabled: Bool) {
        guard enabled != room else { return }
        room = enabled
        place(scene)
    }

    /// Moves the virtual speakers. Safe to call from the main thread while rendering.
    func place(_ scene: SpatialScene) {
        self.scene = scene
        bassLevel.value = Float(1 / (1 + 0.18 * (max(1, scene.distance) - 1)))
        guard speakers.count == 2 else { return }
        let half = scene.width / 2
        var angles = [scene.azimuth - half, scene.azimuth + half]
        // Keep the left channel on the listener's left, even with the stage behind.
        if sin(angles[0] * .pi / 180) > sin(angles[1] * .pi / 180) { angles.swapAt(0, 1) }
        for (node, degrees) in zip(speakers, angles) {
            let radians = degrees * .pi / 180
            // Listener faces −Z with +X to the right.
            node.position = AVAudio3DPoint(x: Float(scene.distance * sin(radians)), y: 0,
                                           z: Float(-scene.distance * cos(radians)))
            // Farther away: more of the room, and a slightly duller direct sound (air absorption).
            let far = Float(max(0, min(1, (scene.distance - 1) / 7)))
            node.reverbBlend = room ? 0.08 + 0.5 * far : 0
            node.obstruction = -3 * far
        }
    }

    func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int, enabled: Bool) {
        let on = enabled && renderBlock != nil
        defer { remember(left, right, frames: frames) }
        if crossfade.isIdle(on: on) { return }
        if crossfade.isStarting(on: on) { warmUpRenderer() }
        crossfade.run(on: on, left, right, frames: frames) { l, r, n in render(l, r, frames: n) }
    }

    /// Keeps the input that just went past, before this stage changes it.
    private func remember(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        let mask = Self.historyCapacity - 1
        for i in 0..<frames {
            history.0[(historyWrite + i) & mask] = left[i]
            history.1[(historyWrite + i) & mask] = right[i]
        }
        historyWrite += frames
    }

    private func warmUpRenderer() {
        let mask = Self.historyCapacity - 1
        let start = historyWrite - Self.warmUpFrames
        var position = start
        while position < historyWrite {
            let count = min(Block.capacity, historyWrite - position)
            for i in 0..<count {
                // Ease the warm-up audio in, so the renderer's room doesn't hear a sudden start.
                let ease = min(1, Float(position + i - start) / Float(Self.warmUpFrames / 2))
                warmUp.0[i] = history.0[(position + i) & mask] * ease
                warmUp.1[i] = history.1[(position + i) & mask] * ease
            }
            render(warmUp.0, warmUp.1, frames: count)
            position += count
        }
    }

    private func render(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>, frames: Int) {
        guard let renderBlock else { return }
        // Split: the bass is kept aside, everything above it goes to the renderer.
        for i in 0..<frames {
            bass.0[i] = bassFilter.run(left[i], &bassState.0)
            bass.1[i] = bassFilter.run(right[i], &bassState.1)
            left[i] -= bass.0[i]
            right[i] -= bass.1[i]
        }
        defer {
            let level = bassLevel.value
            for i in 0..<frames {
                left[i] += bass.0[i] * level
                right[i] += bass.1[i] * level
            }
        }
        inputLeft = left; inputRight = right; inputFrames = frames
        defer { inputLeft = nil; inputRight = nil }
        outList.point(at: output.0, output.1, frames: frames)
        var status = noErr
        guard renderBlock(AVAudioFrameCount(frames), outList.list, &status) == .success else { return }
        left.update(from: output.0, count: frames)
        right.update(from: output.1, count: frames)
    }

    /// Built outside any actor: the engine calls it on the audio thread.
    private static func sourceBlock(_ stage: SpatialStage, channel: Int) -> AVAudioSourceNodeRenderBlock {
        { [unowned stage] isSilence, _, frameCount, audioBufferList in
            guard let out = Channel(audioBufferList, 0)?.data else { return noErr }
            let frames = min(Int(frameCount), stage.inputFrames)
            if let source = channel == 0 ? stage.inputLeft : stage.inputRight {
                out.update(from: source, count: frames)
                for i in frames..<Int(frameCount) { out[i] = 0 }
            } else {
                isSilence.pointee = true
                for i in 0..<Int(frameCount) { out[i] = 0 }
            }
            return noErr
        }
    }
}
