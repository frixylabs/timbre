import Network
import Observation
import os
import SwiftUI
import TimbreRemoteKit
import WidgetKit

/// Finds Macs running Timbre on the local network, pairs with one, and keeps an
/// encrypted connection to it: the Mac's state comes in, commands go out.
@MainActor
@Observable
final class RemoteClient {
    struct FoundMac: Identifiable, Equatable {
        let id: String
        let name: String
        let endpoint: NWEndpoint
    }

    enum Phase: Equatable {
        /// Looking for Macs (none paired yet, or the paired one isn't around).
        case searching
        /// Pairing with a Mac: `code` once both sides have it.
        case pairing(macName: String, code: String?)
        case connecting
        case connected
    }

    private(set) var phase: Phase = .searching
    private(set) var found: [FoundMac] = []
    private(set) var state: RemoteState?
    private(set) var artwork: UIImage?
    /// The album artwork of what's playing on the Mac, and which track it belongs to.
    private(set) var trackArtwork: UIImage?
    private(set) var trackArtworkID: String?
    private(set) var message: String?
    /// Timbre was closed on the Mac and its helper is starting it.
    private(set) var macStarting = false
    private(set) var pairedMac: (id: String, name: String)? = RemoteClient.loadPairedMac()

    /// Which stage picture `artwork` is.
    private(set) var artworkID: String?

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var link: RemoteLink?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    /// The Mac sends something at least every 5 s while connected; 15 s of silence means
    /// Timbre stopped answering (hung, or the Mac fell asleep), even if TCP looks fine.
    @ObservationIgnored private var lastHeard = Date()
    @ObservationIgnored private var silence: Task<Void, Never>?
    /// Connection attempts in a row that didn't reach the Mac, for backing off.
    @ObservationIgnored private var failures = 0
    private static let localNetworkMessage = "Allow Local Network access for Timbre in Settings to find your Mac."
    /// The paired Mac turned the last reconnect away.
    @ObservationIgnored private var notRecognized = false
    /// Local edits win over the Mac's echo for a moment, so sliders don't jump back mid-drag.
    @ObservationIgnored private var recentEdits: [String: Date] = [:]
    @ObservationIgnored private let log = Logger(subsystem: "app.timbre.remote", category: "Client")

