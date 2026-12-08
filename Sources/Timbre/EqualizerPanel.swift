import SwiftUI
import TimbreDesign
import SonyHeadphonesKit

struct EqualizerPanel: View {
    var headphones: HeadphonesController
    /// The headphones' own equalizer (Sony) or Timbre's on the Mac.
    var source: any EqualizerSource
    @State private var bands = Array(repeating: 0.0, count: 10)
    @State private var editingBand: Int?
    private let ink = Palette.ink
    @Environment(\.uiScale) private var scale
    private var ready: Bool { source.equalizerReady }
    private var layout: EqualizerLayout { source.equalizerLayout }
    private var isHeadphones: Bool { source === headphones }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isHeadphones, let mode = headphones.listeningMode, mode != .standard, headphones.connectionState == .connected {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle").scaledFont(13)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Sony’s \(mode.label) mode is on, which bypasses the equalizer.")
                            .scaledFont(11).fixedSize(horizontal: false, vertical: true)
                        Button("Turn it off") { headphones.turnOffListeningEffects() }
                            .scaledFont(11, .semibold).buttonStyle(.plain)
                    }
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
            }
            GlassEffectContainer(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(layout.presets) { preset in
                        PillowChoice(selected: source.equalizer?.presetCode == preset.rawValue, centered: true, height: 34) {
                            if preset == .custom {
                                source.setEqualizerBands(bands.map { Int($0) })
                                source.refreshEqualizer()
                            } else { source.setEqualizerPreset(preset) }
                        } label: {
                            Text(preset.label).scaledFont(12, .medium)
                        }
                        .disabled(!ready)
                        .accessibilityLabel("\(preset.label) equalizer preset")
                    }
                }
            }
            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(0..<bands.count, id: \.self) { index in
                        VStack(spacing: 9) {
                            Text(bands[index] > 0 ? "+\(Int(bands[index]))" : "\(Int(bands[index]))")
                                .scaledFont(10, .medium).monospacedDigit()
                                .foregroundStyle(ink.opacity(bands[index] == 0 ? 0.35 : 0.8))
                            EqualizerFader(value: bands[index], range: layout.gainRange, isEnabled: ready,
                                           label: "Equalizer band \(index + 1)", onChange: { value in
                                bands[index] = value
                                source.setEqualizerBands(bands.map { Int($0) })
                            }, onEditingChanged: { editing in
                                editingBand = editing ? index : nil
                                if !editing { source.refreshEqualizer() }
                            })
                            .frame(width: 20, height: 118 * scale)
                            Text(layout.bandLabels.indices.contains(index) ? layout.bandLabels[index] : "").scaledFont(9).inkText(0.35)
                        }.frame(maxWidth: .infinity)
                    }
                }
                HStack {
                    Text("LOW")
                    Spacer()
                    Text("MID")
                    Spacer()
                    Text("HIGH")
                }.scaledFont(8, .medium).tracking(1.2).inkText(0.4)
            }
            Rectangle().fill(ink.opacity(0.08)).frame(height: 1)
            HStack {
                Text(status).scaledFont(10).inkText(0.5)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Reset to flat") {
                    bands = Array(repeating: 0, count: layout.bandCount)
                    source.setEqualizerBands(Array(repeating: 0, count: layout.bandCount))
                    source.refreshEqualizer()
                }.scaledFont(10, .medium).buttonStyle(.glass).controlSize(.small).disabled(!ready)
            }
        }.padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity)
            .foregroundStyle(ink)
            .onAppear { update(source.equalizer) }
            .onChange(of: layout) { _, _ in update(source.equalizer) }
            .onChange(of: source.equalizer) { _, state in if editingBand == nil { update(state) } }
    }
    private var status: String { source.equalizerStatus }
    private func update(_ state: EqualizerState?) {
        if let state, state.bands.count == layout.bandCount { bands = state.bands.map { Double(max(layout.gainRange.lowerBound, min(layout.gainRange.upperBound, $0))) } }
        else { bands = Array(repeating: 0, count: layout.bandCount) }
    }
}
