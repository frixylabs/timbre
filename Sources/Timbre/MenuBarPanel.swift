import SwiftUI
import TimbreDesign
import TimbreAudio
import SonyHeadphonesKit

/// The menu bar popup: battery, player shortcuts, volume, listening mode, effects and
/// spatial sound in a compact layout (as on the iPhone), plus a way into the full app.
struct MenuBarPanel: View {
    var headphones: HeadphonesController
    var playback: PlaybackMonitor
    @Bindable var reverb: ReverbEngine
    /// For the player shortcuts (none in promo mode's copy).
    var nowPlaying: NowPlaying? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var volume = 0.0
    @State private var editingVolume = false
    private let ink = Palette.ink
    /// Playing through the Mac's own speakers (or anything that isn't supported headphones).
    private var onMac: Bool { SoundOutput.isMac(playback) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if headphones.needsPairing && !headphones.isConnected && !onMac { PairingPrompt(compact: true) }
            if let nowPlaying, !NowPlaying.startablePlayers.isEmpty {
                PlayerShortcuts(nowPlaying: nowPlaying, horizontal: true).frame(maxWidth: .infinity)
            }
            volumeRow
            if headphones.showsNoiseControl && !onMac { modes }
            if let nowPlaying { NowPlayingBar(nowPlaying: nowPlaying) }
            reverbRows
            Rectangle().fill(ink.opacity(0.08)).frame(height: 1)
            HStack {
                Button {
                    StatusBarController.shared?.close()
                    if let open = StatusBarController.shared?.openMainWindow { open() } else { BackgroundMode.showMainWindow() }
                    NSApp.activate()
                    NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true }?.makeKeyAndOrderFront(nil)
                } label: { Label("Open Timbre", systemImage: "arrow.up.forward.app") }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).inkText(0.7)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.86), value: reverb.spatialEnabled)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: reverb.orbiting)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: nowPlaying?.track)
        .padding(12)
        .frame(width: 296)
        .foregroundStyle(ink)
        .background(Palette.canvas)
        .environment(\.colorScheme, .light)
        .onChange(of: headphones.volume, initial: true) { _, reported in
            if let reported, !editingVolume { volume = Double(reported) }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            let active = headphones.isConnected || onMac
            Image(systemName: onMac ? "laptopcomputer" : "headphones").font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 24)
                .background(active ? ink : ink.opacity(0.12), in: Circle())
                .foregroundStyle(active ? Color.white : ink)
            VStack(alignment: .leading, spacing: 0) {
                Text(onMac ? playback.outputName ?? "Mac speakers" : headphones.deviceName ?? headphones.productName)
                    .font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text(onMac ? "Playing on your Mac" : headphones.statusText).font(.system(size: 10)).inkText(0.55)
            }
            Spacer()
            if onMac {
                EmptyView()
            } else if let battery = headphones.battery, headphones.isConnected {
                Label("\(battery.level)%", systemImage: battery.isCharging ? "battery.100.bolt" : "battery.100")
                    .font(.system(size: 11, weight: .medium)).monospacedDigit().inkText(0.7)
            } else if headphones.isBusy {
                ProgressView().controlSize(.mini)
            } else if headphones.lastError != nil {
                Button("Reset") { headphones.resetConnection() }.font(.system(size: 10, weight: .semibold)).buttonStyle(.plain)
                    .help("Reconnects the Bluetooth link to clear a stuck connection. Audio pauses for a few seconds.")
            }
        }
    }

    /// Three small pillows side by side: icon over a short label.
    private var modes: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                ForEach(headphones.listedNoiseModes, id: \.self) { mode in
                    let selected = headphones.isConnected && headphones.noiseMode == mode
                    PillowChoice(selected: selected, centered: true, height: 46) { headphones.setNoiseMode(mode) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: mode.symbol).font(.system(size: 13))
                            Text(headphones.shortTitle(for: mode)).font(.system(size: 9.5, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .disabled(!headphones.isConnected || headphones.noiseMode == nil)
                    .help(headphones.title(for: mode))
                }
            }
        }
    }

    private var volumeRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.wave.2.fill").font(.system(size: 10)).inkText(0.55).frame(width: 16)
            if headphones.usesMacVolume || onMac {
                // XM5 and AirPods: the Mac's Bluetooth volume is the headphones' volume.
                Slider(value: Binding(get: { SystemVolume.shared.level }, set: { SystemVolume.shared.set($0) }), in: 0...1)
                    .controlSize(.small).tint(ink).disabled(!SystemVolume.shared.available)
                    .accessibilityLabel(onMac ? "Volume" : "Headphone volume")
            } else {
                Slider(value: Binding(get: { volume }, set: { value in
                    volume = value
                    headphones.setVolume(Int(value))
                }), in: 0...30, step: 1) { editing in
                    editingVolume = editing
                    if !editing { headphones.refreshVolume() }
                }
                .controlSize(.small).tint(ink)
                .disabled(!headphones.isConnected || headphones.volume == nil)
                .accessibilityLabel("Headphone volume")
            }
            Text(headphones.usesMacVolume || onMac
                 ? (SystemVolume.shared.available ? "\(Int((SystemVolume.shared.level * 100).rounded()))%" : "—")
                 : (headphones.isConnected && headphones.volume != nil ? "\(Int((volume / 30 * 100).rounded()))%" : "—"))
                .font(.system(size: 10, weight: .medium)).monospacedDigit().frame(width: 30, alignment: .trailing)
        }
    }

    private var reverbRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "building.columns.fill").font(.system(size: 10)).inkText(0.55).frame(width: 16)
                GlassEffectContainer(spacing: 4) {
                    HStack(spacing: 4) {
                        ForEach(ReverbPreset.allCases) { preset in
                            PillowChoice(selected: reverb.preset == preset, centered: true, height: 22) { reverb.preset = preset } label: {
                                Text(preset.label).font(.system(size: 10, weight: .medium))
                            }
                            .frame(width: 54)
                        }
                    }
                }
                Spacer()
            }
            HStack(spacing: 8) {
                Color.clear.frame(width: 16, height: 1)
                Slider(value: $reverb.amount, in: 0...1).controlSize(.small).tint(ink).accessibilityLabel("Reverb amount")
                Text(ReverbEngine.reverbText(reverb.amount))
                    .font(.system(size: 10, weight: .medium)).monospacedDigit().frame(width: 30, alignment: .trailing)
            }
            HStack(spacing: 8) {
                Image(systemName: "b.circle.fill").font(.system(size: 10)).inkText(0.55).frame(width: 16)
                    .help("Bass boost")
                Slider(value: $reverb.bass, in: 0...18, step: 1).controlSize(.small).tint(ink).accessibilityLabel("Bass boost")
                Text(reverb.bass < 0.1 ? "0" : "+\(Int(reverb.bass))")
                    .font(.system(size: 10, weight: .medium)).monospacedDigit().frame(width: 30, alignment: .trailing)
                    .onTapGesture(count: 2) { reverb.bass = 0 }
                    .help("Bass boost in dB. Double-click to reset")
            }
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 10)).inkText(0.55).frame(width: 16)
                Text("Spatial").font(.system(size: 11, weight: .medium))
                Spacer()
                Text(reverb.spatialEnabled ? (reverb.orbiting ? "Orbit" : SpatialMap.describe(reverb.spatialScene.azimuth)) : "Off")
                    .font(.system(size: 10)).inkText(0.55)
                Toggle("Spatial sound", isOn: $reverb.spatialEnabled).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(ink)
            }
            if reverb.spatialEnabled {
                VStack(spacing: 10) {
                    // Width beside the map, and orbit speed on the other side while orbiting, as in
                    // the window and on the iPhone.
                    HStack(spacing: 4) {
                        SideSlider(value: reverb.spatialScene.width, range: 20...170, step: 5, title: "WIDTH",
                                   text: "\(Int(reverb.spatialScene.width))°", high: "arrow.left.and.line.vertical.and.arrow.right",
                                   low: "arrow.right.and.line.vertical.and.arrow.left",
                                   help: "How far apart the left and right sides of the music are.") { reverb.spatialScene.width = $0 }
                            .frame(width: 40)
                        SpatialMap(scene: $reverb.spatialScene, active: true, reduceMotion: reduceMotion, orbit: reverb.orbit) {
                            reverb.orbiting = false
                        }
                        ZStack {
                            if reverb.orbiting {
                                SideSlider(value: 44 - reverb.orbitSeconds, range: 4...40, step: 1, title: "SPEED",
                                           text: "\(Int(reverb.orbitSeconds)) s", high: "hare.fill", low: "tortoise.fill",
                                           help: "How fast the sound circles around you.") { reverb.orbitSeconds = 44 - $0 }
                                    .accessibilityLabel("Orbit speed")
                                    .transition(.opacity.combined(with: .move(edge: .trailing)))
                            }
                        }
                        .frame(width: 40)
                    }
                    .frame(height: 200)
                    Text(reverb.orbiting ? "Orbiting around you"
                         : "\(SpatialMap.describe(reverb.spatialScene.azimuth)) · \(String(format: "%.1f", reverb.spatialScene.distance)) m")
                        .font(.system(size: 10, weight: .medium)).inkText(0.65)
                    SpatialPresetRow(reverb: reverb, height: 28)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let note = reverb.shortNote {
                Text(note).font(.system(size: 9.5)).inkText(0.5).padding(.leading, 24)
            }
        }
    }
}

extension ReverbEngine {
    /// One-line reason the reverb isn't running, when it isn't by choice.
    var shortNote: String? {
        switch status {
        case .noOutput: "Choose a sound output in Control Center."
        case .waitingForPermission: "Allow audio recording to use reverb."
        case .denied: "Allow in Privacy & Security → System Audio Recording."
        case .failed(let message): message
        case .off, .running: nil
        }
    }
}
