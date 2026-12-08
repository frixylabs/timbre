import AppKit
import CoreAudio
import Observation
import SonyHeadphonesKit
import TimbreAudio

/// A steady orbit of the sound stage around the listener.
struct Orbit: Equatable {
    var start: Date
    var azimuth: Double
    var seconds: Double

    func azimuth(at date: Date) -> Double {
        (azimuth + date.timeIntervalSince(start) / seconds * 360).truncatingRemainder(dividingBy: 360)
    }
}

/// Runs Timbre's effects on everything the Mac plays, through whatever it plays through.
///
/// A Core Audio process tap captures system audio (muting the original while it
/// is tapped), and a private aggregate device pairs that tap with the current output
/// so one real-time callback can read, process (`EffectsChain`) and play it.
/// Turning every effect off, changing the output (the tap moves with it), or quitting
/// removes the tap, and macOS plays audio normally again. Audio from other
/// devices (a phone) is untouched.
@MainActor
@Observable
final class ReverbEngine {
    enum Status: Equatable {
        case off, waitingForPermission, running, noOutput, denied, failed(String)
    }

    private(set) var status: Status = .off
    var preset: ReverbPreset {
        didSet {
            chain.parameters.preset = preset
            UserDefaults.standard.set(preset.rawValue, forKey: "reverbPreset")
        }
    }
    /// Switching engines crossfades inside the running chain; nothing restarts.
    var engineKind: ReverbEngineKind {
        didSet {
            chain.parameters.engine = engineKind
            UserDefaults.standard.set(engineKind.rawValue, forKey: "reverbEngine")
        }
    }
    /// Pitch shift in semitones; 0 bypasses the pitch stage.
    var pitch: Double {
        didSet {
            chain.parameters.pitchCents.value = Float(pitch * 100)
            UserDefaults.standard.set(pitch, forKey: "pitchSemitones")
            update()
        }
    }
    /// Keeps voices' formants in place while pitch-shifting (the natural-voice engine).
    var pitchKeepsVoice: Bool = UserDefaults.standard.bool(forKey: "pitchKeepsVoice") {
        didSet {
            chain.parameters.pitchKeepsVoice.value = pitchKeepsVoice ? 1 : 0
            UserDefaults.standard.set(pitchKeepsVoice, forKey: "pitchKeepsVoice")
        }
    }
    /// Bass boost in dB, 0…18; 0 bypasses the bass stage.
    var bass: Double {
        didSet {
            chain.parameters.bassGain.value = Float(bass)
            UserDefaults.standard.set(bass, forKey: "bassBoost")
            update()
        }
    }
    /// The equalizer Timbre runs on the Mac for headphones without one of their own
    /// (AirPods), in dB per band; all 0 is off. Set by the headphones controller.
    var macEqualizer: [Int] = Array(repeating: 0, count: EffectsChain.equalizerBands) {
        didSet {
            guard macEqualizer != oldValue else { return }
            for (band, gain) in macEqualizer.prefix(EffectsChain.equalizerBands).enumerated() {
                chain.parameters.equalizerGains[band].value = Float(gain)
            }
            update()
        }
    }
    /// Binaural "out of the head" rendering and where the music sits.
    var spatialEnabled: Bool {
        didSet {
            chain.parameters.spatialEnabled.value = spatialEnabled ? 1 : 0
            UserDefaults.standard.set(spatialEnabled, forKey: "spatialEnabled")
            update()
        }
    }
    var spatialScene: SpatialScene {
        didSet {
            chain.place(scene(at: Date()))
            if orbit == nil { saveScene() }
        }
    }
    /// Set while the stage circles the listener. Views draw it with `scene(at:)`,
    /// so an orbit doesn't redraw the whole interface many times a second.
    private(set) var orbit: Orbit?
    var orbiting: Bool {
        get { orbit != nil }
        set {
            guard newValue != orbiting else { return }
            if newValue {
                orbit = Orbit(start: Date(), azimuth: spatialScene.azimuth, seconds: orbitSeconds)
            } else {
                let stopped = scene(at: Date())
                orbit = nil
                spatialScene = stopped
            }
            updateOrbitTimer()
        }
    }
    /// Whether anything is playing (`PlaybackMonitor`, through `SoundOutput.route`). The
    /// orbit's timer rests while nothing plays; the orbit itself keeps time.
    @ObservationIgnored var audioPlaying = true {
        didSet { if audioPlaying != oldValue { updateOrbitTimer() } }
    }

