// Test harness: a fake "Mac running Timbre" for the iPhone remote and its widgets, built on
// TimbreRemoteKit. It advertises _timbre._tcp, pairs (allowing, declining or ignoring on its own),
// sends a RemoteState you choose and logs every command it receives, so UI tests can check that a
// control really reached "the Mac" without touching a real one.
//
//   swift build --package-path Tools/FakeMac --scratch-path <scratch>/fakemac
//   <scratch>/fakemac/debug/FakeMac --dir <control dir> [--name "QA Fake Mac"] [--id qa-fake-mac-0001]
//       [--mode mac|helper|blackhole] [--pair allow|deny|ignore] [--launch-after 4] [--res Sources/Timbre/Resources]
//
// <control dir>/scenario: space-separated tokens, re-read when it changes:
//   mac sony xm6 xm5 sony-connecting airpods airpods-max airpods4 playing eq-notready novolume note
//   spatial orbit pitch np-music np-paused np-long np-rtl np-live np-hours np-noart long-names noart
// <control dir>/cmd: one command, deleted once read:
//   pair-allow pair-deny pair-ignore  mode-mac mode-helper mode-blackhole  mute unmute
//   drop (close every connection)  forget (forget every iPhone)  stop-listening listen  quit
// Log: stdout (redirect it to <control dir>/log.txt for the UI tests). It never prints codes or keys;
// test-only pairing keys live in <control dir>/keys.json, never in the Keychain.
import CoreGraphics
import Foundation
import ImageIO
import Network
import TimbreRemoteKit
import UniformTypeIdentifiers

setvbuf(stdout, nil, _IOLBF, 0)

func arg(_ key: String, _ fallback: String) -> String {
    let a = CommandLine.arguments
    if let i = a.firstIndex(of: "--" + key), i + 1 < a.count { return a[i + 1] }
    return fallback
}

let dir = URL(fileURLWithPath: arg("dir", FileManager.default.currentDirectoryPath))
let macName = arg("name", "QA Fake Mac")
let macID = arg("id", "qa-fake-mac-0001")
let startMode = arg("mode", "mac") // mac | helper | blackhole
nonisolated(unsafe) var pairDecision = arg("pair", "allow") // allow | deny | ignore
let launchAfter = Double(arg("launch-after", "4")) ?? 4
let resources = arg("res", "")

let stamp: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f }()
func log(_ s: String) { print("[\(stamp.string(from: Date()))] \(s)") }

// MARK: Scenarios

func macEQ(ready: Bool = true) -> RemoteState.Equalizer {
    .init(bandLabels: ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"], minGain: -10, maxGain: 10,
          presets: [.init(code: 0, name: "Off"), .init(code: 0x16, name: "Bass Boost"), .init(code: 0x14, name: "Vocal"),
                    .init(code: 0x10, name: "Bright"), .init(code: 0x12, name: "Mellow"), .init(code: 0xa0, name: "Custom")],
          presetCode: 0, bands: Array(repeating: 0, count: 10), ready: ready, status: ready ? "Timbre’s equalizer" : "Connecting…")
}

func xm6EQ() -> RemoteState.Equalizer {
    .init(bandLabels: (1...10).map(String.init), minGain: -6, maxGain: 6,
          presets: [.init(code: 0, name: "Off"), .init(code: 0x30, name: "Heavy"), .init(code: 0x31, name: "Clear"),
                    .init(code: 0x32, name: "Hard"), .init(code: 0x33, name: "Soft"), .init(code: 0xa0, name: "Custom")],
          presetCode: 0x31, bands: [2, 1, 0, 0, -1, 0, 1, 2, 3, 3], ready: true, status: "Clear")
}

func xm5EQ() -> RemoteState.Equalizer {
    let names: [(Int, String)] = [(0, "Off"), (0x10, "Bright"), (0x11, "Excited"), (0x12, "Mellow"), (0x13, "Relaxed"),
                                  (0x14, "Vocal"), (0x15, "Treble Boost"), (0x16, "Bass Boost"), (0x17, "Speech"),
                                  (0xa0, "Custom"), (0xa1, "Custom 1"), (0xa2, "Custom 2")]
    return .init(bandLabels: ["Bass", "400", "1k", "2.5k", "6.3k", "16k"], minGain: -10, maxGain: 10,
                 presets: names.map { .init(code: $0.0, name: $0.1) }, presetCode: 0, bands: Array(repeating: 0, count: 6),
                 ready: true, status: "Off")
}

