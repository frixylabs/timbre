import SwiftUI
import TimbreDesign
import TimbreRemoteKit

enum RemoteTab: String, GlassTab {
    case equalizer, effects, spatial
    var id: String { rawValue }
    var title: String {
        switch self {
        case .equalizer: "Equalizer"
        case .effects: "Effects"
        case .spatial: "Spatial"
        }
    }
}

/// The remote: the headphones (or the Mac) on a small stage, then Timbre's three tabs.
struct MainView: View {
    var client: RemoteClient
    let state: RemoteState
    @State private var tab: RemoteTab = .equalizer
    /// True while a finger is placing the sound on the Spatial pad: the page mustn't scroll then.
    @State private var placingSound = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let ink = Palette.ink

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                header
                HStack(spacing: 6) {
                    // Only the picture of what's playing now: the Mac sends none when it has none.
                    StageView(image: client.artworkID == state.artworkID ? client.artwork : nil, artworkID: state.artworkID,
                              isPlaying: state.isPlaying, reduceMotion: reduceMotion)
                    if let players = state.players?.compactMap(RemotePlayer.init(rawValue:)), !players.isEmpty {
                        PlayerShortcuts(client: client, players: players, playing: state.nowPlaying)
                    }
                }
                .frame(height: 216)
                // Volume (and the headphones' listening mode) right under the picture, always at hand.
                QuickSound(client: client, state: state)
                // The lower half at the Mac's size, so a whole tab fits on the screen with a song playing.
                VStack(spacing: 12) {
                    if let track = state.nowPlaying {
                        NowPlayingCard(client: client, track: track,
                                       artwork: track.artworkID != nil && track.artworkID == client.trackArtworkID ? client.trackArtwork : nil)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                    GlassTabs(selection: $tab, reduceMotion: reduceMotion)
                    Group {
                        switch tab {
                        case .equalizer: EqualizerTab(client: client, equalizer: state.equalizer)
                        case .effects: EffectsTab(client: client, state: state)
                        case .spatial: SpatialTab(client: client, spatial: state.spatial, placing: $placingSound)
                        }
                    }
                    .transition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tab)
                    if let note = state.note {
                        Text(note).scaledFont(11).inkText(0.5).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    footer
                }
                .environment(\.uiScale, 1.0)
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
        .scrollIndicators(.never)
        .scrollDisabled(placingSound)
        // Larger controls than on the Mac: they're for fingers.
        .environment(\.uiScale, 1.2)
    }

    private var header: some View {
        HStack {
            HStack(spacing: 7) {
                Image(systemName: "waveform").scaledFont(12, .semibold).accessibilityHidden(true)
                Text("TIMBRE").scaledFont(10, .semibold).tracking(4).lineLimit(1).fixedSize()
            }
            Spacer()
            HStack(spacing: 10) {
                if let level = state.headphones?.batteryLevel {
                    let charging = state.headphones?.batteryCharging == true
                    Label("\(level)%", systemImage: charging ? "battery.100.bolt" : Self.batterySymbol(level))
                        .scaledFont(11, .medium).monospacedDigit().inkText(0.7)
                        .lineLimit(1).fixedSize()
                        .accessibilityLabel("Battery \(level)%\(charging ? ", charging" : "")")
                }
                HStack(spacing: 6) {
                    if state.output.kind == .mac {
                        Image(systemName: "laptopcomputer").scaledFont(10)
                    } else {
                        Circle().fill(state.headphones?.connected == true ? Palette.connected : Palette.sand).frame(width: 6, height: 6)
                    }
                    Text(state.output.kind == .mac ? state.output.name : state.headphones?.status ?? state.output.name)
                        .scaledFont(11).lineLimit(1)
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 6)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.top, 8)
    }

    private static func batterySymbol(_ level: Int) -> String {
        switch level {
        case ..<13: "battery.0"
        case ..<38: "battery.25"
        case ..<63: "battery.50"
        case ..<88: "battery.75"
        default: "battery.100"
        }
    }

    private var footer: some View {
        HStack {
            Text(state.output.name.uppercased()).scaledFont(9, .medium).tracking(1.5).inkText(0.55).lineLimit(1)
            Spacer()
            Menu {
                Text("Connected to \(state.macName)")
                Link("Privacy Policy", destination: TimbreLinks.privacy)
                Button("Unpair This iPhone", role: .destructive) { client.forget() }
            } label: {
                Image(systemName: "ellipsis").frame(width: 34, height: 26)
            }
            .buttonStyle(.glass)
        }
        .padding(.top, 6)
    }
}

/// The headphones (or the Mac) the Mac is playing through: they rise into view, float
/// while music plays, and sound waves leave both sides.
struct StageView: View {
    static func productSymbol(_ artworkID: String) -> String? {
        switch artworkID {
        case "airpods-max": "airpodsmax"
        case "airpods": "airpods"
        case let id where id.hasPrefix("airpods"): "airpodspro"
        default: nil
        }
    }

