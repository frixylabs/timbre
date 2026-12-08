import SwiftUI
import TimbreDesign
import SonyHeadphonesKit
import TimbreRemoteKit

extension HeadphonesController {
    var isConnected: Bool { connectionState == .connected }
    var isBusy: Bool { connectionState == .searching || connectionState == .connecting || connectionState == .initializing }
    var statusText: String {
        switch connectionState {
        case .connected: "Connected to your Mac"
        case .connecting, .searching: "Connecting…"
        case .initializing: "Reading your headphones…"
        case .failed: needsPairing ? "No headphones paired" : "Connection needs attention"
        case .disconnected: "Looking for your headphones"
        }
    }
}

extension HeadphonesController {
    /// Noise-control rows to show: the headphones' own choices, or Sony's three
    /// (disabled) while nothing is connected yet.
    var listedNoiseModes: [NoiseControlMode] {
        noiseModes.isEmpty && brand == .sony ? [.noiseCancelling, .ambient, .off] : noiseModes
    }

    /// False for headphones whose noise control Timbre can't reach (AirPods), so the
    /// section is left out rather than shown disabled for good.
    var showsNoiseControl: Bool {
        !listedNoiseModes.isEmpty
    }

    /// Each mode under the name these headphones' maker uses.
    func title(for mode: NoiseControlMode) -> String {
        switch (mode, brand) {
        case (.noiseCancelling, .sony): "Noise cancelling"
        case (.noiseCancelling, .apple): "Noise Cancellation"
        case (.ambient, .sony): "Ambient sound"
        case (.ambient, .apple): "Transparency"
        case (.adaptive, _): "Adaptive"
        case (.off, .sony): "Normal"
        case (.off, .apple): "Off"
        }
    }

    func shortTitle(for mode: NoiseControlMode) -> String {
        switch (mode, brand) {
        case (.noiseCancelling, _): "Noise cancel"
        case (.ambient, .sony): "Ambient"
        case (.ambient, .apple): "Transparency"
        case (.adaptive, _): "Adaptive"
        case (.off, .sony): "Normal"
        case (.off, .apple): "Off"
        }
    }
}

extension NoiseControlMode {
    var symbol: String {
        switch self {
        case .noiseCancelling: "waveform"
        case .ambient: "ear"
        case .adaptive: "wand.and.sparkles"
        case .off: "headphones"
        }
    }
}

/// Noise cancelling / Ambient sound / Normal (or the AirPods' modes) as pillow rows,
/// following the headphones' reply.
struct ListeningModeList: View {
    var headphones: HeadphonesController
    var rowHeight: CGFloat = 46

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(spacing: rowHeight < 46 ? 6 : 8) {
                ForEach(headphones.listedNoiseModes, id: \.self) { mode in
                    let selected = headphones.isConnected && headphones.noiseMode == mode
                    PillowChoice(selected: selected, height: rowHeight) { headphones.setNoiseMode(mode) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: mode.symbol).scaledFont(15).frame(width: 22)
                            Text(headphones.title(for: mode)).scaledFont(13, .medium)
                            Spacer()
                            if selected { Image(systemName: "checkmark").scaledFont(11, .bold) }
                        }
                    }
                    .disabled(!headphones.isConnected || headphones.noiseMode == nil)
                }
            }
        }
    }
}

/// The listening modes side by side, as under the stage (and on the iPhone).
struct ListeningModeRow: View {
    var headphones: HeadphonesController

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(headphones.listedNoiseModes, id: \.self) { mode in
                    PillowChoice(selected: headphones.isConnected && headphones.noiseMode == mode, centered: true, height: 36) {
                        headphones.setNoiseMode(mode)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: mode.symbol).scaledFont(12).accessibilityHidden(true)
                            Text(headphones.shortTitle(for: mode)).scaledFont(11, .medium).lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                    .disabled(!headphones.isConnected || headphones.noiseMode == nil)
                    .accessibilityLabel(headphones.title(for: mode))
                }
            }
        }
    }
}

