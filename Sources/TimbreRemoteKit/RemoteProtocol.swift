import Foundation
import Network

/// The Bonjour service a Mac running Timbre advertises while iPhone Remote is on.
public enum RemoteService {
    public static let type = "_timbre._tcp"
    /// TXT record key carrying the Mac's ID, so a paired iPhone finds its own Mac.
    public static let macIDKey = "id"

    /// TCP for the iPhone's connections: gives up on a Mac that doesn't answer the
    /// connection within a few seconds, and notices a Mac that went away (asleep, off
    /// the Wi-Fi) within about ten, instead of looking connected forever. Peer-to-peer
    /// Wi-Fi (as AirDrop uses) is allowed, so it also reaches a Mac nearby on another
    /// network or on this iPhone's own hotspot.
    public static var connectionParameters: NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 4
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = true
        return parameters
    }

    /// For the Mac's listeners and the iPhone's search: the local network, plus
    /// peer-to-peer Wi-Fi for a device nearby that isn't on the same network.
    public static var discoveryParameters: NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        return parameters
    }
}

/// Everything the iPhone shows, sent by the Mac whenever any of it changes.
public struct RemoteState: Codable, Equatable, Sendable {
    public struct Output: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case sony, airPods, mac }
        public var kind: Kind
        /// "WH-1000XM6", "AirPods Pro 2", "MacBook Pro Speakers".
        public var name: String
        public init(kind: Kind, name: String) { self.kind = kind; self.name = name }
    }

    public struct Headphones: Codable, Equatable, Sendable {
        public var name: String
        public var connected: Bool
        public var status: String
        public var batteryLevel: Int?
        public var batteryCharging: Bool
        /// The noise-control choices, as (id, title, SF Symbol), in display order.
        public var noiseModes: [Choice]
        public var noiseMode: String?
        public init(name: String, connected: Bool, status: String, batteryLevel: Int?, batteryCharging: Bool,
                    noiseModes: [Choice], noiseMode: String?) {
            self.name = name; self.connected = connected; self.status = status
            self.batteryLevel = batteryLevel; self.batteryCharging = batteryCharging
            self.noiseModes = noiseModes; self.noiseMode = noiseMode
        }
    }

    public struct Choice: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id: String
        public var title: String
        public var symbol: String
        public init(id: String, title: String, symbol: String) { self.id = id; self.title = title; self.symbol = symbol }
    }

    public struct Effects: Codable, Equatable, Sendable {
        /// dB, 0…18.
        public var bass: Double
        /// 0…1.
        public var reverb: Double
        /// "room" or "hall".
        public var reverbPreset: String
        /// "convolution" or "algorithmic".
        public var reverbEngine: String
        /// Semitones, −6…6.
        public var pitch: Double
        public var pitchKeepsVoice: Bool
        public init(bass: Double, reverb: Double, reverbPreset: String, reverbEngine: String, pitch: Double, pitchKeepsVoice: Bool) {
            self.bass = bass; self.reverb = reverb; self.reverbPreset = reverbPreset
            self.reverbEngine = reverbEngine; self.pitch = pitch; self.pitchKeepsVoice = pitchKeepsVoice
        }
    }

    public struct Spatial: Codable, Equatable, Sendable {
        public var enabled: Bool
        /// Degrees clockwise from the front.
        public var azimuth: Double
        /// Metres.
        public var distance: Double
        /// Degrees between the left and right of the music.
        public var width: Double
        public var orbiting: Bool
        public var orbitSeconds: Double
        public init(enabled: Bool, azimuth: Double, distance: Double, width: Double, orbiting: Bool, orbitSeconds: Double) {
            self.enabled = enabled; self.azimuth = azimuth; self.distance = distance
            self.width = width; self.orbiting = orbiting; self.orbitSeconds = orbitSeconds
        }
    }

    public struct Equalizer: Codable, Equatable, Sendable {
        public var bandLabels: [String]
        public var minGain: Int
        public var maxGain: Int
        /// Preset codes and their names.
        public var presets: [Preset]
        public var presetCode: Int?
        public var bands: [Int]
        public var ready: Bool
        public var status: String
        public init(bandLabels: [String], minGain: Int, maxGain: Int, presets: [Preset], presetCode: Int?, bands: [Int],
                    ready: Bool, status: String) {
            self.bandLabels = bandLabels; self.minGain = minGain; self.maxGain = maxGain; self.presets = presets
            self.presetCode = presetCode; self.bands = bands; self.ready = ready; self.status = status
        }
    }

    /// What Music, Spotify or a website in Safari is playing on the Mac.
    public struct NowPlaying: Codable, Equatable, Sendable {
        public var title: String
        public var artist: String
        public var album: String
        /// Seconds.
        public var duration: Double
        public var position: Double
        public var isPlaying: Bool
        /// "Music", "Spotify", or the website playing in Safari ("YouTube Music").
        public var app: String
        /// Identifies the artwork; the picture itself is sent separately when it changes.
        public var artworkID: String?
        public init(title: String, artist: String, album: String, duration: Double, position: Double, isPlaying: Bool,
                    app: String, artworkID: String?) {
            self.title = title; self.artist = artist; self.album = album; self.duration = duration
            self.position = position; self.isPlaying = isPlaying; self.app = app; self.artworkID = artworkID
        }
    }

    public struct Preset: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var code: Int
        public var name: String
        public var id: Int { code }
        public init(code: Int, name: String) { self.code = code; self.name = name }
    }

    public var macName: String
    public var output: Output
    /// Nil while no supported headphones are in use (the Mac's speakers).
    public var headphones: Headphones?
    /// 0…1, nil when it can't be changed.
    public var volume: Double?
    public var effects: Effects
    public var spatial: Spatial
    public var equalizer: Equalizer
    public var isPlaying: Bool
    /// Why the effects aren't running, when they aren't.
    public var note: String?
    /// Identifies the stage picture; the picture itself is sent separately when it changes.
    public var artworkID: String
    /// Nil while nothing is loaded in Music or Spotify.
    public var nowPlaying: NowPlaying?
    /// The players the iPhone can start on the Mac (`RemotePlayer`), in display order.
    /// Optional so a Mac from before this feature still decodes.
    public var players: [String]?

    public init(macName: String, output: Output, headphones: Headphones?, volume: Double?, effects: Effects,
                spatial: Spatial, equalizer: Equalizer, isPlaying: Bool, note: String?, artworkID: String,
                nowPlaying: NowPlaying? = nil, players: [String]? = nil) {
        self.macName = macName; self.output = output; self.headphones = headphones; self.volume = volume
        self.effects = effects; self.spatial = spatial; self.equalizer = equalizer; self.isPlaying = isPlaying
        self.note = note; self.artworkID = artworkID; self.nowPlaying = nowPlaying; self.players = players
    }
}