    let image: UIImage?
    let artworkID: String
    let isPlaying: Bool
    let reduceMotion: Bool
    @State private var revealed = false
    @State private var floating = false
    @State private var wave = false

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width * 0.86, geo.size.height * (artworkID == "airpods-max" || artworkID == "sony" ? 1.0 : 1.6))
            ZStack {
                Ellipse().fill(Color.white.opacity(0.85)).blur(radius: 30)
                    .frame(width: side * 0.9, height: geo.size.height * 0.75)
                    .opacity(revealed ? 1 : 0)
                Ellipse().fill(Color(red: 0.45, green: 0.38, blue: 0.28).opacity(0.2)).blur(radius: 12)
                    .frame(width: side * (floating ? 0.5 : 0.58), height: 14)
                    .offset(y: geo.size.height * 0.42)
                    .opacity(revealed ? (floating ? 0.7 : 1) : 0)
                if isPlaying && !reduceMotion {
                    ForEach(0..<3, id: \.self) { ring in
                        HStack {
                            Arc(facingLeft: true).stroke(Palette.sand.opacity(0.65), lineWidth: 2)
                            Spacer()
                            Arc(facingLeft: false).stroke(Palette.sand.opacity(0.65), lineWidth: 2)
                        }
                        .frame(width: side * (wave ? 1.15 : 0.8), height: geo.size.height * 0.5)
                        .opacity(wave ? 0 : 0.9)
                        .animation(.easeOut(duration: 2.4).repeatForever(autoreverses: false).delay(Double(ring) * 0.8), value: wave)
                    }
                }
                Group {
                    if let image {
                        Image(uiImage: image).resizable().scaledToFit().id(artworkID)
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    } else if let symbol = Self.productSymbol(artworkID) {
                        // AirPods: Apple's own symbols (the Mac doesn't send Apple's product photos).
                        Image(systemName: symbol).id(artworkID)
                            .font(.system(size: 120, weight: .thin)).symbolRenderingMode(.hierarchical)
                            .foregroundStyle(Palette.ink.opacity(0.8))
                            .transition(.opacity.combined(with: .scale(scale: 0.96)))
                    } else {
                        Image(systemName: artworkID == "mac" ? "laptopcomputer" : "headphones")
                            .font(.system(size: 90, weight: .ultraLight)).foregroundStyle(Palette.sand)
                    }
                }
                .frame(width: side, height: geo.size.height * 0.82)
                .shadow(color: Color(red: 0.78, green: 0.71, blue: 0.60).opacity(0.3), radius: 16, x: 6, y: 18)
                .offset(y: floating ? -geo.size.height * 0.03 : 0)
                .scaleEffect(revealed ? 1 : 0.75)
                .offset(y: revealed ? 0 : geo.size.height * 0.3)
                .blur(radius: revealed ? 0 : 18)
                .opacity(revealed ? 1 : 0)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .animation(.easeInOut(duration: 0.5), value: artworkID)
        }
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(response: 1.2, dampingFraction: 0.8).delay(0.1)) { revealed = true }
            updateMotion()
        }
        .onChange(of: isPlaying) { _, _ in updateMotion() }
        .accessibilityHidden(true)
    }

    private func updateMotion() {
        let playing = isPlaying && !reduceMotion
        withAnimation(playing ? .easeInOut(duration: 1.9).repeatForever(autoreverses: true) : .easeOut(duration: 0.6)) { floating = playing }
        wave = false
        if playing { DispatchQueue.main.async { wave = true } }
    }
}

/// One sound-wave arc, opening to the left or the right.
private struct Arc: Shape {
    let facingLeft: Bool
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: facingLeft ? rect.maxX : rect.minX, y: rect.midY)
        let radius = rect.height / 2
        let facing: Double = facingLeft ? 180 : 0
        path.addArc(center: center, radius: radius, startAngle: .degrees(facing - 35), endAngle: .degrees(facing + 35), clockwise: false)
        return path
    }
}

/// YouTube Music, Apple Music and Spotify on the Mac, one tap each: opens the player there
/// and starts it. The one playing now is filled in.
struct PlayerShortcuts: View {
    var client: RemoteClient
    let players: [RemotePlayer]
    let playing: RemoteState.NowPlaying?
    @State private var tapped = 0

    var body: some View {
        VStack(spacing: 12) {
            ForEach(players, id: \.self) { player in
                RoundShortcut(symbol: player.symbol, title: player.shortTitle,
                              current: playing?.isPlaying == true && player.isSource(playing?.app),
                              accessibilityTitle: "Play \(player.title) on your Mac") {
                    tapped += 1
                    client.send(.startPlayer(player.rawValue))
                }
            }
        }
        .frame(width: 64)
        .sensoryFeedback(.impact(weight: .light), trigger: tapped)
    }
}
