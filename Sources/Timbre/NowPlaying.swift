import AppKit
import Observation
import TimbreRemoteKit
import TimbreWebLink

/// What Apple Music, Spotify or a website in Safari is playing, with transport controls.
///
/// macOS's system-wide Now Playing service is private and closed to third-party
/// apps, so Timbre uses the players' own public scripting interfaces: their
/// track-change notifications for updates, and Apple Events (one "control Music /
/// Spotify" permission prompt) for details, artwork and controls. A player is only
/// queried while it's already running, so Timbre never launches it. Websites come
/// through Timbre for Safari (`WebPlayerBridge`).
@MainActor
@Observable
final class NowPlaying {
    enum Player: String, Sendable {
        case music = "com.apple.Music", spotify = "com.spotify.client", safari = "com.apple.Safari"
        var appName: String {
            switch self {
            case .music: "Music"
            case .spotify: "Spotify"
            case .safari: "Safari"
            }
        }
    }

    struct Track: Equatable, Sendable {
        var title: String
        var artist: String
        var album: String
        var duration: Double
    }

    private(set) var player: Player?
    private(set) var track: Track?
    private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { updateTicker() } }
    }
    /// Seconds into the track; advanced locally between refreshes.
    private(set) var position: Double = 0
    private(set) var artwork: NSImage?
    /// The app, or for Safari the website, that's playing: "Spotify", "YouTube Music".
    var sourceName: String? { player == .safari ? web?.site ?? "Safari" : player?.appName }

    @ObservationIgnored private let queue = DispatchQueue(label: "app.timbre.mac.nowplaying")
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var artworkKey = ""
    @ObservationIgnored private var seekingUntil = Date.distantPast
    /// The latest from each source; `choose()` picks which one the bar shows.
    @ObservationIgnored private var scripted: [State] = []
    @ObservationIgnored private var web: WebPlayerState?
    @ObservationIgnored private var webReceived = Date()
    /// When each source last started playing and was last seen playing, to pick between them.
    @ObservationIgnored private var started: [Player: Date] = [:]
    @ObservationIgnored private var lastPlaying: [Player: Date] = [:]
    @ObservationIgnored private let browser = WebPlayerBridge()
    /// A site the iPhone asked to play, opened in Safari and not reported in yet.
    @ObservationIgnored private var siteToStart: (site: String, until: Date)?

    init() {
        let center = DistributedNotificationCenter.default()
        for name in ["com.apple.Music.playerInfo", "com.spotify.client.PlaybackStateChanged"] {
            center.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSoon() }
            }
        }
        browser.onUpdate = { [weak self] state in
            guard let self else { return }
            // A site opened from the iPhone's shortcut has loaded: play what it brought back.
            if let start = self.siteToStart, let state, state.site == start.site {
                self.siteToStart = nil
                if Date() < start.until, !state.playing { self.browser.send(.startSite(start.site)) }
            }
            self.web = state
            self.webReceived = Date()
            self.choose()
        }
        browser.start()
        // Builds before this one kept Spotify's album art in the shared URL cache; artwork is
        // now fetched without any cache, so clear that history once.
        if !UserDefaults.standard.bool(forKey: "clearedArtworkCache") {
            URLCache.shared.removeAllCachedResponses()
            UserDefaults.standard.set(true, forKey: "clearedArtworkCache")
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil,
                                                          queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier?.hasPrefix("com.apple.Safari") == true else { return }
            MainActor.assumeIsolated { self?.browser.clear() }
        }
        // A position changed in the player itself while paused sends no notification: catch
        // up whenever Timbre is brought forward.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // Not before the app's event loop runs: the first Apple Event sent from the scripting
        // queue would set up the main event queue on that thread, and AppKit stops the app.
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// `body` as a script for `player` that never launches it (a player that quit a moment ago
    /// stays quit) and gives up after a few seconds, so a player stuck behind a dialog can't
    /// hold up the bar and every other player's controls for AppleScript's default 2 minutes.
    nonisolated static func script(_ body: String, for player: Player) -> String {
        """
        if application id "\(player.rawValue)" is running then
            with timeout of 4 seconds
                tell application id "\(player.rawValue)"
                    \(body)
                end tell
            end timeout
        end if
        """
    }

    /// What a player's query script returned, as a track; nil for "stopped" or anything malformed.
    nonisolated static func parse(_ text: String, player: Player) -> (track: Track, playing: Bool, position: Double)? {
        let parts = text.components(separatedBy: "\t")
        guard parts.count >= 6 else { return nil }
        func number(_ s: String) -> Double {
            let value = Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0
            return value.isFinite ? max(0, value) : 0
        }
        var duration = number(parts[3])
        if player == .spotify { duration /= 1000 } // Spotify reports milliseconds
        let track = Track(title: parts[0], artist: parts[1], album: parts[2], duration: max(duration, 1))
        return (track, parts[5] == "playing", number(parts[4]))
    }

    /// The progress clock runs only during playback; the players' own notifications
    /// cover everything else, so an idle Timbre never wakes up for Now Playing.
    private func updateTicker() {
        ticker?.invalidate(); ticker = nil
        guard isPlaying else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    // MARK: Controls

    func playPause() { send("playpause", web: .playPause) }
    func next() { send("next track", web: .next) }
    func previous() { send("previous track", web: .previous) }

    /// Starts a player for the iPhone's shortcut buttons: Apple Music and Spotify through
    /// their own scripting (which opens them if needed), YouTube Music in Safari, where the
    /// extension reports it: the tab already open if there is one, else the listener's mix.
    func start(_ player: RemotePlayer) {
        switch player {
        case .music:
            run("tell application id \"com.apple.Music\" to play")
        case .spotify:
            guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: Player.spotify.rawValue) != nil else { return }
            run("tell application id \"com.spotify.client\" to play")
        case .youTubeMusic:
            // Resumes what was last playing there. With the extension listening, it plays the
            // site's tab (or opens the site and plays once the page has loaded its last song).
            if browser.isListening {
                browser.send(.startSite("YouTube Music"))
                return
            }
            // Otherwise Safari opens the site; when its page reports in, it's told to play.
            guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else { return }
            siteToStart = ("YouTube Music", Date().addingTimeInterval(30))
            NSWorkspace.shared.open([URL(string: "https://music.youtube.com/")!], withApplicationAt: safari,
                                    configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// The shortcut buttons the iPhone shows: Spotify only when it's installed.
    static let startablePlayers: [RemotePlayer] = RemotePlayer.allCases.filter {
        $0 != .spotify || NSWorkspace.shared.urlForApplication(withBundleIdentifier: Player.spotify.rawValue) != nil
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        position = seconds
        seekingUntil = Date().addingTimeInterval(1.5)
        if player == .safari { browser.send(.seek(seconds)); return }
        let value = String(format: "%.1f", max(0, seconds))
        run(Self.script("set player position to \(value)", for: player))
    }

    private func send(_ command: String, web: WebPlayerBridge.Command) {
        guard let player else { return }
        if command == "playpause" { isPlaying.toggle() }
        if player == .safari { browser.send(web); return }
        run(Self.script(command, for: player))
    }

    private func run(_ source: String) {
        queue.async { [weak self] in
            NSAppleScript(source: source)?.executeAndReturnError(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    // MARK: State

    private func tick() {
        if isPlaying, let track, Date() > seekingUntil { position = min(track.duration, position + 1) }
        ticks += 1
        if ticks % 5 == 0 { refresh() } // re-sync position now and then
    }

    /// Any app can post the players' notifications, so a burst (a flood) becomes one
    /// refresh a moment later instead of a stream of Apple Events.
    @ObservationIgnored private var refreshQueued = false
    private func refreshSoon() {
        guard !refreshQueued else { return }
        refreshQueued = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshQueued = false
                self?.refresh()
            }
        }
    }

    func refresh() {
        let running = [Player.music, .spotify].filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0.rawValue).isEmpty
        }
        guard !running.isEmpty else { scripted = []; choose(); return }
        queue.async { [weak self] in
            let states = running.compactMap(Self.query)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.scripted = states
                    self?.choose()
                }
            }
        }
    }

    /// Shows whichever source is playing, the one that started last if several are;
    /// otherwise the one that played most recently, or the first with a track loaded.
    private func choose() {
        var states = scripted
        if let web {
            let elapsed = web.playing ? Date().timeIntervalSince(webReceived) : 0
            let duration = max(web.duration, 1)
            states.append(State(player: .safari, track: Track(title: web.title, artist: web.artist, album: web.album, duration: duration),
                                playing: web.playing, position: min(duration, web.position + elapsed)))
        }
        let now = Date()
        for state in states where state.playing {
            if lastPlaying[state.player].map({ now.timeIntervalSince($0) > 8 }) ?? true { started[state.player] = now }
            lastPlaying[state.player] = now
        }
        let playing = states.filter(\.playing)
        let chosen = playing.max { (started[$0.player] ?? .distantPast) < (started[$1.player] ?? .distantPast) }
            ?? states.max { (lastPlaying[$0.player] ?? .distantPast) < (lastPlaying[$1.player] ?? .distantPast) }
        guard let chosen else { clear(); return }
        player = chosen.player
        track = chosen.track
        isPlaying = chosen.playing
        if Date() > seekingUntil { position = chosen.position }
        if chosen.player == .safari, let web { loadWebArtwork(web) } else { loadArtwork(for: chosen.player, track: chosen.track) }
    }

    private func clear() {
        player = nil; track = nil; isPlaying = false; position = 0; artwork = nil; artworkKey = ""
    }

    private struct State: Sendable { let player: Player; let track: Track; let playing: Bool; let position: Double }

    /// Reads the player's current track. Runs on the scripting queue.
    nonisolated private static func query(_ player: Player) -> State? {
        let source = script("""
            if player state is stopped then return ""
            set t to current track
            return (name of t) & tab & (artist of t) & tab & (album of t) & tab & ((duration of t) as string) & tab & ((player position) as string) & tab & ((player state) as string)
            """, for: player)
        guard let text = NSAppleScript(source: source)?.executeAndReturnError(nil).stringValue, !text.isEmpty,
              let parsed = parse(text, player: player) else { return nil }
        return State(player: player, track: parsed.track, playing: parsed.playing, position: parsed.position)
    }

    private func loadArtwork(for player: Player, track: Track) {
        let key = "\(player.rawValue)|\(track.title)|\(track.album)"
        guard key != artworkKey else { return }
        artworkKey = key
        artwork = nil
        queue.async { [weak self] in
            if player == .music {
                let script = Self.script("return raw data of artwork 1 of current track", for: .music)
                let data = NSAppleScript(source: script)?.executeAndReturnError(nil).data
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.artworkKey == key, let data else { return }
                        self.artwork = Self.image(data)
                    }
                }
                return
            }
            // Spotify only exposes an artwork URL on its image CDN.
            let script = Self.script("return artwork url of current track", for: .spotify)
            let address = NSAppleScript(source: script)?.executeAndReturnError(nil).stringValue
            // Only HTTPS images from Spotify's own image host, through the cache-less session
            // (the shared one kept a record of every album played on disk).
            guard let url = address.flatMap(URL.init(string:)), url.scheme == "https", let host = url.host,
                  host.hasSuffix(".scdn.co") else { return }
            Task { @MainActor [weak self] in
                let data = await WebArtwork.fetch(url)
                guard let self, self.artworkKey == key, let image = data.flatMap(Self.image) else { return }
                self.artwork = image
            }
        }
    }

    /// Decoded with WebArtwork's checks: a reasonable size and an album-art format.
    nonisolated private static func image(_ data: Data) -> NSImage? {
        WebArtwork.image(from: data).map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
    }

    /// A website's artwork: fetched without cookies, HTTPS only, images only and at most
    /// 5 MB (stopping as soon as it's more), or decoded from a data: URL the page made
    /// itself; either way only a reasonably sized JPEG, PNG, WebP, HEIC or GIF is decoded.
    private func loadWebArtwork(_ web: WebPlayerState) {
        let key = "web|\(web.title)|\(web.album)|\(web.artwork ?? "")"
        guard key != artworkKey else { return }
        artworkKey = key
        artwork = nil
        guard let address = web.artwork, let url = URL(string: address) else { return }
        Task { [weak self] in
            let data = url.scheme?.lowercased() == "data" ? WebArtwork.decodeDataURL(address) : await WebArtwork.fetch(url)
            guard let self, self.artworkKey == key, let image = data.flatMap(Self.image) else { return }
            self.artwork = image
        }
    }
}