/// A change the iPhone asks the Mac to make.
public enum RemoteCommand: Codable, Equatable, Sendable {
    case noiseMode(String)
    case volume(Double)
    case bass(Double)
    case reverb(Double)
    case reverbPreset(String)
    case reverbEngine(String)
    case pitch(Double)
    case pitchKeepsVoice(Bool)
    case spatialEnabled(Bool)
    case spatialPosition(azimuth: Double, distance: Double)
    case spatialWidth(Double)
    /// "studio", "surround" or "behind".
    case spatialPreset(String)
    case orbiting(Bool)
    case orbitSeconds(Double)
    case equalizerPreset(Int)
    case equalizerBands([Int])
    case playPause
    case nextTrack
    case previousTrack
    /// Seconds into the track.
    case seek(Double)
    /// Opens a player on the Mac and starts it (a `RemotePlayer` ID).
    case startPlayer(String)
}

/// The players the iPhone can start on the Mac.
public enum RemotePlayer: String, CaseIterable, Sendable {
    case youTubeMusic = "youtube-music", music, spotify

    public var title: String {
        switch self {
        case .youTubeMusic: "YouTube Music"
        case .music: "Apple Music"
        case .spotify: "Spotify"
        }
    }

    /// The name under its shortcut button.
    public var shortTitle: String {
        switch self {
        case .youTubeMusic: "YT Music"
        case .music: "Music"
        case .spotify: "Spotify"
        }
    }

