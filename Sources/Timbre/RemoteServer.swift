import AppKit
import Network
import Observation
import os
import ServiceManagement
import SonyHeadphonesKit
import TimbreAudio
import TimbreRemoteKit

/// iPhone Remote: lets a paired iPhone show and change everything in Timbre.
///
/// Off until switched on in the ⋯ menu. While on, the Mac advertises itself on the
/// local network (Bonjour). A new iPhone pairs by numeric comparison: both screens
/// show the same six-digit code and the person allows it here. After that the iPhone
/// reconnects with its key, and every message is encrypted (see `TimbreRemoteKit`).
@MainActor
@Observable
final class RemoteServer {
    struct PairedPhone: Identifiable, Equatable { let id: String; let name: String }

    var enabled: Bool = UserDefaults.standard.bool(forKey: "iPhoneRemoteEnabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "iPhoneRemoteEnabled")
            enabled ? start() : stop()
            Self.keepReachable(enabled)
        }
    }
    private(set) var pairedPhones: [PairedPhone] = []
    private(set) var connectedPhones = 0
    /// Set when macOS wouldn't let Timbre listen on the network.
    private(set) var problem: String?

    @ObservationIgnored private let headphones: HeadphonesController
    @ObservationIgnored private let playback: PlaybackMonitor
    @ObservationIgnored private let reverb: ReverbEngine
    @ObservationIgnored private let macEqualizer: MacEqualizer
    @ObservationIgnored private let nowPlaying: NowPlaying
    @ObservationIgnored private var sentTrackArtwork: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var sessions: [ObjectIdentifier: RemoteHostSession] = [:]
    @ObservationIgnored private var sentArtwork: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private var pendingSend: Task<Void, Never>?
    /// What each iPhone was last sent, so every one of them gets every change.
    @ObservationIgnored private var lastState: [ObjectIdentifier: RemoteState] = [:]
    /// When each iPhone last heard from the Mac (`heartbeat`).
    @ObservationIgnored private var lastSent: [ObjectIdentifier: Date] = [:]
    @ObservationIgnored private var heartbeat: Task<Void, Never>?
    @ObservationIgnored private var pairingInProgress = false
    /// After a pairing request is turned down, others are turned down unasked for a while,
    /// so someone on the network can't keep putting the question on screen.
    @ObservationIgnored private var pairingQuietUntil = Date.distantPast
    /// Connection events only: never keys, codes or contents.
    @ObservationIgnored private let log = Logger(subsystem: "app.timbre.mac", category: "Remote")

    private static let macID: String = {
        if let id = UserDefaults.standard.string(forKey: "remoteMacID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "remoteMacID")
        return id
    }()
    private static var macName: String { Host.current().localizedName ?? "Mac" }

    init(headphones: HeadphonesController, playback: PlaybackMonitor, reverb: ReverbEngine, macEqualizer: MacEqualizer,
         nowPlaying: NowPlaying) {
        self.nowPlaying = nowPlaying
        self.headphones = headphones
        self.playback = playback
        self.reverb = reverb
        self.macEqualizer = macEqualizer
        loadPhones()
        if enabled { start() }
        Self.keepReachable(enabled)
        observe()
    }

    /// The helper that keeps iPhone Remote reachable after Timbre is quit: it starts
    /// Timbre (in the background) when a paired iPhone reaches for the Mac.
    private static let helper = SMAppService.agent(plistName: "app.timbre.mac.remote-helper.plist")

    private static func keepReachable(_ on: Bool) {
        if on {
            if helper.status != .enabled { try? helper.register() }
        } else if helper.status == .enabled || helper.status == .requiresApproval {
            try? helper.unregister()
        }
    }

    func forget(_ phone: PairedPhone) {
        RemoteKeychain.delete(account: phone.id)
        var names = UserDefaults.standard.dictionary(forKey: "remotePhones") as? [String: String] ?? [:]
        names[phone.id] = nil
        UserDefaults.standard.set(names, forKey: "remotePhones")
        for session in sessions.values where session.phoneID == phone.id { session.close() }
        loadPhones()
    }

    // MARK: Listening

    private func start() {
        guard listener == nil else { return }
        do {
            let listener = try NWListener(using: RemoteService.discoveryParameters)
            listener.service = NWListener.Service(name: Self.macName, type: RemoteService.type,
                                                  txtRecord: NWTXTRecord([RemoteService.macIDKey: Self.macID]))
            listener.stateUpdateHandler = { [weak self] state in
                MainActor.assumeIsolated {
                    if case .failed = state { self?.problem = "iPhone Remote couldn’t start. Check Local Network access for Timbre." }
                    if case .ready = state { self?.problem = nil }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            problem = "iPhone Remote couldn’t start."
        }
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        for session in sessions.values { session.close() }
        sessions = [:]
        connectedPhones = 0
    }

    private func accept(_ connection: NWConnection) {
        // At most 8 connections, and only half of them still unproven (each of those is dropped
        // after 10 s), so strangers on the network can't take every slot from the paired iPhone.
        guard enabled, sessions.count < 8, sessions.values.filter({ !$0.isAuthenticated }).count < 4 else {
            connection.cancel()
            return
        }
        let log = self.log
        let session = RemoteHostSession(connection: connection, macID: Self.macID, macName: Self.macName) {
            let start = Date()
            let key = RemoteKeychain.load(account: $0)
            log.info("key lookup \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            return key
        }
        let key = ObjectIdentifier(session)
        log.info("iPhone connected")
        session.onEvent = { [weak self, weak session] event in
            guard let self, let session else { return }
            self.log.info("session event: \(String(describing: event).prefix(while: { $0 != "(" }), privacy: .public)")
            switch event {
            case .pairingRequest(let phoneName, let code, let decide):
                // Asked outside the network callback that delivered the request.
                DispatchQueue.main.async { self.askToPair(phoneName: phoneName, code: code, decide: decide) }
            case .paired(let phoneID, let phoneName, let pairingKey):
                RemoteKeychain.save(pairingKey, account: phoneID)
                var names = UserDefaults.standard.dictionary(forKey: "remotePhones") as? [String: String] ?? [:]
                names[phoneID] = phoneName
                UserDefaults.standard.set(names, forKey: "remotePhones")
                self.loadPhones()
            case .authenticated:
                self.connectedPhones = self.sessions.values.filter(\.isAuthenticated).count
                self.sendState(to: session, force: true)
            case .message(.command(let command)):
                self.apply(command)
            case .message:
                break
            case .closed:
                self.sessions[key] = nil
                self.sentArtwork[key] = nil
                self.sentTrackArtwork[key] = nil
                self.lastState[key] = nil
                self.lastSent[key] = nil
                self.connectedPhones = self.sessions.values.filter(\.isAuthenticated).count
            }
        }
        sessions[key] = session
        session.start()
        startHeartbeat()
    }

    /// Every connected iPhone hears from the Mac at least every 5 s, even when nothing
    /// changes, so it can tell a Timbre that stopped answering from a quiet one.
    private func startHeartbeat() {
        guard heartbeat == nil else { return }
        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                guard !self.sessions.isEmpty else { self.heartbeat = nil; return }
                let now = Date()
                for (key, session) in self.sessions where now.timeIntervalSince(self.lastSent[key] ?? .distantPast) >= 4.5 {
                    self.sendState(to: session, force: true)
                }
            }
        }
    }

    /// Asks the person on the Mac, showing the code the iPhone shows too.
    private func askToPair(phoneName: String, code: String, decide: @escaping (Bool) -> Void) {
        guard !pairingInProgress, Date() >= pairingQuietUntil else { decide(false); return }
        pairingInProgress = true
        let alert = NSAlert()
        alert.messageText = "Allow “\(phoneName)” to control Timbre?"
        alert.informativeText = "Only allow this if you're pairing your iPhone right now and it shows the same code:\n\n\(code)"
        let allow = alert.addButton(withTitle: "Allow")
        let decline = alert.addButton(withTitle: "Don’t Allow")
        // Return declines: allowing takes a deliberate click, so typing elsewhere can't pair a phone.
        allow.keyEquivalent = ""
        decline.keyEquivalent = "\r"
        NSApp.activate()
        // Declined automatically if nobody answers within a minute.
        let timeout = Task { @MainActor in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            NSApp.abortModal()
        }
        let response = alert.runModal()
        timeout.cancel()
        pairingInProgress = false
        let allowed = response == .alertFirstButtonReturn
        if !allowed { pairingQuietUntil = Date().addingTimeInterval(30) }
        decide(allowed)
    }

    private func loadPhones() {
        var names = UserDefaults.standard.dictionary(forKey: "remotePhones") as? [String: String] ?? [:]
        // A phone whose key is gone (paired by a build signed differently) can't connect: drop it
        // from the list so it's paired again rather than shown as paired.
        let reachable = names.filter { RemoteKeychain.load(account: $0.key) != nil }
        if reachable.count != names.count {
            names = reachable
            UserDefaults.standard.set(names, forKey: "remotePhones")
        }
        pairedPhones = names.map { PairedPhone(id: $0.key, name: $0.value) }.sorted { $0.name < $1.name }
    }

    // MARK: State

    private func observe() {
        withObservationTracking {
            _ = makeState()
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observe()
                self.scheduleSend()
            }
        }
    }

    /// Coalesces bursts of changes (a slider drag) into one update every 50 ms.
    private func scheduleSend() {
        guard !sessions.isEmpty, pendingSend == nil else { return }
        pendingSend = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            self.pendingSend = nil
            for session in self.sessions.values { self.sendState(to: session, force: false) }
        }
    }

    private func sendState(to session: RemoteHostSession, force: Bool) {
        guard session.isAuthenticated else { return }
        let state = makeState()
        let key = ObjectIdentifier(session)
        if sentArtwork[key] != state.artworkID, let png = artworkPNG(id: state.artworkID) {
            session.send(.artwork(id: state.artworkID, png: png))
            sentArtwork[key] = state.artworkID
        }
        if let id = state.nowPlaying?.artworkID, sentTrackArtwork[key] != id, let jpeg = trackArtworkJPEG() {
            session.send(.trackArtwork(id: id, jpeg: jpeg))
            sentTrackArtwork[key] = id
        }
        if force || state != lastState[key] {
            session.send(.state(state))
            lastSent[key] = Date()
        }
        lastState[key] = state
    }

    private var equalizerSource: any EqualizerSource {
        SoundOutput.usesMacEqualizer(playback) ? macEqualizer : headphones
    }

    private var usesMacVolume: Bool { SoundOutput.isMac(playback) || headphones.usesMacVolume }

    private func makeState() -> RemoteState {
        let onMac = SoundOutput.isMac(playback)
        let output: RemoteState.Output = switch playback.outputKind {
        case .other: .init(kind: .mac, name: playback.outputName ?? "Mac speakers")
        case .sony: .init(kind: .sony, name: headphones.productName)
        case .airPods: .init(kind: .airPods, name: headphones.brand == .apple ? headphones.productName : playback.outputName ?? "AirPods")
        }
        var phones: RemoteState.Headphones?
        if !onMac || headphones.isConnected {
            let modes = headphones.showsNoiseControl && !onMac ? headphones.listedNoiseModes : []
            phones = .init(name: headphones.deviceName ?? headphones.productName, connected: headphones.isConnected,
                           status: headphones.statusText, batteryLevel: headphones.isConnected ? headphones.battery?.level : nil,
                           batteryCharging: headphones.battery?.isCharging ?? false,
                           noiseModes: modes.map { .init(id: Self.id(of: $0), title: headphones.title(for: $0), symbol: $0.symbol) },
                           noiseMode: headphones.noiseMode.map(Self.id))
        }
        let volume: Double? = usesMacVolume
            ? (SystemVolume.shared.available ? SystemVolume.shared.level : nil)
            : (headphones.isConnected ? headphones.volume.map { Double($0) / 30 } : nil)
        let source = equalizerSource
        let layout = source.equalizerLayout
        let scene = reverb.scene(at: Date())
        return RemoteState(
            macName: Self.macName, output: output, headphones: phones, volume: volume,
            effects: .init(bass: reverb.bass, reverb: reverb.amount, reverbPreset: reverb.preset == .room ? "room" : "hall",
                           reverbEngine: reverb.engineKind.rawValue, pitch: reverb.pitch, pitchKeepsVoice: reverb.pitchKeepsVoice),
            spatial: .init(enabled: reverb.spatialEnabled, azimuth: scene.azimuth, distance: scene.distance, width: scene.width,
                           orbiting: reverb.orbiting, orbitSeconds: reverb.orbitSeconds),
            equalizer: .init(bandLabels: layout.bandLabels, minGain: layout.gainRange.lowerBound, maxGain: layout.gainRange.upperBound,
                             presets: layout.presets.map { .init(code: Int($0.rawValue), name: $0.label) },
                             presetCode: source.equalizer.map { Int($0.presetCode) }, bands: source.equalizer?.bands ?? [],
                             ready: source.equalizerReady, status: source.equalizerStatus),
            isPlaying: playback.isPlaying, note: reverb.shortNote,
            artworkID: StageArtwork.current(for: headphones, playback: playback)?.id ?? "sony",
            nowPlaying: nowPlayingState, players: NowPlaying.startablePlayers.map(\.rawValue))
    }

    private var nowPlayingState: RemoteState.NowPlaying? {
        guard let track = nowPlaying.track, let player = nowPlaying.player else { return nil }
        // Only once the artwork is in, so the iPhone is sent it as soon as it exists.
        let artworkID = nowPlaying.artwork == nil ? nil : "\(player.rawValue)|\(track.title)|\(track.album)"
        return .init(title: track.title, artist: track.artist, album: track.album, duration: track.duration,
                     position: nowPlaying.position, isPlaying: nowPlaying.isPlaying, app: nowPlaying.sourceName ?? player.appName, artworkID: artworkID)
    }

    /// The album artwork, small enough to send in a moment.
    private func trackArtworkJPEG() -> Data? {
        guard let image = nowPlaying.artwork, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let side = min(400, max(cg.width, cg.height))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    /// The stage picture, at a size that looks sharp on an iPhone.
    private func artworkPNG(id: String) -> Data? {
        // Apple's AirPods pictures stay on this Mac; the iPhone draws AirPods with SF Symbols.
        guard !id.hasPrefix("airpods"), let image = StageArtwork.named(id)?.image else { return nil }
        let scale = min(1, 900 / max(image.size.width, image.size.height))
        let size = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Commands

    private static func id(of mode: NoiseControlMode) -> String {
        switch mode {
        case .noiseCancelling: "noiseCancelling"
        case .ambient: "ambient"
        case .adaptive: "adaptive"
        case .off: "off"
        }
    }

    private func apply(_ command: RemoteCommand) {
        func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : range.lowerBound
        }
        switch command {
        case .noiseMode(let id):
            if let mode = headphones.listedNoiseModes.first(where: { Self.id(of: $0) == id }) { headphones.setNoiseMode(mode) }
        case .volume(let value):
            if usesMacVolume { SystemVolume.shared.set(clamp(value, 0...1)) } else { headphones.setVolume(Int((clamp(value, 0...1) * 30).rounded())) }
        case .bass(let value): reverb.bass = clamp(value, 0...18).rounded()
        case .reverb(let value): reverb.amount = clamp(value, 0...1)
        case .reverbPreset(let name): reverb.preset = name == "room" ? .room : .hall
        case .reverbEngine(let name): if let kind = ReverbEngineKind(rawValue: name) { reverb.engineKind = kind }
        case .pitch(let value): reverb.pitch = (clamp(value, -6...6) * 2).rounded() / 2
        case .pitchKeepsVoice(let on): reverb.pitchKeepsVoice = on
        case .spatialEnabled(let on): reverb.spatialEnabled = on
        case .spatialPosition(let azimuth, let distance):
            reverb.orbiting = false
            reverb.spatialScene.azimuth = clamp(azimuth, 0...360).truncatingRemainder(dividingBy: 360)
            reverb.spatialScene.distance = clamp(distance, SpatialMap.minDistance...SpatialMap.maxDistance)
            if !reverb.spatialEnabled { reverb.spatialEnabled = true }
        case .spatialWidth(let value): reverb.spatialScene.width = clamp(value, 20...170)
        case .spatialPreset(let name):
            let scenes: [String: SpatialScene] = ["studio": .studio, "surround": .surround, "behind": .behind]
            guard let scene = scenes[name] else { return }
            reverb.orbiting = false
            reverb.spatialScene = scene
            reverb.spatialEnabled = true
        case .orbiting(let on):
            reverb.orbiting = on
            if on { reverb.spatialEnabled = true }
        case .orbitSeconds(let value): reverb.orbitSeconds = clamp(value, 4...40).rounded()
        case .equalizerPreset(let code):
            if let preset = EqualizerPreset(rawValue: UInt8(clamping: code)) { equalizerSource.setEqualizerPreset(preset) }
        case .startPlayer(let id): if let player = RemotePlayer(rawValue: id) { nowPlaying.start(player) }
        case .playPause: nowPlaying.playPause()
        case .nextTrack: nowPlaying.next()
        case .previousTrack: nowPlaying.previous()
        case .seek(let seconds):
            if let duration = nowPlaying.track?.duration { nowPlaying.seek(to: clamp(seconds, 0...duration)) }
        case .equalizerBands(let bands):
            let range = equalizerSource.equalizerLayout.gainRange
            guard bands.count == equalizerSource.equalizerLayout.bandCount else { return }
            equalizerSource.setEqualizerBands(bands.map { min(range.upperBound, max(range.lowerBound, $0)) })
        }
    }
}
