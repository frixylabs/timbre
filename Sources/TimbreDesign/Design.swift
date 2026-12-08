import SwiftUI

// Timbre's look, shared by the Mac app and the iPhone remote: the cream canvas,
// glass tabs and pillow-shaped choices, captions and effect sliders.

extension EnvironmentValues {
    /// Grows the control panel's text and controls when the window is wide.
    @Entry public var uiScale: CGFloat = 1
}

private struct ScaledFont: ViewModifier {
    @Environment(\.uiScale) private var scale
    #if os(iOS)
    /// The reader's text size (Dynamic Type): 1 at the default size.
    @ScaledMetric(relativeTo: .body) private var textSize: CGFloat = 1
    #else
    private let textSize: CGFloat = 1
    #endif
    let size: CGFloat
    let weight: Font.Weight
    var design: Font.Design = .default
    var followsUIScale = true
    func body(content: Content) -> some View {
        content.font(.system(size: size * (followsUIScale ? scale : 1) * textSize, weight: weight, design: design))
    }
}

private struct ScaledHeight: ViewModifier {
    @Environment(\.uiScale) private var scale
    let height: CGFloat
    func body(content: Content) -> some View { content.frame(height: height * scale) }
}

extension View {
    /// A fixed height that follows the panel's `uiScale`.
    public func scaledHeight(_ height: CGFloat) -> some View { modifier(ScaledHeight(height: height)) }

    /// A system font that follows the panel's `uiScale` and, on iPhone, the reader's text size.
    public func scaledFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View {
        modifier(ScaledFont(size: size, weight: weight))
    }

    /// A system font of `size` at the default text size that grows with Dynamic Type on iPhone
    /// (and ignores `uiScale`).
    public func textFont(_ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledFont(size: size, weight: weight, design: design, followsUIScale: false))
    }
}

private struct InkText: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    let opacity: Double
    func body(content: Content) -> some View {
        // Faint captions are part of Timbre's look; with Increase Contrast on, they're dark
        // enough to read (at least 4.5:1 on the canvas).
        content.foregroundStyle(Palette.ink.opacity(contrast == .increased ? max(opacity, 0.85) : opacity))
    }
}

extension View {
    /// Ink at `opacity` for secondary text, darker when the reader turns on Increase Contrast.
    public func inkText(_ opacity: Double) -> some View { modifier(InkText(opacity: opacity)) }
}

public enum Palette {
    public static let ink = Color(red: 0.19, green: 0.18, blue: 0.16)
    public static let sand = Color(red: 0.78, green: 0.71, blue: 0.60)
    public static let canvas = Color(red: 0.96, green: 0.95, blue: 0.92)
    public static let connected = Color(red: 0.33, green: 0.53, blue: 0.38)
}

/// Small uppercase section caption.
public struct SectionLabel: View {
    let text: String
    public init(text: String) { self.text = text }
    public var body: some View {
        Text(text).scaledFont(9, .semibold).tracking(1.8).inkText(0.45)
    }
}

/// A tab that `GlassTabs` can show.
public protocol GlassTab: Hashable, Identifiable, CaseIterable where AllCases: RandomAccessCollection {
    var title: String { get }
}

/// Tab switcher on a glass track. The selected pill slides between tabs,
/// and hovering a tab lifts it with a soft glow.
public struct GlassTabs<Tab: GlassTab>: View {
    @Binding var selection: Tab
    let reduceMotion: Bool
    @Namespace private var pill
    @State private var hovered: Tab?
    @Environment(\.uiScale) private var scale

    public init(selection: Binding<Tab>, reduceMotion: Bool) {
        _selection = selection
        self.reduceMotion = reduceMotion
    }

    public var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(Tab.allCases), id: \.self) { tab($0) }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.82), value: selection)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
    }

    private func tab(_ item: Tab) -> some View {
        let selected = selection == item
        let isHovered = hovered == item
        return Button { selection = item } label: {
            Text(item.title).scaledFont(11, .medium).lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity).padding(.vertical, 8 * scale)
                .foregroundStyle(selected ? Color.white : Palette.ink.opacity(0.8))
                .background {
                    if selected {
                        Capsule().fill(Palette.ink).matchedGeometryEffect(id: "pill", in: pill)
                            .shadow(color: Palette.ink.opacity(isHovered ? 0.35 : 0.18), radius: isHovered ? 8 : 4, y: 2)
                    } else if isHovered {
                        Capsule().fill(Color.white.opacity(0.6))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.9), lineWidth: 1))
                            .shadow(color: Palette.sand.opacity(0.35), radius: 7, y: 2)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hovered = item } else if hovered == item { hovered = nil }
        }
        .accessibilityValue(selected ? "Selected" : "Not selected")
    }
}