    /// Timbre's own symbols, not the services' logos.
    public var symbol: String {
        switch self {
        case .youTubeMusic: "play.rectangle.fill"
        case .music: "music.note"
        case .spotify: "waveform"
        }
    }

    /// Whether `source` (`RemoteState.NowPlaying.app`: "Spotify", "YouTube Music"…) is this player.
    public func isSource(_ source: String?) -> Bool {
        switch self {
        case .youTubeMusic: source == "YouTube Music"
        case .music: source == "Music"
        case .spotify: source == "Spotify"
        }
    }
}

/// The spatial presets, by the name `RemoteCommand.spatialPreset` sends. They match the
/// Mac's `SpatialScene` presets (checked by the app's tests).
public struct RemoteSpatialPreset: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let azimuth: Double
    public let distance: Double
    public let width: Double

    public static let all = [
        RemoteSpatialPreset(id: "studio", title: "Studio", azimuth: 0, distance: 1.6, width: 60),
        RemoteSpatialPreset(id: "surround", title: "Surround", azimuth: 0, distance: 1.3, width: 150),
        RemoteSpatialPreset(id: "behind", title: "Behind", azimuth: 180, distance: 1.6, width: 60),
    ]

    /// Whether the sound sits exactly here (and isn't orbiting): the preset shows as chosen,
    /// as on the Mac. Moving the sound or its width afterwards unselects it.
    public func isCurrent(_ spatial: RemoteState.Spatial) -> Bool {
        guard spatial.enabled, !spatial.orbiting else { return false }
        let turn = abs(spatial.azimuth - azimuth).truncatingRemainder(dividingBy: 360)
        return min(turn, 360 - turn) < 0.5 && abs(spatial.distance - distance) < 0.01 && abs(spatial.width - width) < 0.5
    }
}

/// Messages after the handshake, always encrypted.
public enum RemoteMessage: Codable, Equatable, Sendable {
    /// The Mac accepted a pairing; the iPhone keeps the key from here on.
    case paired(macID: String, macName: String)
    case state(RemoteState)
    /// The stage picture (PNG) for `RemoteState.artworkID`.
    case artwork(id: String, png: Data)
    /// The album artwork (JPEG) for `RemoteState.NowPlaying.artworkID`.
    case trackArtwork(id: String, jpeg: Data)
    case command(RemoteCommand)
    /// First in each direction after a reconnect: proves the sender holds the pairing key.
    case hello
}

/// The opening exchange, in the clear: public keys, commitments and nonces, nothing secret.
///
/// Pairing is numeric comparison, as in Bluetooth: the iPhone commits to its key
/// (sends only its hash), the Mac answers with its key, then the iPhone reveals its
/// key. Both show a six-digit code from the shared secret, and the person allows the
/// pairing on the Mac only if the codes match. Because the iPhone's key is fixed
/// before the Mac's is seen, someone in the middle can't search for keys that make
/// the two codes agree.
enum Handshake: Codable, Equatable, Sendable {
    /// iPhone → Mac: a new pairing, with a commitment (SHA-256) to the iPhone's public key.
    case pair(phoneID: String, phoneName: String, commitment: Data)
    /// Mac → iPhone: the Mac's public key.
    case pairKey(macID: String, macName: String, publicKey: Data)
    /// iPhone → Mac: the iPhone's public key, matching its commitment.
    case reveal(publicKey: Data)
    /// iPhone → Mac: reconnecting with a key from an earlier pairing.
    case resume(phoneID: String, nonce: Data)
    /// Mac → iPhone: it knows the iPhone; both derive this session's keys.
    case resumed(nonce: Data)
    /// Mac → iPhone: pairing declined, or an iPhone it doesn't know (any more).
    case refused(reason: String)
    /// Mac → iPhone: Timbre wasn't running and is starting now; try again in a moment.
    case launching
}