    private static let phoneID: String = {
        if let id = UserDefaults.standard.string(forKey: "phoneID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "phoneID")
        return id
    }()

    // MARK: Finding Macs

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: RemoteService.type, domain: nil), using: RemoteService.discoveryParameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            MainActor.assumeIsolated { self?.update(results) }
        }
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                // Local Network access denied leaves the browser waiting (kDNSServiceErr_PolicyDenied), not failed.
                case .waiting(.dns(-65570)), .failed: self.message = Self.localNetworkMessage
                case .waiting: self.message = "Turn on Wi-Fi on this iPhone to find your Mac."
                case .ready: if self.message == Self.localNetworkMessage || self.message?.hasPrefix("Turn on Wi-Fi") == true { self.message = nil }
                default: break
                }
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    private func update(_ results: Set<NWBrowser.Result>) {
        found = results.compactMap { result in
            guard case .service(let name, _, _, _) = result.endpoint,
                  case .bonjour(let txt) = result.metadata, let id = txt[RemoteService.macIDKey] else { return nil }
            return FoundMac(id: id, name: name, endpoint: result.endpoint)
        }.sorted { $0.name < $1.name }
        // Reconnect to the paired Mac as soon as it appears.
        if link == nil, let paired = pairedMac, let mac = found.first(where: { $0.id == paired.id }) { connect(to: mac) }
    }

    // MARK: Connecting

    /// Pairs with `mac`, or reconnects if it's the paired one.
    func connect(to mac: FoundMac) {
        retry?.cancel()
        link?.close()
        let key = mac.id == pairedMac?.id ? RemoteKeychain.load(account: mac.id) : nil
        let link = RemoteLink(connection: NWConnection(to: mac.endpoint, using: RemoteService.connectionParameters), phoneID: Self.phoneID,
                              phoneName: UIDevice.current.name, key: key)
        link.onEvent = { [weak self, weak link] event in
            guard let self, let link, link === self.link else { return }
            self.handle(event, mac: mac)
        }
        self.link = link
        message = nil
        phase = key == nil ? .pairing(macName: mac.name, code: nil) : .connecting
        link.start()
        // A Mac that accepts the connection but never answers (Timbre hung, asleep mid-handshake).
        watchdog?.cancel()
        watchdog = Task { [weak self, weak link] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled, let link, link === self.link else { return }
            switch self.phase {
            case .connecting, .pairing(_, nil):
                self.message = "\(mac.name) isn’t answering. Check that it’s awake and Timbre is open."
                link.close()
            default: break
            }
        }
    }

    private func handle(_ event: RemoteLink.Event, mac: FoundMac) {
        log.info("link event: \(String(describing: event).prefix(while: { $0 != "(" }), privacy: .public)")
        if case .message = event { lastHeard = Date() }
        switch event {
        case .pairingCode(let code):
            phase = .pairing(macName: mac.name, code: code)
        case .paired(let macID, let macName, let key):
            RemoteKeychain.save(key, account: macID)
            UserDefaults.standard.set([macID, macName], forKey: "pairedMac")
            pairedMac = (macID, macName)
        case .connected:
            macStarting = false
            notRecognized = false
            failures = 0
            message = nil
            watchdog?.cancel()
            phase = .connected
            shareWithWidgets(macName: mac.name)
            watchForSilence(from: mac)
        case .message(.state(let incoming)):
            state = merge(incoming)
        case .message(.artwork(let id, let png)):
            artworkID = id
            artwork = UIImage(data: png)
        case .message(.trackArtwork(let id, let jpeg)):
            trackArtworkID = id
            trackArtwork = UIImage(data: jpeg)
        case .message:
            break
        case .launching:
            macStarting = true
            // If Timbre doesn't come up, stop saying it's starting.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                if self?.phase != .connected { self?.macStarting = false }
            }
        case .refused(let reason):
            // Only ever while pairing: the pairing just doesn't happen.
            message = reason
        case .notRecognized:
            // Sent in the clear, so anyone on the network could send it: say so, but keep the
            // pairing until the person removes it ("Pair with a Different Mac").
            message = "Your Mac doesn’t recognize this iPhone. If you removed it in Timbre, tap Pair with a Different Mac and pair again."
            notRecognized = true
        case .closed:
            link = nil
            watchdog?.cancel()
            if phase == .connecting, !macStarting, !notRecognized {
                failures += 1
                if failures >= 2, message == nil { message = "Can’t reach \(mac.name). Check that it’s awake and Timbre is open." }
            }
            if macStarting {
                // Timbre is starting on the Mac: try again shortly, staying on "connecting".
                phase = .connecting
                scheduleRetry(after: .milliseconds(1500))
            } else if phase == .connected || phase == .connecting {
                phase = .searching
                // Turned away: try again now and then. Otherwise 2 s, then longer while the Mac
                // keeps not answering (up to 30 s).
                scheduleRetry(after: notRecognized ? .seconds(30) : .seconds(min(30, 2 << min(failures, 4))))
            } else if case .pairing = phase {
                phase = .searching
            }
        }
    }

    private func watchForSilence(from mac: FoundMac) {
        lastHeard = Date()
        silence?.cancel()
        silence = Task { [weak self, weak link = self.link] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, let link, link === self.link, self.phase == .connected else { return }
                if Date().timeIntervalSince(self.lastHeard) > 15 {
                    self.log.info("Mac went silent; reconnecting")
                    self.message = "\(mac.name) stopped answering. Reconnecting…"
                    link.close()
                    return
                }
            }
        }
    }

    /// Tries the paired Mac again while it's still on the network.
    private func scheduleRetry(after delay: Duration = .seconds(2)) {
        retry?.cancel()
        retry = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.link == nil, let paired = self.pairedMac,
                  let mac = self.found.first(where: { $0.id == paired.id }) else { return }
            self.connect(to: mac)
        }
    }

    func cancelPairing() {
        link?.close()
        link = nil
        phase = .searching
    }

    /// Unpairs from the Mac (on this iPhone; the Mac can forget it in its ⋯ menu).
    func forget() {
        if let id = pairedMac?.id { RemoteKeychain.delete(account: id) }
        PairedMac.forget()
        reloadWidgets()
        UserDefaults.standard.removeObject(forKey: "pairedMac")
        pairedMac = nil
        notRecognized = false
        message = nil
        link?.close()
        link = nil
        state = nil
        artwork = nil
        artworkID = nil
        trackArtwork = nil
        trackArtworkID = nil
        failures = 0
        phase = .searching
    }

    /// Back in the foreground: reconnect if the connection dropped meanwhile.
    func resume() {
        // Time spent suspended isn't the Mac's silence: give it a fresh 15 s to be heard.
        lastHeard = Date()
        if link == nil, let paired = pairedMac, let mac = found.first(where: { $0.id == paired.id }) { connect(to: mac) }
    }

    /// Lets the Control Center, Lock Screen and Home Screen controls reach the Mac too.
    /// `macName` is the Mac's name on the network, which they connect by.
    private func shareWithWidgets(macName: String) {
        guard let paired = pairedMac, let key = RemoteKeychain.load(account: paired.id) else { return }
        let record = PairedMac(macID: paired.id, macName: macName, key: key, phoneID: Self.phoneID)
        guard record != PairedMac.load() else { return }
        record.save()
        reloadWidgets()
    }

    private func reloadWidgets() {
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
    }

    private static func loadPairedMac() -> (id: String, name: String)? {
        guard let saved = UserDefaults.standard.stringArray(forKey: "pairedMac"), saved.count == 2,
              RemoteKeychain.load(account: saved[0]) != nil else { return nil }
        return (saved[0], saved[1])
    }

    // MARK: Commands

    /// Sends `command` and shows its effect at once.
    func send(_ command: RemoteCommand) {
        guard phase == .connected else { return }
        link?.send(command)
        guard var state else { return }
        let field: String
        switch command {
        case .noiseMode(let id): state.headphones?.noiseMode = id; field = "noise"
        case .volume(let value): state.volume = value; field = "volume"
        case .bass(let value): state.effects.bass = value; field = "bass"
        case .reverb(let value): state.effects.reverb = value; field = "reverb"
        case .reverbPreset(let name): state.effects.reverbPreset = name; field = "reverbPreset"
        case .reverbEngine(let name): state.effects.reverbEngine = name; field = "reverbEngine"
        case .pitch(let value): state.effects.pitch = value; field = "pitch"
        case .pitchKeepsVoice(let on): state.effects.pitchKeepsVoice = on; field = "keepsVoice"
        case .spatialEnabled(let on): state.spatial.enabled = on; field = "spatialEnabled"
        case .spatialPosition(let azimuth, let distance):
            state.spatial.azimuth = azimuth; state.spatial.distance = distance; state.spatial.orbiting = false; field = "position"
        case .spatialWidth(let value): state.spatial.width = value; field = "width"
        case .spatialPreset: field = "preset"
        case .orbiting(let on): state.spatial.orbiting = on; field = "orbiting"
        case .orbitSeconds(let value): state.spatial.orbitSeconds = value; field = "orbitSeconds"
        case .equalizerPreset(let code): state.equalizer.presetCode = code; field = "eqPreset"
        case .equalizerBands(let bands): state.equalizer.bands = bands; field = "eqBands"
        case .playPause: state.nowPlaying?.isPlaying.toggle(); field = "playPause"
        case .nextTrack, .previousTrack: field = "skip"
        case .seek(let seconds): state.nowPlaying?.position = seconds; field = "seek"
        case .startPlayer: field = "startPlayer"
        }
        recentEdits[field] = Date()
        self.state = state
    }

    /// The Mac's state, keeping values the person changed in the last moment.
    private func merge(_ incoming: RemoteState) -> RemoteState {
        guard let current = state else { return incoming }
        var merged = incoming
        let now = Date()
        func recent(_ field: String) -> Bool { recentEdits[field].map { now.timeIntervalSince($0) < 0.6 } ?? false }
        if recent("volume") { merged.volume = current.volume }
        if recent("bass") { merged.effects.bass = current.effects.bass }
        if recent("reverb") { merged.effects.reverb = current.effects.reverb }
        if recent("pitch") { merged.effects.pitch = current.effects.pitch }
        if recent("position") { merged.spatial.azimuth = current.spatial.azimuth; merged.spatial.distance = current.spatial.distance }
        if recent("width") { merged.spatial.width = current.spatial.width }
        if recent("orbitSeconds") { merged.spatial.orbitSeconds = current.spatial.orbitSeconds }
        if recent("eqBands") { merged.equalizer.bands = current.equalizer.bands }
        // The players take a moment to report a seek or a play/pause.
        if recentEdits["seek"].map({ now.timeIntervalSince($0) < 1.5 }) == true, let position = current.nowPlaying?.position {
            merged.nowPlaying?.position = position
        }
        if recent("playPause"), let playing = current.nowPlaying?.isPlaying { merged.nowPlaying?.isPlaying = playing }
        return merged
    }
}
