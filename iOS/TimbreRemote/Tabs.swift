import SwiftUI
import TimbreDesign
import TimbreRemoteKit

private let ink = Palette.ink

/// A binding that reads the Mac's value and sends changes as commands.
@MainActor
private func remote<Value>(_ client: RemoteClient, _ value: Value, _ command: @escaping (Value) -> RemoteCommand) -> Binding<Value> {
    Binding(get: { value }, set: { client.send(command($0)) })
}

// MARK: - Sound

/// Volume, and the headphones' listening mode when they have one: compact, under the picture.
struct QuickSound: View {
    var client: RemoteClient
    let state: RemoteState

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill").scaledFont(11).inkText(0.55).accessibilityHidden(true)
                if let volume = state.volume {
                    Slider(value: remote(client, volume) { .volume($0) }, in: 0...1)
                        .tint(ink).controlSize(.small)
                        .accessibilityLabel("Volume")
                        .accessibilityValue("\(Int((volume * 100).rounded())) percent")
                } else {
                    Text("Waiting for the volume…").scaledFont(11).inkText(0.5).frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: "speaker.wave.3.fill").scaledFont(11).inkText(0.55).accessibilityHidden(true)
                Text(state.volume.map { "\(Int(($0 * 100).rounded()))%" } ?? "")
                    .scaledFont(11, .medium).monospacedDigit().inkText(0.7)
                    .frame(width: 38, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            if let headphones = state.headphones, !headphones.noiseModes.isEmpty {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(headphones.noiseModes) { mode in
                            PillowChoice(selected: headphones.noiseMode == mode.id, centered: true, height: 38) {
                                client.send(.noiseMode(mode.id))
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: mode.symbol).scaledFont(12).accessibilityHidden(true)
                                    Text(mode.title).scaledFont(10.5, .medium).lineLimit(1).minimumScaleFactor(0.7)
                                }
                            }
                            .disabled(!headphones.connected || headphones.noiseMode == nil)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 6)
    }
}

// MARK: - Equalizer

struct EqualizerTab: View {
    var client: RemoteClient
    let equalizer: RemoteState.Equalizer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GlassEffectContainer(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(equalizer.presets) { preset in
                        PillowChoice(selected: equalizer.presetCode == preset.code, centered: true, height: 32) {
                            if preset.name == "Custom" { client.send(.equalizerBands(equalizer.bands)) } else { client.send(.equalizerPreset(preset.code)) }
                        } label: { Text(preset.name).scaledFont(11, .medium).lineLimit(1).minimumScaleFactor(0.8) }
                        .disabled(!equalizer.ready)
                    }
                }
            }
            HStack(spacing: 2) {
                ForEach(equalizer.bands.indices, id: \.self) { index in
                    VStack(spacing: 8) {
                        let gain = equalizer.bands[index]
                        let label = equalizer.bandLabels.indices.contains(index) ? equalizer.bandLabels[index] : "\(index + 1)"
                        Text(gain > 0 ? "+\(gain)" : "\(gain)").scaledFont(9, .medium).monospacedDigit()
                            .foregroundStyle(ink.opacity(gain == 0 ? 0.35 : 0.8))
                            .accessibilityHidden(true)
                        VerticalFader(value: gain, range: equalizer.minGain...equalizer.maxGain, enabled: equalizer.ready,
                                      label: "Band \(index + 1), \(label)") { new in
                            var bands = equalizer.bands
                            bands[index] = new
                            client.send(.equalizerBands(bands))
                        }
                        .frame(height: 112)
                        Text(equalizer.bandLabels.indices.contains(index) ? equalizer.bandLabels[index] : "")
                            .scaledFont(8).inkText(0.4).lineLimit(1).minimumScaleFactor(0.7)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            HStack {
                Text(equalizer.status).scaledFont(10).inkText(0.5)
                Spacer()
                Button("Reset to flat") { client.send(.equalizerBands(Array(repeating: 0, count: equalizer.bands.count))) }
                    .scaledFont(10, .medium).buttonStyle(.glass).controlSize(.small).disabled(!equalizer.ready)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
    }
}

/// An equalizer band: drag up or down; whole dB steps, with a tap of haptics on each.
struct VerticalFader: View {
    let value: Int
    let range: ClosedRange<Int>
    let enabled: Bool
    /// What VoiceOver calls the band ("Band 3, 125").
    var label = ""
    let onChange: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let span = Double(range.upperBound - range.lowerBound)
            let fraction = Double(value - range.lowerBound) / max(1, span)
            let zero = Double(-range.lowerBound) / max(1, span)
            let height = geo.size.height
            ZStack(alignment: .bottom) {
                Capsule().fill(ink.opacity(0.08)).frame(width: 4)
                // Filled from 0 dB to the value.
                Capsule().fill(ink.opacity(enabled ? 0.85 : 0.3)).frame(width: 4, height: abs(fraction - zero) * height)
                    .offset(y: -min(fraction, zero) * height)
                Circle().fill(.white).frame(width: 20, height: 20)
                    .shadow(color: ink.opacity(0.25), radius: 2, y: 1)
                    .offset(y: -fraction * height + 10)
            }
            .frame(width: geo.size.width, height: height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled else { return }
                let f = 1 - min(1, max(0, drag.location.y / height))
                let new = range.lowerBound + Int((f * span).rounded())
                if new != value { onChange(new) }
            })
            .sensoryFeedback(.selection, trigger: value)
        }
        .opacity(enabled ? 1 : 0.5)
        // VoiceOver: swipe up or down to change the band a decibel at a time.
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(value > 0 ? "+" : "")\(value) dB")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: if value < range.upperBound { onChange(value + 1) }
            case .decrement: if value > range.lowerBound { onChange(value - 1) }
            @unknown default: break
            }
        }
    }
}