    private func updateOrbitTimer() {
        let wanted = orbit != nil && audioPlaying
        guard wanted != (orbitTimer != nil) else { return }
        orbitTimer?.invalidate(); orbitTimer = nil
        guard wanted else { return }
        chain.place(scene(at: Date()))
        // Moves only the audio; 60 updates a second keep the motion smooth.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.chain.place(self.scene(at: Date()))
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        orbitTimer = timer
    }
    /// Seconds for one full orbit.
    var orbitSeconds: Double = UserDefaults.standard.object(forKey: "orbitSeconds") as? Double ?? 16 {
        didSet {
            UserDefaults.standard.set(orbitSeconds, forKey: "orbitSeconds")
            // Carry on from where the orbit is now, at the new speed.
            if let orbit {
                let now = Date()
                self.orbit = Orbit(start: now, azimuth: orbit.azimuth(at: now), seconds: orbitSeconds)
            }
        }
    }
    var amount: Double {
        didSet {
            chain.parameters.reverbAmount.value = Float(amount)
            UserDefaults.standard.set(amount, forKey: "reverbAmount")
            update()
        }
    }

    /// Where the stage is at `date`, including an orbit in progress.
    func scene(at date: Date) -> SpatialScene {
        guard let orbit else { return spatialScene }
        var scene = spatialScene
        scene.azimuth = orbit.azimuth(at: date)
        return scene
    }

    @ObservationIgnored private let chain = EffectsChain()
    @ObservationIgnored private var orbitTimer: Timer?
    @ObservationIgnored private var pendingStop: Task<Void, Never>?
    @ObservationIgnored private var tapID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var procID: AudioDeviceIOProcID?
    @ObservationIgnored private var runningDevice: AudioDeviceID?
    @ObservationIgnored private var runningRate: Double = 0
    @ObservationIgnored private var requestingPermission = false
    @ObservationIgnored private var rateListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var rateAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    init() {
        let defaults = UserDefaults.standard
        preset = (defaults.object(forKey: "reverbPreset") as? Int).flatMap(ReverbPreset.init(rawValue:)) ?? .hall
        engineKind = defaults.string(forKey: "reverbEngine").flatMap(ReverbEngineKind.init(rawValue:)) ?? .convolution
        amount = defaults.double(forKey: "reverbAmount")
        pitch = defaults.double(forKey: "pitchSemitones")
        bass = defaults.double(forKey: "bassBoost")
        spatialEnabled = defaults.bool(forKey: "spatialEnabled")
        let saved = defaults.array(forKey: "spatialScene") as? [Double]
        spatialScene = saved.flatMap(Self.savedScene) ?? .studio

        let parameters = chain.parameters
        parameters.preset = preset
        parameters.engine = engineKind
        parameters.reverbAmount.value = Float(amount)
        parameters.pitchCents.value = Float(pitch * 100)
        parameters.pitchKeepsVoice.value = pitchKeepsVoice ? 1 : 0
        parameters.bassGain.value = Float(bass)
        parameters.spatialEnabled.value = spatialEnabled ? 1 : 0
        chain.place(spatialScene)

        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            Task { @MainActor in self?.update() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        update()
    }

    /// Below this the reverb shows as "Off", so it is off: a slider left a hair above zero
    /// mustn't keep the system-audio tap (and macOS's recording indicator) running.
    nonisolated static let reverbOffBelow = 0.01

    /// "Off" or "35%", as the window and the menu bar show the reverb amount.
    nonisolated static func reverbText(_ amount: Double) -> String {
        amount < reverbOffBelow ? "Off" : "\(Int((amount * 100).rounded()))%"
    }

    /// True when any effect is on, i.e. when Timbre needs to process the Mac's audio.
    nonisolated static func needsProcessing(reverb: Double, pitch: Double, bass: Double, spatial: Bool, equalizer: [Int]) -> Bool {
        reverb >= reverbOffBelow || abs(pitch) >= 0.01 || bass >= 0.1 || spatial || equalizer.contains { $0 != 0 }
    }

    /// A spatial scene from saved settings, or nil when it isn't one Timbre could have saved.
    nonisolated static func savedScene(_ values: [Double]) -> SpatialScene? {
        guard values.count == 3, values.allSatisfy(\.isFinite) else { return nil }
        let azimuth = (0..<360).contains(values[0]) ? values[0]
            : (values[0].truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return SpatialScene(azimuth: azimuth, distance: min(SpatialMap.maxDistance, max(SpatialMap.minDistance, values[1])),
                            width: min(170, max(20, values[2])))
    }

    /// Starts, stops, or retargets the tap to match the settings and the current output.
    func update() {
        guard Self.needsProcessing(reverb: amount, pitch: pitch, bass: bass, spatial: spatialEnabled, equalizer: macEqualizer) else {
            status = .off
            stopAfterFades()
            return
        }
        pendingStop?.cancel(); pendingStop = nil
        // Any output: headphones, the Mac's own speakers, or anything else it plays through.
        guard let output = AudioDevices.defaultOutput() else {
            stop(); status = .noOutput; return
        }
        switch AudioCapturePermission.state {
        case .authorized:
            if runningDevice != output.id { start(on: output) } else { status = .running }
        case .denied:
            stop(); status = .denied
        case .unknown:
            status = .waitingForPermission
            guard !requestingPermission else { return }
            requestingPermission = true
            AudioCapturePermission.request { granted in
                Task { @MainActor in
                    self.requestingPermission = false
                    if granted { self.update() } else { self.status = .denied }
                }
            }
        }
    }

    /// The last effect was just switched off: let the chain fade it out, then remove the tap.
    private func stopAfterFades() {
        guard runningDevice != nil else { stop(); return }
        guard pendingStop == nil else { return }
        pendingStop = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            self.pendingStop = nil
            self.stop()
        }
    }

    private func checkSampleRate() {
        guard runningDevice != nil, let rate = AudioDevices.nominalSampleRate(of: aggregateID),
              rate != runningRate else { return }
        runningDevice = nil
        update()
    }

    private func start(on output: AudioDevices.Device) {
        stop()
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: AudioDevices.ownProcessObject().map { [$0] } ?? [])
        description.uuid = UUID()
        description.name = "Timbre Effects"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else {
            status = .failed("macOS didn’t allow the audio tap."); return
        }
        tapID = tap

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Timbre Effects",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                              kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &device) == noErr else {
            stop(); status = .failed("Couldn’t route audio to the headphones."); return
        }
        aggregateID = device
        runningRate = AudioDevices.nominalSampleRate(of: device) ?? 48_000
        chain.prepare(sampleRate: runningRate)