/// Volume and the listening mode, right under the stage: always at hand, whichever tab is open.
/// With no headphones paired (or a connection problem) it says so here too.
struct QuickSound: View {
    var headphones: HeadphonesController
    /// Playing through the Mac's own speakers (or anything that isn't supported headphones).
    var onMac: Bool

    var body: some View {
        VStack(spacing: 12) {
            if headphones.needsPairing && !headphones.isConnected && !onMac { PairingPrompt(compact: true) }
            VolumeControl(headphones: headphones, macVolume: onMac, compact: true)
            if headphones.showsNoiseControl && !onMac { ListeningModeRow(headphones: headphones) }
            if let error = headphones.lastError, !headphones.isConnected, !headphones.isBusy, !headphones.needsPairing, !onMac {
                VStack(spacing: 6) {
                    Text(error).scaledFont(11).foregroundStyle(.brown).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 14) {
                        Button("Try again") { headphones.autoConnect() }
                        Button("Reset connection") { headphones.resetConnection() }
                            .help("Reconnects the Bluetooth link to clear a stuck connection. Audio pauses for a few seconds.")
                    }
                    .scaledFont(11, .semibold).buttonStyle(.plain)
                }
            }
        }
    }
}

/// Buttons beside the stage that start YouTube Music (in Safari), Music or Spotify, the
/// same as the iPhone's. The one playing now is filled in.
struct PlayerShortcuts: View {
    var nowPlaying: NowPlaying
    /// In a row (the menu bar) rather than a column beside the stage.
    var horizontal = false

    var body: some View {
        if horizontal {
            HStack(spacing: 22) { buttons }
        } else {
            VStack(spacing: 16) { buttons }.frame(width: 64)
        }
    }

    private var buttons: some View {
        ForEach(NowPlaying.startablePlayers, id: \.self) { player in
            RoundShortcut(symbol: player.symbol, title: player.shortTitle,
                          current: nowPlaying.isPlaying && player.isSource(nowPlaying.sourceName),
                          accessibilityTitle: "Play \(player.title)", size: horizontal ? 36 : 46) {
                nowPlaying.start(player)
            }
            .help(player == .youTubeMusic ? "Plays YouTube Music in Safari, carrying on from what you played last."
                  : "Plays \(player.title), carrying on from what you played last.")
        }
    }
}

/// Headphone volume in Sony's 0–30 steps, shown as a percentage. Sent while dragging;
/// the final value is read back on release.
struct VolumeControl: View {
    var headphones: HeadphonesController
    /// The Mac's own output (its speakers): always the Mac's volume.
    var macVolume = false
    var showsLabel = true
    /// One line, as under the stage: icons, slider and percentage, no caption.
    var compact = false
    @State private var volume = 0.0
    @State private var editing = false
    private let ink = Palette.ink
    private let system = SystemVolume.shared
    private var usesMacVolume: Bool { macVolume || headphones.usesMacVolume }
    private var percentText: String {
        if usesMacVolume { return system.available ? "\(Int((system.level * 100).rounded()))%" : "—" }
        return headphones.isConnected && headphones.volume != nil ? "\(Int((volume / 30 * 100).rounded()))%" : "—"
    }

