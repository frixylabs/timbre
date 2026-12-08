import SwiftUI
import TimbreDesign

/// A compact player for what Music, Spotify or a website in Safari is playing: artwork, title,
/// back / play-pause / forward, and a seekable progress bar with times.
struct NowPlayingBar: View {
    var nowPlaying: NowPlaying
    @State private var scrub: Double?
    private let ink = Palette.ink

    var body: some View {
        if let track = nowPlaying.track {
            HStack(spacing: 12) {
                Group {
                    if let artwork = nowPlaying.artwork {
                        Image(nsImage: artwork).resizable().scaledToFill()
                    } else {
                        ZStack {
                            Palette.sand.opacity(0.35)
                            Image(systemName: "music.note").font(.system(size: 16)).inkText(0.5)
                        }
                    }
                }
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 4, y: 2)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Text([track.artist, track.album].filter { !$0.isEmpty }.joined(separator: " – "))
                                .font(.system(size: 10.5)).inkText(0.55).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 14) {
                            control("backward.fill", label: "Previous track") { nowPlaying.previous() }
                            control(nowPlaying.isPlaying ? "pause.fill" : "play.fill", label: nowPlaying.isPlaying ? "Pause" : "Play", size: 17) {
                                nowPlaying.playPause()
                            }
                            control("forward.fill", label: "Next track") { nowPlaying.next() }
                        }
                    }
                    // Live streams (radio, 24/7 streams) have no length to seek in.
                    if track.duration > 1 {
                        HStack(spacing: 8) {
                            Text(Self.time(scrub ?? nowPlaying.position)).frame(minWidth: 34, alignment: .leading).fixedSize()
                            Slider(value: Binding(get: { scrub ?? nowPlaying.position }, set: { scrub = $0 }),
                                   in: 0...track.duration) { editing in
                                if !editing, let value = scrub { nowPlaying.seek(to: value); scrub = nil }
                            }
                            .controlSize(.mini).tint(ink)
                            .accessibilityLabel("Playback position")
                            Text("−" + Self.time(track.duration - (scrub ?? nowPlaying.position))).frame(minWidth: 38, alignment: .trailing).fixedSize()
                        }
                        .font(.system(size: 9.5, weight: .medium)).monospacedDigit().inkText(0.5)
                    } else {
                        Text("LIVE").font(.system(size: 8.5, weight: .semibold)).tracking(1.2).inkText(0.55)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: 440)
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .foregroundStyle(ink)
            .help("Playing in \(nowPlaying.sourceName ?? "your music app")")
            .transition(.opacity.combined(with: .move(edge: .bottom)))
        }
    }

    private func control(_ symbol: String, label: String, size: CGFloat = 13, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(ink.opacity(0.8))
        .accessibilityLabel(label)
    }

    /// "3:07", or with hours for long mixes and live streams ("1:02:07").
    static func time(_ seconds: Double) -> String {
        // Times can come from a web page: anything no track has shows as a dash, never a crash.
        guard seconds.isFinite, seconds < 10_000_000 else { return "–:––" }
        let s = max(0, Int(seconds.rounded()))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) }
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