        // No dispatch queue: the block runs directly on Core Audio's real-time I/O thread.
        var proc: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil, Self.ioBlock(chain)) == noErr, let proc else {
            stop(); status = .failed("Couldn’t start the effects."); return
        }
        procID = proc
        guard AudioDeviceStart(device, proc) == noErr else {
            stop(); status = .failed("Couldn’t start the effects."); return
        }
        runningDevice = output.id
        // Bluetooth drops the sample rate when a call or the microphone starts; rebuild to match.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.checkSampleRate() }
        }
        rateListener = listener
        AudioObjectAddPropertyListenerBlock(device, &rateAddress, .main, listener)
        status = .running
    }

    /// Built outside the main actor: Core Audio calls it on its own real-time thread.
    nonisolated private static func ioBlock(_ chain: EffectsChain) -> AudioDeviceIOBlock {
        { _, input, _, output, _ in chain.render(input: input, output: output) }
    }

    private func saveScene() {
        UserDefaults.standard.set([spatialScene.azimuth, spatialScene.distance, spatialScene.width], forKey: "spatialScene")
    }

    func stop() {
        pendingStop?.cancel(); pendingStop = nil
        if let rateListener, aggregateID != kAudioObjectUnknown {
            AudioObjectRemovePropertyListenerBlock(aggregateID, &rateAddress, .main, rateListener)
        }
        rateListener = nil
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
        runningDevice = nil
    }
}

enum AudioDevices {
    struct Device { let id: AudioDeviceID; let name: String; let uid: String }

    static func defaultOutput() -> Device? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr, id != 0,
              let name = string(id, kAudioObjectPropertyName), let uid = string(id, kAudioDevicePropertyDeviceUID) else { return nil }
        return Device(id: id, name: name, uid: uid)
    }

    static func nominalSampleRate(of id: AudioObjectID) -> Double? {
        guard id != kAudioObjectUnknown else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &rate) == noErr && rate > 0 ? rate : nil
    }

    /// This app's Core Audio process object, excluded from the tap so it never hears itself.
    static func ownProcessObject() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }
}

/// "Screen & System Audio Recording" permission. macOS has no public check for
/// the audio-only variant, so this uses TCC directly, as Apple's own tools do.
/// A tap created without permission plays silence while still muting the
/// original, so the tap is only created once access is confirmed.
enum AudioCapturePermission {
    enum State { case authorized, denied, unknown }
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    // Immutable after first use.
    nonisolated(unsafe) private static let service = "kTCCServiceAudioCapture" as CFString
    nonisolated(unsafe) private static let framework = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var state: State {
        guard let framework, let symbol = dlsym(framework, "TCCAccessPreflight") else { return .unknown }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .unknown
        }
    }

    static func request(_ completion: @escaping @Sendable (Bool) -> Void) {
        guard let framework, let symbol = dlsym(framework, "TCCAccessRequest") else { completion(false); return }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { completion($0) }
    }
}
