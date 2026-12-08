import AppIntents
import SwiftUI
import TimbreDesign
import TimbreRemoteKit
import WidgetKit

/// Turns the paired Mac's volume up or down by one step (as its volume keys do),
/// without opening the app: a quick encrypted visit to Timbre on the Mac.
struct MacVolumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Mac Volume"
    static let description = IntentDescription("Turns your Mac's volume up or down through Timbre.")

    /// Fraction of full volume: positive for up, negative for down.
    @Parameter(title: "Step") var step: Double

    init() { step = 1.0 / 16 }
    init(step: Double) { self.step = step }

    func perform() async throws -> some IntentResult {
        // Also after a failure, so the widget shows "Mac not reachable" instead of the old volume.
        defer { WidgetCenter.shared.reloadTimelines(ofKind: MacVolumeWidget.kind) }
        guard let mac = PairedMac.load() else { throw RemoteQuickError.notPaired }
        let step = self.step
        _ = try await RemoteQuick.visit(mac) { state in
            state.volume.map { .volume(min(1, max(0, $0 + step))) }
        }
        return .result()
    }
}

// MARK: - Control Center and Lock Screen

struct MacVolumeUpControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.timbre.remote.volume-up") {
            ControlWidgetButton(action: MacVolumeIntent(step: 1.0 / 16)) {
                Label("Mac Volume Up", systemImage: "speaker.wave.3.fill")
            }
        }
        .displayName("Mac Volume Up")
        .description("Turns up your Mac's volume through Timbre.")
    }
}

struct MacVolumeDownControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.timbre.remote.volume-down") {
            ControlWidgetButton(action: MacVolumeIntent(step: -1.0 / 16)) {
                Label("Mac Volume Down", systemImage: "speaker.wave.1.fill")
            }
        }
        .displayName("Mac Volume Down")
        .description("Turns down your Mac's volume through Timbre.")
    }
}

// MARK: - Home Screen and Lock Screen widget

struct MacVolumeEntry: TimelineEntry {
    let date: Date
    /// 0…1; nil when the Mac couldn't be reached.
    let volume: Double?
    let output: String?
    let paired: Bool
}

struct MacVolumeProvider: TimelineProvider {
    func placeholder(in context: Context) -> MacVolumeEntry {
        MacVolumeEntry(date: .now, volume: 0.5, output: "MacBook Pro Speakers", paired: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (MacVolumeEntry) -> Void) {
        if context.isPreview { return completion(placeholder(in: context)) }
        // WidgetKit's completion handlers may be called from any thread.
        nonisolated(unsafe) let completion = completion
        Task { @MainActor in completion(await Self.current()) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MacVolumeEntry>) -> Void) {
        nonisolated(unsafe) let completion = completion
        Task { @MainActor in
            // Refreshed after every button press; otherwise every 15 minutes or so.
            completion(Timeline(entries: [await Self.current()], policy: .after(.now.addingTimeInterval(15 * 60))))
        }
    }

    @MainActor private static func current() async -> MacVolumeEntry {
        guard let mac = PairedMac.load() else { return MacVolumeEntry(date: .now, volume: nil, output: nil, paired: false) }
        let state = try? await RemoteQuick.visit(mac, timeout: .seconds(4))
        return MacVolumeEntry(date: .now, volume: state?.volume, output: state?.output.name, paired: true)
    }
}

struct MacVolumeWidget: Widget {
    nonisolated static let kind = "app.timbre.remote.volume"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: MacVolumeProvider()) { entry in
            MacVolumeView(entry: entry).containerBackground(Palette.canvas, for: .widget)
        }
        .configurationDisplayName("Mac Volume")
        .description("Your Mac's volume, with buttons to change it.")
        .supportedFamilies([.systemSmall, .accessoryRectangular])
    }
}

struct MacVolumeView: View {
    let entry: MacVolumeEntry
    @Environment(\.widgetFamily) private var family
    private let ink = Palette.ink

    var body: some View {
        if family == .accessoryRectangular { lockScreen } else { home }
    }

    private var percent: String { entry.volume.map { "\(Int(($0 * 100).rounded()))%" } ?? "—" }

    private var status: String {
        guard entry.paired else { return "Pair in Timbre" }
        return entry.volume == nil ? "Mac not reachable" : entry.output ?? "Mac"
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: "waveform").font(.system(size: 10, weight: .semibold))
                Text("MAC VOLUME").font(.system(size: 9, weight: .semibold)).tracking(1.6)
            }
            .inkText(0.55)
            Text(percent).font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
            Text(status).font(.system(size: 10)).inkText(0.5).lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                step(-1.0 / 16, symbol: "minus")
                step(1.0 / 16, symbol: "plus")
            }
        }
        .foregroundStyle(ink)
    }

    private func step(_ amount: Double, symbol: String) -> some View {
        Button(intent: MacVolumeIntent(step: amount)) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .accessibilityLabel(amount > 0 ? "Mac volume up" : "Mac volume down")
        .buttonStyle(.plain)
        .background(Color.white.opacity(0.85), in: Capsule())
        .disabled(!entry.paired)
    }

    private var lockScreen: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Mac volume").font(.system(size: 12, weight: .semibold))
                Text(percent).font(.system(size: 20, weight: .semibold, design: .rounded)).monospacedDigit()
            }
            Spacer(minLength: 0)
            Button(intent: MacVolumeIntent(step: -1.0 / 16)) { Image(systemName: "minus") }.buttonStyle(.plain)
                .accessibilityLabel("Mac volume down")
            Button(intent: MacVolumeIntent(step: 1.0 / 16)) { Image(systemName: "plus") }.buttonStyle(.plain)
                .accessibilityLabel("Mac volume up")
        }
    }
}

@main
struct TimbreWidgets: WidgetBundle {
    var body: some Widget {
        MacVolumeWidget()
        MacVolumeUpControl()
        MacVolumeDownControl()
    }
}