    var body: some View {
        VStack(spacing: 12) {
            if !compact {
                HStack {
                    SectionLabel(text: "VOLUME")
                    Spacer()
                    Text(percentText).scaledFont(12, .medium).monospacedDigit()
                }
            }
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill").scaledFont(compact ? 11 : 12)
                if usesMacVolume {
                    // No headphone volume command (XM5, AirPods): the Mac's Bluetooth volume is the headphones' volume.
                    Slider(value: Binding(get: { system.level }, set: { system.set($0) }), in: 0...1)
                        .tint(ink).disabled(!system.available)
                        .accessibilityLabel(macVolume ? "Volume" : "Headphone volume")
                } else {
                    Slider(value: Binding(get: { volume }, set: { value in
                        volume = value
                        headphones.setVolume(Int(value))
                    }), in: 0...30, step: 1) { isEditing in
                        editing = isEditing
                        if !isEditing { headphones.refreshVolume() }
                    }
                    .tint(ink).disabled(!headphones.isConnected || headphones.volume == nil)
                    .accessibilityLabel("Headphone volume")
                }
                Image(systemName: "speaker.wave.3.fill").scaledFont(compact ? 11 : 12)
                if compact {
                    Text(percentText).scaledFont(11, .medium).monospacedDigit().inkText(0.75)
                        .frame(width: 38, alignment: .trailing).accessibilityHidden(true)
                }
            }
            .controlSize(compact ? .small : .regular)
            .inkText(0.6)
            if !usesMacVolume && headphones.isConnected && headphones.volume == nil {
                Text("Waiting for headphone volume…").scaledFont(10).inkText(0.5)
            }
        }
        .onChange(of: headphones.volume, initial: true) { _, reported in
            if let reported, !editing { volume = Double(reported) }
        }
    }
}

/// Connection dot, status text and battery, shared by the window and the menu bar.
struct ConnectionBadge: View {
    var headphones: HeadphonesController
    /// The output's name while the Mac plays through its own speakers (or similar).
    var macOutput: String? = nil

    var body: some View {
        if let macOutput {
            HStack(spacing: 7) {
                Image(systemName: "laptopcomputer").scaledFont(11).inkText(0.7)
                Text(macOutput).scaledFont(12).lineLimit(1)
            }
        } else {
            headphonesStatus
        }
    }

    private var headphonesStatus: some View {
        HStack(spacing: 12) {
            if let battery = headphones.battery, headphones.isConnected {
                Label("\(battery.level)%", systemImage: battery.isCharging ? "battery.100.bolt" : "battery.100")
                    .scaledFont(12, .medium).monospacedDigit().inkText(0.7)
            }
            HStack(spacing: 7) {
                Circle().fill(headphones.isConnected ? Palette.connected : Palette.sand).frame(width: 6, height: 6)
                Text(headphones.statusText).scaledFont(12)
                if headphones.isBusy { ProgressView().controlSize(.mini) }
            }
        }
    }
}

enum PitchText {
    static func short(_ semitones: Double) -> String {
        guard abs(semitones) >= 0.01 else { return "0" }
        let value = semitones.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(semitones)) : String(format: "%.1f", semitones)
        return (semitones > 0 ? "+" : "") + value.replacingOccurrences(of: "-", with: "−")
    }
    static func long(_ semitones: Double) -> String {
        abs(semitones) < 0.01 ? "Original" : "\(short(semitones)) st"
    }
}

/// Shown when no supported headphones are paired: what Timbre needs, and a way to pair.
struct PairingPrompt: View {
    var compact = false
    private let ink = Palette.ink

    var body: some View {
        VStack(spacing: compact ? 8 : 12) {
            Image(systemName: "headphones")
                .font(.system(size: compact ? 16 : 22, weight: .medium)).foregroundStyle(.white)
                .frame(width: compact ? 36 : 48, height: compact ? 36 : 48).background(ink, in: Circle())
            Text("Pair your headphones").scaledFont(compact ? 13 : 15, .semibold)
            Text("Timbre works with Sony WH-1000XM6 and WH-1000XM5, and with AirPods. Put them in pairing mode, then choose them in Bluetooth settings. Timbre connects by itself.")
                .scaledFont(compact ? 10.5 : 11.5).inkText(0.65)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Open Bluetooth Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
            }
            .buttonStyle(.glassProminent).tint(ink).controlSize(compact ? .small : .regular)
        }
        .padding(compact ? 12 : 18)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
    }
}
