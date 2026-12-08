import Foundation
import Testing
import TimbreAudio
@testable import Timbre

@Suite("Timbre app: effects on and off")
struct EffectsSwitchTests {
    @Test("The reverb shows Off exactly when it no longer keeps the audio tap running")
    func reverbOffMeansOff() {
        for step in 0...400 {
            let amount = Double(step) / 10_000 // 0 … 4 % in 0.01 % steps
            let shownOff = ReverbEngine.reverbText(amount) == "Off"
            let processing = ReverbEngine.needsProcessing(reverb: amount, pitch: 0, bass: 0, spatial: false, equalizer: [])
            #expect(shownOff == !processing, "reverb \(amount): shows \(ReverbEngine.reverbText(amount)), processing \(processing)")
        }
    }

    @Test("Each effect alone turns processing on; all off turns it off")
    func eachEffectCounts() {
        #expect(!ReverbEngine.needsProcessing(reverb: 0, pitch: 0, bass: 0, spatial: false, equalizer: Array(repeating: 0, count: 10)))
        #expect(ReverbEngine.needsProcessing(reverb: 0.2, pitch: 0, bass: 0, spatial: false, equalizer: []))
        #expect(ReverbEngine.needsProcessing(reverb: 0, pitch: -0.5, bass: 0, spatial: false, equalizer: []))
        #expect(ReverbEngine.needsProcessing(reverb: 0, pitch: 0, bass: 1, spatial: false, equalizer: []))
        #expect(ReverbEngine.needsProcessing(reverb: 0, pitch: 0, bass: 0, spatial: true, equalizer: []))
        #expect(ReverbEngine.needsProcessing(reverb: 0, pitch: 0, bass: 0, spatial: false, equalizer: [0, 0, 2]))
    }

    @Test("A saved spatial scene is kept only when it's one Timbre could have saved")
    func savedScene() {
        #expect(ReverbEngine.savedScene([346.8, 2.6, 165]) == SpatialScene(azimuth: 346.8, distance: 2.6, width: 165))
        #expect(ReverbEngine.savedScene([-90, 2, 60])?.azimuth == 270)
        #expect(ReverbEngine.savedScene([720, 50, 500]) == SpatialScene(azimuth: 0, distance: 8, width: 170))
        #expect(ReverbEngine.savedScene([.nan, 2, 60]) == nil)
        #expect(ReverbEngine.savedScene([0, .infinity, 60]) == nil)
        #expect(ReverbEngine.savedScene([0, 2]) == nil)
    }
}

@Suite("Timbre app: Music and Spotify")
struct PlayerScriptTests {
    @Test("Scripts never launch a player and give up quickly", arguments: [NowPlaying.Player.music, .spotify])
    func scriptsAreGuarded(player: NowPlaying.Player) {
        let script = NowPlaying.script("playpause", for: player)
        #expect(script.hasPrefix("if application id \"\(player.rawValue)\" is running then"))
        #expect(script.contains("with timeout of 4 seconds"))
        #expect(script.contains("tell application id \"\(player.rawValue)\""))
        #expect(!script.contains("tell application \"\(player.appName)\""))
    }

    @Test("A Spotify reply: milliseconds become seconds, a comma decimal is read")
    func parseSpotify() throws {
        let parsed = try #require(NowPlaying.parse("Quién Será\tArtist\tAlbum\t215000\t6,4\tpaused", player: .spotify))
        #expect(parsed.track == NowPlaying.Track(title: "Quién Será", artist: "Artist", album: "Album", duration: 215))
        #expect(parsed.position == 6.4)
        #expect(!parsed.playing)
    }

    @Test("A Music reply in seconds, playing")
    func parseMusic() throws {
        let parsed = try #require(NowPlaying.parse("Song\t\t\t187.5\t12.25\tplaying", player: .music))
        #expect(parsed.track.duration == 187.5)
        #expect(parsed.track.artist.isEmpty)
        #expect(parsed.playing)
    }

    @Test("Short, empty or nonsense replies show nothing or safe numbers")
    func parseOddReplies() throws {
        #expect(NowPlaying.parse("", player: .music) == nil)
        #expect(NowPlaying.parse("Song\tArtist\tAlbum\t200", player: .music) == nil)
        let odd = try #require(NowPlaying.parse("Song\tA\tB\tmissing value\t-3\tplaying", player: .music))
        #expect(odd.track.duration == 1)
        #expect(odd.position == 0)
        let huge = try #require(NowPlaying.parse("Song\tA\tB\tinf\tnan\tpaused", player: .spotify))
        #expect(huge.track.duration == 1)
        #expect(huge.position == 0)
    }
}