let sonyModes: [RemoteState.Choice] = [.init(id: "noiseCancelling", title: "Noise cancelling", symbol: "waveform"),
                                       .init(id: "ambient", title: "Ambient sound", symbol: "ear"),
                                       .init(id: "off", title: "Normal", symbol: "headphones")]

func scenario(_ tokens: [String]) -> RemoteState {
    var s = RemoteState(
        macName: macName, output: .init(kind: .mac, name: "MacBook Pro Speakers"), headphones: nil, volume: 0.5,
        effects: .init(bass: 0, reverb: 0, reverbPreset: "hall", reverbEngine: "convolution", pitch: 0, pitchKeepsVoice: false),
        spatial: .init(enabled: false, azimuth: 0, distance: 1.6, width: 60, orbiting: false, orbitSeconds: 21),
        equalizer: macEQ(), isPlaying: false, note: nil, artworkID: "mac", nowPlaying: nil)
    for t in tokens {
        switch t {
        case "mac": break
        case "sony", "xm6":
            s.output = .init(kind: .sony, name: "WH-1000XM6"); s.artworkID = "sony"
            s.headphones = .init(name: "WH-1000XM6", connected: true, status: "Connected", batteryLevel: 80, batteryCharging: false,
                                 noiseModes: sonyModes, noiseMode: "noiseCancelling")
            s.equalizer = xm6EQ(); s.volume = 15.0 / 30
        case "xm5":
            s.output = .init(kind: .sony, name: "WH-1000XM5"); s.artworkID = "sony"
            s.headphones = .init(name: "WH-1000XM5", connected: true, status: "Connected", batteryLevel: 35, batteryCharging: true,
                                 noiseModes: sonyModes, noiseMode: "ambient")
            s.equalizer = xm5EQ(); s.volume = 0.5
        case "sony-connecting":
            s.output = .init(kind: .sony, name: "WH-1000XM6"); s.artworkID = "sony"
            s.headphones = .init(name: "WH-1000XM6", connected: false, status: "Connecting…", batteryLevel: nil, batteryCharging: false,
                                 noiseModes: sonyModes, noiseMode: nil)
            s.equalizer = { var e = xm6EQ(); e.ready = false; e.status = "Connecting…"; return e }(); s.volume = nil
        case "airpods":
            s.output = .init(kind: .airPods, name: "AirPods Pro"); s.artworkID = "airpods-pro"
            s.headphones = .init(name: "AirPods Pro", connected: true, status: "Connected", batteryLevel: 60, batteryCharging: false,
                                 noiseModes: [], noiseMode: nil)
            s.volume = 0.4
        case "airpods-max":
            s.output = .init(kind: .airPods, name: "AirPods Max"); s.artworkID = "airpods-max"
            s.headphones = .init(name: "AirPods Max", connected: true, status: "Connected", batteryLevel: 90, batteryCharging: false,
                                 noiseModes: [], noiseMode: nil)
            s.volume = 0.4
        case "airpods4":
            s.output = .init(kind: .airPods, name: "AirPods 4"); s.artworkID = "airpods"
            s.headphones = .init(name: "AirPods 4", connected: true, status: "Connected", batteryLevel: 100, batteryCharging: true,
                                 noiseModes: [], noiseMode: nil)
            s.volume = 0.4
        case "playing": s.isPlaying = true
        case "eq-notready": s.equalizer.ready = false; s.equalizer.status = "Connecting…"
        case "novolume": s.volume = nil
        case "note": s.note = "Effects are paused: allow Timbre to capture system audio in System Settings › Privacy."
        case "spatial": s.spatial.enabled = true; s.spatial.azimuth = 90; s.spatial.distance = 3
        case "orbit": s.spatial.enabled = true; s.spatial.orbiting = true; s.spatial.orbitSeconds = 8
        case "pitch": s.effects.pitch = -2.5
        case "np-music":
            s.isPlaying = true
            s.nowPlaying = .init(title: "Clair de lune", artist: "Claude Debussy", album: "Suite bergamasque", duration: 301,
                                 position: 42, isPlaying: true, app: "Music", artworkID: "music|clair")
        case "np-paused":
            s.nowPlaying = .init(title: "Clair de lune", artist: "Claude Debussy", album: "Suite bergamasque", duration: 301,
                                 position: 42, isPlaying: false, app: "Music", artworkID: "music|clair")
        case "np-long":
            s.isPlaying = true
            let longTitle: String = "Symphony No. 9 in D minor, Op. 125 Choral: IV. Presto – Allegro assai – Allegro assai vivace (Alla marcia) – Andante maestoso"
            let longArtist: String = "Wiener Philharmoniker, Wiener Singverein, Herbert von Karajan and a very long list of soloists"
            let longAlbum: String = "Beethoven: The Complete Symphonies (Remastered 2024 Deluxe Edition)"
            s.nowPlaying = RemoteState.NowPlaying(title: longTitle, artist: longArtist, album: longAlbum, duration: 1520,
                                                  position: 7, isPlaying: true, app: "Spotify", artworkID: "spotify|long")
        case "np-rtl":
            s.isPlaying = true
            s.nowPlaying = .init(title: "أغنية طويلة جدا عن البحر والقمر والليل", artist: "فيروز", album: "ألبوم الحب", duration: 245,
                                 position: 100, isPlaying: true, app: "Music", artworkID: "music|rtl")
        case "np-live":
            s.isPlaying = true
            s.nowPlaying = .init(title: "Live radio", artist: "Radio Station", album: "", duration: 0,
                                 position: 0, isPlaying: true, app: "TuneIn Radio", artworkID: nil)
        case "np-hours":
            s.isPlaying = true
            s.nowPlaying = .init(title: "Audiobook chapter", artist: "Narrator", album: "Book", duration: 14525.0,
                                 position: 10861.0, isPlaying: true, app: "Music", artworkID: nil)
        case "np-noart":
            s.isPlaying = true
            s.nowPlaying = .init(title: "Untitled", artist: "", album: "", duration: 200, position: 10, isPlaying: true,
                                 app: "YouTube", artworkID: nil)
        case "long-names":
            s.output.name = "Extremely Long Bluetooth Output Device Name That Keeps Going"
            if s.headphones != nil {
                s.headphones?.status = "Verbunden – Akku wird geladen, bitte warten"
                s.headphones?.noiseModes = [.init(id: "noiseCancelling", title: "Geräuschunterdrückung mit adaptiver Steuerung", symbol: "waveform"),
                                            .init(id: "ambient", title: "Umgebungsgeräusche durchlassen", symbol: "ear"),
                                            .init(id: "off", title: "Normal", symbol: "headphones")]
            }
            s.equalizer.status = "Benutzerdefinierter Equalizer wird angewendet"
        default: log("unknown token \(t)")
        }
    }
    return s
}