// MARK: - Effects

struct EffectsTab: View {
    var client: RemoteClient
    let state: RemoteState

    var body: some View {
        let effects = state.effects
        VStack(alignment: .leading, spacing: 10) {
            EffectSlider(title: "BASS", value: remote(client, effects.bass) { .bass($0.rounded()) }, range: 0...18, step: 1,
                         text: effects.bass < 0.1 ? "Off" : "+\(Int(effects.bass)) dB", help: "", low: "speaker.fill", high: "b.circle.fill", reset: 0)
            Divider().opacity(0.5)
            VStack(alignment: .leading, spacing: 10) {
                EffectSlider(title: "REVERB", value: remote(client, effects.reverb) { .reverb($0) }, range: 0...1, step: nil,
                             text: effects.reverb < 0.01 ? "Off" : "\(Int((effects.reverb * 100).rounded()))%", help: "",
                             low: "person.fill", high: "building.columns.fill", reset: 0,
                             accessory: AnyView(engineMenu(effects.reverbEngine)))
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(["room", "hall"], id: \.self) { preset in
                            PillowChoice(selected: effects.reverbPreset == preset, centered: true, height: 34) {
                                client.send(.reverbPreset(preset))
                            } label: { Text(preset.capitalized).scaledFont(12, .medium) }
                        }
                    }
                }
            }
            Divider().opacity(0.5)
            EffectSlider(title: "PITCH", value: remote(client, effects.pitch) { .pitch(($0 * 2).rounded() / 2) }, range: -6...6, step: 0.5,
                         text: pitchText(effects.pitch), help: "", low: "arrow.down", high: "arrow.up", reset: 0)
            if abs(effects.pitch) >= 0.01 {
                HStack {
                    Text("Natural voice").scaledFont(11, .medium).inkText(0.75)
                    Spacer()
                    Toggle("Natural voice", isOn: remote(client, effects.pitchKeepsVoice) { .pitchKeepsVoice($0) })
                        .labelsHidden().tint(ink)
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
    }

    private func engineMenu(_ engine: String) -> some View {
        Menu {
            Picker("Reverb engine", selection: remote(client, engine) { .reverbEngine($0) }) {
                Text("Convolution — real and modelled spaces").tag("convolution")
                Text("Classic — the original, smooth and dense").tag("algorithmic")
            }
        } label: {
            HStack(spacing: 3) {
                Text(engine == "algorithmic" ? "Classic" : "Convolution").scaledFont(10, .medium)
                Image(systemName: "chevron.up.chevron.down").scaledFont(7, .semibold)
            }
            .inkText(0.7)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(ink.opacity(0.06), in: Capsule())
        }
    }

    private func pitchText(_ semitones: Double) -> String {
        guard abs(semitones) >= 0.01 else { return "Original" }
        let value = semitones.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(semitones)) : String(format: "%.1f", semitones)
        return (semitones > 0 ? "+" : "") + value.replacingOccurrences(of: "-", with: "−") + " st"
    }
}

