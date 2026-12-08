import SwiftUI
import TimbreDesign
import TimbreRemoteKit

/// What Music or Spotify is playing on the Mac, with the same controls as the Mac's
/// player: back, play/pause, forward, and a progress bar to drag.
struct NowPlayingCard: View {
    var client: RemoteClient
    let track: RemoteState.NowPlaying
    let artwork: UIImage?
    @State private var scrub: Double?
    /// Counts this iPhone's own presses, for one tap of haptics each (not for changes made on the Mac).
    @State private var tapped = 0
    private let ink = Palette.ink

    var body: some View {
        // Compact: one row with the controls beside the title, and a thin progress bar, so the
        // tabs below still fit on the screen.
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Group {
                    if let artwork {
                        Image(uiImage: artwork).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Palette.sand.opacity(0.35)
                            Image(systemName: "music.note").font(.system(size: 16)).inkText(0.5)
                                .accessibilityHidden(true)
                        }
                    }
                }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 1)

                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).textFont(13.5, .semibold).lineLimit(1)
                    Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " – "))
                        .textFont(11).inkText(0.65).lineLimit(1)
                }
                Spacer(minLength: 2)
                HStack(spacing: 0) {
                    control("backward.fill", label: "Previous") { client.send(.previousTrack) }
                    control(track.isPlaying ? "pause.fill" : "play.fill", label: track.isPlaying ? "Pause" : "Play", size: 21) {
                        client.send(.playPause)
                    }
                    control("forward.fill", label: "Next") { client.send(.nextTrack) }
                }
            }
            // Live streams (radio, 24/7 streams) have no length to seek in.
            if track.duration > 1 {
                HStack(spacing: 8) {
                    Text(Self.time(position)).fixedSize()
                    Slider(value: Binding(get: { position }, set: { scrub = $0 }), in: 0...track.duration) { editing in
                        if !editing, let value = scrub {
                            client.send(.seek(value))
                            scrub = nil
                        }
                    }
                    .tint(ink).controlSize(.mini)
                    .accessibilityLabel("Playback position")
                    .accessibilityValue("\(Self.time(position)) of \(Self.time(track.duration))")
                    Text("−" + Self.time(track.duration - position)).fixedSize()
                }
                .textFont(9.5, .medium).monospacedDigit().inkText(0.6)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .foregroundStyle(ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playing in \(track.app)")
    }

    private var position: Double { min(track.duration, scrub ?? track.position) }

    private func control(_ symbol: String, label: String, size: CGFloat = 14, action: @escaping () -> Void) -> some View {
        Button(action: { tapped += 1; action() }) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 38, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(ink.opacity(0.85))
        .sensoryFeedback(.impact(weight: .light), trigger: tapped)
        .accessibilityLabel(label)
    }

    static func time(_ seconds: Double) -> String {
        // Times can come from a web page: anything no track has shows as a dash, never a crash.
        guard seconds.isFinite, seconds < 10_000_000 else { return "–:––" }
        let s = max(0, Int(seconds.rounded()))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