// MARK: Images

func loadPNG(_ path: String) -> Data? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    // Crop to the visible pixels, as Timbre does, and fit within 900 px.
    let w = image.width, h = image.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    let px = ctx.data!.bindMemory(to: UInt8.self, capacity: w * h * 4)
    var minX = w, minY = h, maxX = -1, maxY = -1
    for y in 0..<h { for x in 0..<w where px[(y * w + x) * 4 + 3] > 8 {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y) } }
    guard maxX >= minX, let full = ctx.makeImage(),
          let cropped = full.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else { return nil }
    let scale = min(1, 900 / Double(max(cropped.width, cropped.height)))
    let ow = Int(Double(cropped.width) * scale), oh = Int(Double(cropped.height) * scale)
    guard let out = CGContext(data: nil, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: ow * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    out.interpolationQuality = .high
    out.draw(cropped, in: CGRect(x: 0, y: 0, width: ow, height: oh))
    return encode(out.makeImage()!, UTType.png)
}

func encode(_ image: CGImage, _ type: UTType) -> Data? {
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(dest) ? data as Data : nil
}

func albumJPEG(_ seed: String) -> Data? {
    let side = 400
    guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let hue = Double(abs(seed.hashValue % 360)) / 360
    ctx.setFillColor(CGColor(red: 0.3 + hue * 0.5, green: 0.35, blue: 0.75 - hue * 0.4, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
    ctx.fillEllipse(in: CGRect(x: 100, y: 100, width: 200, height: 200))
    return encode(ctx.makeImage()!, .jpeg)
}

let assets = "/System/Library/PrivateFrameworks/HeadphoneAssets.framework/Versions/A/Resources/"
let artPaths: [String: String] = [
    "sony": resources + "/headphones-hero.png",
    "airpods-pro": assets + "B698_Translate.ca/assets/AirPodsPro1-2_translator_996x702.png",
    "airpods": assets + "B768_Translate.ca/assets/AirPods1-4_translator_996x702.png",
    "airpods-max": assets + "B515d-Translate-CL19.ca/assets/AirPodsMax1-2_CL-19_Translate_v14.png",
    "mac": resources + "/mac-stage.png",
]
nonisolated(unsafe) var artCache: [String: Data] = [:]
func stagePNG(_ id: String) -> Data? {
    if let d = artCache[id] { return d }
    guard let p = artPaths[id], let d = loadPNG(p) else { return nil }
    artCache[id] = d
    return d
}

// MARK: Keys (test-only, file based)

let keysURL = dir.appendingPathComponent("keys.json")
func loadKeys() -> [String: Data] {
    guard let d = try? Data(contentsOf: keysURL), let m = try? JSONDecoder().decode([String: Data].self, from: d) else { return [:] }
    return m
}
func saveKeys(_ m: [String: Data]) { try? JSONEncoder().encode(m).write(to: keysURL) }

// MARK: Server

@MainActor
final class Server {
    var mode: String
    var listener: NWListener?
    var sessions: [ObjectIdentifier: RemoteHostSession] = [:]
    var sentArt: [ObjectIdentifier: String] = [:]
    var sentTrackArt: [ObjectIdentifier: String] = [:]
    var tokens: [String] = ["mac"]
    var state = scenario(["mac"])
    var noArt = false
    var lastScenario = ""
    var positionTimer: Timer?
    var held: [NWConnection] = []
    /// Hung Timbre: connections stay open, nothing is answered or applied.
    var muted = false

    init(mode: String) { self.mode = mode }

    func start() {
        let listener = try! NWListener(using: .tcp)
        listener.service = NWListener.Service(name: macName, type: RemoteService.type,
                                              txtRecord: NWTXTRecord([RemoteService.macIDKey: macID]))
        listener.stateUpdateHandler = { st in log("listener: \(st)") }
        listener.newConnectionHandler = { conn in MainActor.assumeIsolated { self.accept(conn) } }
        listener.start(queue: .main)
        self.listener = listener
        Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in MainActor.assumeIsolated { self.poll() } }
        // Like Timbre (RemoteServer.startHeartbeat): every iPhone hears something at least every 5 s.
        Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in MainActor.assumeIsolated { self.broadcast() } }
        positionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated {
                guard var np = self.state.nowPlaying, np.isPlaying, np.duration > 0 else { return }
                np.position = min(np.duration, np.position + 1)
                self.state.nowPlaying = np
                self.broadcast()
            }
        }
    }

    func stopListening() { listener?.cancel(); listener = nil }

    func accept(_ conn: NWConnection) {
        log("connection in (mode \(mode))")
        switch mode {
        case "helper":
            // Like Timbre's helper: only a paired iPhone's reconnect starts "Timbre".
            RemoteLaunchAnswer.answer(conn, isPaired: { loadKeys()[$0] != nil }) {
                log("helper: answered launching; 'starting Timbre' in \(launchAfter) s")
                DispatchQueue.main.asyncAfter(deadline: .now() + launchAfter) {
                    MainActor.assumeIsolated {
                        guard self.mode == "helper" else { return }
                        log("helper: Timbre is up now (switching to mac mode)")
                        self.mode = "mac"
                    }
                }
            }
        case "blackhole":
            conn.start(queue: .main) // accept, never answer
            held.append(conn)
        default:
            let session = RemoteHostSession(connection: conn, macID: macID, macName: macName) { loadKeys()[$0] }
            let key = ObjectIdentifier(session)
            session.onEvent = { [weak self, weak session] event in
                guard let self, let session else { return }
                switch event {
                case .pairingRequest(let phoneName, _, let decide):
                    log("pairing request from \(phoneName.isEmpty ? "(no name)" : "an iPhone") (decision: \(pairDecision))")
                    switch pairDecision {
                    case "allow": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { decide(true) }
                    case "deny": DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { decide(false) }
                    default: break
                    }
                case .paired(let phoneID, _, let k):
                    var m = loadKeys(); m[phoneID] = k; saveKeys(m); log("paired (test key stored in scratch file)")
                case .authenticated:
                    log("authenticated; sending state"); self.send(to: session, force: true)
                case .message(.command(let c)):
                    if self.muted { log("IGNORED (muted) \(c)") } else { log("COMMAND \(c)"); self.apply(c) }
                case .message: break
                case .closed:
                    log("session closed"); self.sessions[key] = nil; self.sentArt[key] = nil; self.sentTrackArt[key] = nil
                }
            }
            sessions[key] = session
            session.start()
        }
    }

    func send(to session: RemoteHostSession, force: Bool) {
        let key = ObjectIdentifier(session)
        if !noArt, sentArt[key] != state.artworkID, let png = stagePNG(state.artworkID) {
            session.send(.artwork(id: state.artworkID, png: png)); sentArt[key] = state.artworkID
        }
        if let id = state.nowPlaying?.artworkID, sentTrackArt[key] != id, let jpeg = albumJPEG(id) {
            session.send(.trackArtwork(id: id, jpeg: jpeg)); sentTrackArt[key] = id
        }
        session.send(.state(state))
    }

    func broadcast() { guard !muted else { return }; for s in sessions.values where s.isAuthenticated { send(to: s, force: false) } }

    func apply(_ c: RemoteCommand) {
        switch c {
        case .noiseMode(let id): state.headphones?.noiseMode = id
        case .volume(let v): state.volume = min(1, max(0, v))
        case .bass(let v): state.effects.bass = v
        case .reverb(let v): state.effects.reverb = v
        case .reverbPreset(let p): state.effects.reverbPreset = p
        case .reverbEngine(let e): state.effects.reverbEngine = e
        case .pitch(let v): state.effects.pitch = v
        case .pitchKeepsVoice(let on): state.effects.pitchKeepsVoice = on
        case .spatialEnabled(let on): state.spatial.enabled = on
        case .spatialPosition(let a, let d): state.spatial.azimuth = a; state.spatial.distance = d; state.spatial.orbiting = false; state.spatial.enabled = true
        case .spatialWidth(let w): state.spatial.width = w
        case .spatialPreset(let p):
            state.spatial.orbiting = false; state.spatial.enabled = true
            switch p { case "studio": (state.spatial.azimuth, state.spatial.distance, state.spatial.width) = (0, 1.6, 60)
                       case "surround": (state.spatial.azimuth, state.spatial.distance, state.spatial.width) = (0, 1.3, 150)
                       default: (state.spatial.azimuth, state.spatial.distance, state.spatial.width) = (180, 1.6, 60) }
        case .orbiting(let on): state.spatial.orbiting = on; if on { state.spatial.enabled = true }
        case .orbitSeconds(let s): state.spatial.orbitSeconds = s.rounded()
        case .equalizerPreset(let code): state.equalizer.presetCode = code
        case .equalizerBands(let b): state.equalizer.bands = b; state.equalizer.presetCode = 0xa0
        case .playPause: state.nowPlaying?.isPlaying.toggle(); state.isPlaying = state.nowPlaying?.isPlaying ?? state.isPlaying
        case .nextTrack: state.nowPlaying?.position = 0; state.nowPlaying?.title = "Next track"
        case .previousTrack: state.nowPlaying?.position = 0
        case .seek(let s): state.nowPlaying?.position = s
        }
        broadcast()
    }

    func poll() {
        let scenURL = dir.appendingPathComponent("scenario")
        if let text = try? String(contentsOf: scenURL, encoding: .utf8), text != lastScenario {
            lastScenario = text
            let t = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
            noArt = t.contains("noart")
            tokens = t.filter { $0 != "noart" }
            state = scenario(tokens)
            log("scenario: \(tokens.joined(separator: " "))\(noArt ? " (no stage artwork)" : "")")
            broadcast()
        }
        let cmdURL = dir.appendingPathComponent("cmd")
        if let text = try? String(contentsOf: cmdURL, encoding: .utf8) {
            try? FileManager.default.removeItem(at: cmdURL)
            let cmd = text.trimmingCharacters(in: .whitespacesAndNewlines)
            log("cmd: \(cmd)")
            switch cmd {
            case "forget": saveKeys([:]); for s in sessions.values { s.close() }
            case "drop": for s in sessions.values { s.close() }
            case "stop-listening": stopListening()
            case "listen": if listener == nil { start() }
            case "mute": muted = true
            case "unmute": muted = false; broadcast()
            case "pair-allow": pairDecision = "allow"
            case "pair-deny": pairDecision = "deny"
            case "pair-ignore": pairDecision = "ignore"
            case "mode-mac": mode = "mac"
            case "mode-helper": mode = "helper"
            case "mode-blackhole": mode = "blackhole"
            case "quit": for s in sessions.values { s.close() }; stopListening()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
            default: log("unknown cmd")
            }
        }
    }
}

let server = MainActor.assumeIsolated { Server(mode: startMode) }
MainActor.assumeIsolated {
    log("fake Mac '\(macName)' starting in \(startMode) mode, pairing: \(pairDecision)")
    server.start()
}
signal(SIGTERM) { _ in exit(0) }
RunLoop.main.run()