// MARK: - Spatial

struct SpatialTab: View {
    var client: RemoteClient
    let spatial: RemoteState.Spatial
    @Binding var placing: Bool
    /// A preset or Orbit just tapped, shown at once while the Mac's answer is on its way (it
    /// moves the sound too, so waiting for the round trip felt like lag).
    @State private var pending: Pending?

    private enum Pending: Equatable {
        case preset(String)
        case orbit(Bool)
    }

    /// The Mac's state with the tap applied.
    private var shown: RemoteState.Spatial {
        var shown = spatial
        switch pending {
        case .preset(let id)?:
            if let preset = RemoteSpatialPreset.all.first(where: { $0.id == id }) {
                shown.enabled = true
                shown.orbiting = false
                shown.azimuth = preset.azimuth
                shown.distance = preset.distance
                shown.width = preset.width
            }
        case .orbit(let on)?:
            shown.orbiting = on
            if on { shown.enabled = true }
        case nil: break
        }
        return shown
    }

    /// True once the Mac's state shows what was tapped.
    private func confirms(_ state: RemoteState.Spatial) -> Bool {
        switch pending {
        case .preset(let id)?: RemoteSpatialPreset.all.first { $0.id == id }?.isCurrent(state) ?? true
        case .orbit(let on)?: state.orbiting == on
        case nil: true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel(text: "SPATIAL SOUND")
                Spacer()
                Toggle("Spatial sound", isOn: remote(client, shown.enabled) { .spatialEnabled($0) }).labelsHidden().tint(ink)
            }
            // Width on one side of the map, orbit speed on the other while orbiting; neither while
            // spatial sound is off. The columns keep their room so the map stays centred.
            HStack(spacing: 4) {
                ZStack {
                    if shown.enabled {
                        SideSlider(value: shown.width, range: 20...170, step: 5, title: "WIDTH",
                                   text: "\(Int(shown.width))°", high: "arrow.left.and.line.vertical.and.arrow.right",
                                   low: "arrow.right.and.line.vertical.and.arrow.left", dragging: $placing) {
                            client.send(.spatialWidth($0))
                        }
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .frame(width: 48)
                SpatialPad(spatial: shown, placing: $placing) { azimuth, distance in client.send(.spatialPosition(azimuth: azimuth, distance: distance)) }
                ZStack {
                    if shown.enabled && shown.orbiting {
                        SideSlider(value: 44 - shown.orbitSeconds, range: 4...40, step: 1, title: "SPEED",
                                   text: "\(Int(shown.orbitSeconds)) s", high: "hare.fill", low: "tortoise.fill", dragging: $placing) {
                            client.send(.orbitSeconds(44 - $0))
                        }
                        .accessibilityLabel("Orbit speed")
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                }
                .frame(width: 48)
            }
            .frame(height: 204)
            .animation(.easeInOut(duration: 0.25), value: shown.enabled)
            .animation(.easeInOut(duration: 0.25), value: shown.orbiting)
            Text(shown.orbiting ? "Orbiting around you" : "\(Self.describe(shown.azimuth)) · \(String(format: "%.1f", shown.distance)) m")
                .scaledFont(11, .medium).inkText(0.7).frame(maxWidth: .infinity)
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(RemoteSpatialPreset.all) { preset in
                        PillowChoice(selected: preset.isCurrent(shown), centered: true, height: 32) {
                            pending = .preset(preset.id)
                            client.send(.spatialPreset(preset.id))
                        } label: {
                            Text(preset.title).scaledFont(11, .medium).lineLimit(1).minimumScaleFactor(0.75)
                        }
                    }
                    PillowChoice(selected: shown.orbiting, centered: true, height: 32) {
                        let on = !shown.orbiting
                        pending = .orbit(on)
                        client.send(.orbiting(on))
                    } label: {
                        Text("Orbit").scaledFont(11, .medium)
                    }
                }
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .onChange(of: spatial) { _, state in if confirms(state) { pending = nil } }
        // If the Mac never answers (connection lost), show its state again.
        .task(id: pending) {
            guard pending != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { pending = nil }
        }
    }

    static func describe(_ azimuth: Double) -> String {
        let names = ["Front", "Front right", "Right", "Behind right", "Behind", "Behind left", "Left", "Front left"]
        guard azimuth.isFinite else { return names[0] }
        let degrees = ((azimuth + 22.5).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int(degrees / 45) % 8]
    }
}

/// The listener from above, drawn like the Mac's map: drag the music (the note) to place it
/// around them, or tap anywhere on the map. The two dots are the virtual speakers, spread
/// to the width; ripples run from the music toward the head while spatial sound is on.
/// While orbiting, the music circles at the Mac's speed.
struct SpatialPad: View {
    let spatial: RemoteState.Spatial
    @Binding var placing: Bool
    let onMove: (Double, Double) -> Void
    private static let maxDistance = 8.0, minDistance = 0.6
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = side / 2 - 10
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            TimelineView(.animation(paused: !spatial.orbiting || !spatial.enabled)) { context in
                let azimuth = spatial.orbiting
                    ? (spatial.azimuth + context.date.timeIntervalSince(orbitStart) / spatial.orbitSeconds * 360).truncatingRemainder(dividingBy: 360)
                    : spatial.azimuth
                let point = Self.point(azimuth: azimuth, distance: spatial.distance, center: center, radius: radius)
                ZStack {
                    field(radius: radius).position(center)
                    // The virtual speakers: the music's left and right, spread to the width.
                    ForEach([-1.0, 1.0], id: \.self) { side in
                        Circle().fill(ink.opacity(spatial.enabled ? 0.25 : 0.12)).frame(width: 7, height: 7)
                            .position(Self.point(azimuth: azimuth + side * spatial.width / 2, distance: spatial.distance,
                                                 center: center, radius: radius))
                    }
                    if spatial.enabled && !reduceMotion {
                        // Kept inside the map, like the Mac's.
                        Ripples(from: point, to: center).allowsHitTesting(false)
                            .mask(Circle().frame(width: radius * 2, height: radius * 2).position(center))
                    }
                    head.position(center)
                    orb
                        .position(point)
                        // Grab the music and drag it. Only the note takes the drag, so a swipe
                        // elsewhere on the map scrolls the page instead of moving the sound.
                        .highPriorityGesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("pad"))
                            .onChanged { drag in
                                if !placing { placing = true }
                                place(drag.location, center: center, radius: radius)
                            }
                            .onEnded { _ in placing = false })
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .coordinateSpace(.named("pad"))
            }
            .contentShape(Circle())
            .simultaneousGesture(SpatialTapGesture().onEnded { place($0.location, center: center, radius: radius) })
        }
        .onChange(of: spatial.azimuth) { _, _ in orbitStart = Date() }
        .onChange(of: spatial.orbiting) { _, _ in orbitStart = Date() }
        .accessibilityElement()
        .accessibilityLabel("Sound position")
        .accessibilityValue("\(SpatialTab.describe(spatial.azimuth)), \(String(format: "%.1f", spatial.distance)) metres")
        .accessibilityAdjustableAction { direction in
            let step: Double = direction == .increment ? 45 : -45
            onMove(((spatial.azimuth + step).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360), spatial.distance)
        }
    }

    private func field(radius: CGFloat) -> some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color.white.opacity(0.9), Palette.sand.opacity(spatial.enabled ? 0.22 : 0.12)],
                                         center: .center, startRadius: 0, endRadius: radius))
            ForEach([1.0, 3.0, 8.0], id: \.self) { metres in
                let r = radius * Self.mapRadius(metres)
                Circle().strokeBorder(ink.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: metres == Self.maxDistance ? [] : [3, 4]))
                    .frame(width: r * 2, height: r * 2)
                Text("\(Int(metres)) m").scaledFont(7, .medium).inkText(0.3)
                    .offset(x: r * 0.71 + 8, y: -r * 0.71 - 4)
            }
            Path { path in
                path.move(to: CGPoint(x: radius, y: 8)); path.addLine(to: CGPoint(x: radius, y: radius * 2 - 8))
                path.move(to: CGPoint(x: 8, y: radius)); path.addLine(to: CGPoint(x: radius * 2 - 8, y: radius))
            }
            .stroke(ink.opacity(0.05), lineWidth: 1)
            VStack { caption("FRONT"); Spacer(); caption("BEHIND") }.padding(.vertical, 10)
            HStack { caption("L"); Spacer(); caption("R") }.padding(.horizontal, 12)
        }
        .frame(width: radius * 2, height: radius * 2)
    }

    /// The music, as on the Mac: a dark disc with a note in a soft glow. Big enough for a finger.
    private var orb: some View {
        ZStack {
            Circle().fill(Palette.sand.opacity(spatial.enabled ? 0.45 : 0.2)).frame(width: 44, height: 44).blur(radius: 7)
            Circle().fill(spatial.enabled ? ink : ink.opacity(0.4)).frame(width: 24, height: 24)
            Image(systemName: "music.note").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: 48, height: 48)
        .contentShape(Circle())
    }

    private func place(_ location: CGPoint, center: CGPoint, radius: CGFloat) {
        let dx = location.x - center.x, dy = location.y - center.y
        var azimuth = atan2(dx, -dy) * 180 / .pi
        if azimuth < 0 { azimuth += 360 }
        let fraction = Double(hypot(dx, dy) / radius)
        onMove(azimuth, min(Self.maxDistance, max(Self.minDistance, Self.maxDistance * fraction * fraction)))
    }

    /// The orbit is drawn from the clock; the Mac's azimuth is where it was when the state arrived.
    @State private var orbitStart = Date()

    private func caption(_ text: String) -> some View {
        Text(text).scaledFont(8, .semibold).tracking(1.4).inkText(0.3)
    }

    private var head: some View {
        ZStack {
            Ellipse().fill(Palette.sand).frame(width: 9, height: 15).offset(x: -17)
            Ellipse().fill(Palette.sand).frame(width: 9, height: 15).offset(x: 17)
            Ellipse().fill(LinearGradient(colors: [Color(red: 0.36, green: 0.30, blue: 0.25), ink], startPoint: .top, endPoint: .bottom))
                .frame(width: 32, height: 38)
            Capsule().fill(ink).frame(width: 9, height: 10).offset(y: 20)
        }
        .shadow(color: ink.opacity(0.2), radius: 4, y: 2)
    }

    static func mapRadius(_ metres: Double) -> CGFloat { CGFloat((metres / maxDistance).squareRoot()) }

    static func point(azimuth: Double, distance: Double, center: CGPoint, radius: CGFloat) -> CGPoint {
        let r = radius * mapRadius(distance)
        let a = azimuth * .pi / 180
        return CGPoint(x: center.x + r * sin(a), y: center.y - r * cos(a))
    }
}

/// Three rings leave the music every 2.2 s and fade as they reach the listener, as on the Mac.
private struct Ripples: View {
    let from: CGPoint
    let to: CGPoint
    @State private var phase = false

    var body: some View {
        let reach = hypot(from.x - to.x, from.y - to.y) + 14
        ZStack {
            ForEach(0..<3, id: \.self) { ring in
                let r = phase ? 10 + reach : 10
                Circle()
                    .stroke(Color(red: 0.55, green: 0.42, blue: 0.27).opacity(0.45), lineWidth: 1.4)
                    .frame(width: r * 2, height: r * 2)
                    .opacity(phase ? 0 : 1)
                    .position(from)
                    .animation(.linear(duration: 2.2).repeatForever(autoreverses: false).delay(Double(ring) * 2.2 / 3), value: phase)
            }
        }
        .onAppear { phase = true }
    }
}