/// A soft, pillow-shaped glass row: rounded enough to feel cushioned, square enough to read as a row.
public struct PillowChoice<Label: View>: View {
    let selected: Bool
    var centered = false
    var height: CGFloat = 46
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.uiScale) private var scale
    private let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)

    public init(selected: Bool, centered: Bool = false, height: CGFloat = 46, action: @escaping () -> Void,
                @ViewBuilder label: @escaping () -> Label) {
        self.selected = selected
        self.centered = centered
        self.height = height
        self.action = action
        self.label = label
    }

    public var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, centered ? 8 : 16)
                .frame(maxWidth: .infinity, minHeight: height * scale, alignment: centered ? .center : .leading)
                .foregroundStyle(selected ? Color.white : Palette.ink.opacity(isEnabled ? 0.8 : 0.4))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .glassEffect(selected ? .regular.tint(Palette.ink).interactive() : .regular.interactive(), in: shape)
        .shadow(color: (selected ? Palette.ink : Palette.sand).opacity(hovering && isEnabled ? 0.3 : 0), radius: 8, y: 2)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityValue(selected ? "Selected" : "Not selected")
    }
}

/// A labelled effect slider. Double-click the value to reset it.
public struct EffectSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double?
    let text: String
    let help: String
    let low: String
    let high: String
    let reset: Double
    /// A small control shown next to the title, such as the reverb engine menu.
    var accessory: AnyView? = nil

    public init(title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double?, text: String,
                help: String, low: String, high: String, reset: Double, accessory: AnyView? = nil) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.text = text
        self.help = help
        self.low = low
        self.high = high
        self.reset = reset
        self.accessory = accessory
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                SectionLabel(text: title).help(help)
                if let accessory { accessory }
                Spacer()
                Text(text).scaledFont(11, .medium).monospacedDigit()
                    .onTapGesture(count: 2) { value = reset }
                    .help("Double-click to reset")
            }
            HStack(spacing: 10) {
                Image(systemName: low).scaledFont(10)
                Group {
                    if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
                }
                .tint(Palette.ink).controlSize(.small)
                .accessibilityLabel(title.capitalized).accessibilityValue(text)
                Image(systemName: high).scaledFont(10)
            }
            .inkText(0.55)
        }
    }
}

/// A vertical slider beside the spatial map, drawn like the equalizer's faders: its name and
/// value on top, an icon at each end. While it's dragged, `dragging` is true (on iPhone the
/// page mustn't scroll then).
public struct SideSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let title: String
    let text: String
    let high: String
    let low: String
    var help: String
    @Binding var dragging: Bool
    let onChange: (Double) -> Void

    public init(value: Double, range: ClosedRange<Double>, step: Double, title: String, text: String, high: String, low: String,
                help: String = "", dragging: Binding<Bool> = .constant(false), onChange: @escaping (Double) -> Void) {
        self.value = value
        self.range = range
        self.step = step
        self.title = title
        self.text = text
        self.high = high
        self.low = low
        self.help = help
        self._dragging = dragging
        self.onChange = onChange
    }

    public var body: some View {
        VStack(spacing: 6) {
            Text(title).scaledFont(7.5, .semibold).tracking(1).inkText(0.45)
            Text(text).scaledFont(10, .medium).monospacedDigit().inkText(0.75)
            Image(systemName: high).scaledFont(10).inkText(0.5).accessibilityHidden(true)
            GeometryReader { geo in
                let height = geo.size.height
                let fraction = (min(range.upperBound, max(range.lowerBound, value)) - range.lowerBound) / (range.upperBound - range.lowerBound)
                ZStack(alignment: .bottom) {
                    Capsule().fill(Palette.ink.opacity(0.08)).frame(width: 4)
                    Capsule().fill(Palette.ink.opacity(0.85)).frame(width: 4, height: fraction * height)
                    Circle().fill(.white).frame(width: 22, height: 22)
                        .shadow(color: Palette.ink.opacity(0.25), radius: 2, y: 1)
                        .offset(y: -fraction * height + 11)
                }
                .frame(width: geo.size.width, height: height)
                .contentShape(Rectangle())
                .highPriorityGesture(DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging { dragging = true }
                        let f = 1 - min(1, max(0, drag.location.y / height))
                        let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
                        let new = (raw / step).rounded() * step
                        if new != value { onChange(new) }
                    }
                    .onEnded { _ in dragging = false })
                .sensoryFeedback(.selection, trigger: value)
            }
            .padding(.vertical, 11)
            Image(systemName: low).scaledFont(10).inkText(0.5).accessibilityHidden(true)
        }
        .help(help)
        .accessibilityElement()
        .accessibilityLabel(title.capitalized)
        .accessibilityValue(text)
        .accessibilityAdjustableAction { direction in
            let new = direction == .increment ? min(range.upperBound, value + step) : max(range.lowerBound, value - step)
            if new != value { onChange(new) }
        }
    }
}

/// A round glass button with a caption, filled in while what it starts is playing: the
/// shortcuts that start YouTube Music, Music or Spotify on the Mac.
public struct RoundShortcut: View {
    let symbol: String
    let title: String
    let current: Bool
    let accessibilityTitle: String
    /// The circle's diameter.
    let size: CGFloat
    let action: () -> Void

    public init(symbol: String, title: String, current: Bool, accessibilityTitle: String, size: CGFloat = 46,
                action: @escaping () -> Void) {
        self.symbol = symbol
        self.title = title
        self.current = current
        self.accessibilityTitle = accessibilityTitle
        self.size = size
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.37, weight: .semibold))
                    .foregroundStyle(current ? Color.white : Palette.ink)
                    .frame(width: size, height: size)
                    .background(Circle().fill(current ? Palette.ink : Color.clear))
                    .glassEffect(.regular, in: .circle)
                Text(title).textFont(9, .medium).inkText(0.7).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}
