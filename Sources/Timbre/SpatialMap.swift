import AppKit
import QuartzCore
import SwiftUI
import TimbreDesign
import TimbreAudio

/// A top-down map of the listener in a field: drag the glowing source to choose
/// where the music comes from (direction) and how far away it is (distance).
/// Ripples travel from the source toward the head while spatial sound is on.
/// The ripples and the orbit are played by Core Animation (`MapMotion`), so the
/// map costs nothing per frame while they move.
struct SpatialMap: View {
    @Binding var scene: SpatialScene
    let active: Bool
    let reduceMotion: Bool
    /// An orbit in progress; the map follows it from the clock rather than from
    /// constant scene updates.
    var orbit: Orbit? = nil
    /// Called when the user takes over, e.g. to stop an orbit.
    var onManualChange: () -> Void = {}

    nonisolated static let maxDistance = 8.0
    /// Distances marked by the rings.
    static let rings: [Double] = [1, 3, 8]
    nonisolated static let minDistance = 0.6
    private let ink = Palette.ink
    @Environment(\.uiScale) private var uiScale

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let radius = side / 2 - 10
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let motion = MapMotionState(scene: scene, orbit: orbit, active: active,
                                        rippling: active && !reduceMotion, uiScale: uiScale)
            ZStack {
                field(radius: radius).position(center)
                MapMotion(part: .under, state: motion).frame(width: geo.size.width, height: geo.size.height)
                head.position(center)
                MapMotion(part: .orb, state: motion).frame(width: geo.size.width, height: geo.size.height)
            }
            .contentShape(Circle().size(width: side, height: side).offset(x: center.x - side / 2, y: center.y - side / 2))
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                onManualChange()
                move(to: value.location, center: center, radius: radius)
            })
            .onTapGesture(count: 2) { onManualChange(); scene = .studio }
        }
        .accessibilityElement()
        .accessibilityLabel("Sound position")
        .accessibilityValue("\(Self.describe(scene.azimuth)), \(String(format: "%.1f", scene.distance)) metres")
        .accessibilityAdjustableAction { direction in
            onManualChange()
            scene.azimuth = (scene.azimuth + (direction == .increment ? 15 : -15) + 360).truncatingRemainder(dividingBy: 360)
        }
    }

    private func field(radius: CGFloat) -> some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color.white.opacity(0.9), Palette.sand.opacity(active ? 0.22 : 0.12)],
                                         center: .center, startRadius: 0, endRadius: radius))
            ForEach(Self.rings, id: \.self) { metres in
                let r = radius * Self.mapRadius(metres)
                Circle().strokeBorder(ink.opacity(0.08), style: StrokeStyle(lineWidth: 1, dash: metres == Self.maxDistance ? [] : [3, 4]))
                    .frame(width: r * 2, height: r * 2)
                Text("\(Int(metres)) m").scaledFont(7, .medium).foregroundStyle(ink.opacity(0.28))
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

    private func caption(_ text: String) -> some View {
        Text(text).scaledFont(8, .semibold).tracking(1.4).inkText(0.3)
    }

    /// The listener from above: nose toward the front, ears at the sides.
    private var head: some View {
        ZStack {
            Ellipse().fill(Palette.sand).frame(width: 9, height: 15).offset(x: -17)
            Ellipse().fill(Palette.sand).frame(width: 9, height: 15).offset(x: 17)
            Ellipse().fill(LinearGradient(colors: [Color(red: 0.36, green: 0.30, blue: 0.25), ink], startPoint: .top, endPoint: .bottom))
                .frame(width: 32, height: 38)
            // Hair bun at the back, so the face points to FRONT.
            Capsule().fill(ink).frame(width: 9, height: 10).offset(y: 20)
        }
        .shadow(color: ink.opacity(0.2), radius: 4, y: 2)
        .accessibilityHidden(true)
    }

    /// Where `scene` sits on a map of `radius` around `center`, in top-left coordinates.
    static func point(for scene: SpatialScene, center: CGPoint, radius: CGFloat) -> CGPoint {
        let r = radius * Self.mapRadius(scene.distance)
        let a = scene.azimuth * .pi / 180
        return CGPoint(x: center.x + r * sin(a), y: center.y - r * cos(a))
    }

    private func move(to location: CGPoint, center: CGPoint, radius: CGFloat) {
        let dx = location.x - center.x, dy = location.y - center.y
        var azimuth = atan2(dx, -dy) * 180 / .pi
        if azimuth < 0 { azimuth += 360 }
        let distance = min(Self.maxDistance, max(Self.minDistance, Self.distance(forMapRadius: Double(hypot(dx, dy) / radius))))
        scene.azimuth = azimuth
        scene.distance = distance
    }

    /// Square-root scale: close distances get more of the map, for finer control near the head.
    static func mapRadius(_ metres: Double) -> CGFloat { CGFloat((metres / maxDistance).squareRoot()) }
    static func distance(forMapRadius fraction: Double) -> Double { maxDistance * fraction * fraction }

    /// "Front", "Behind left" and so on, in 45° sectors.
    static func describe(_ azimuth: Double) -> String {
        let names = ["Front", "Front right", "Right", "Behind right", "Behind", "Behind left", "Left", "Front left"]
        // Saved settings and the iPhone can carry any number: a negative or non-finite one
        // would index outside `names` or trap in Int(_:).
        guard azimuth.isFinite else { return names[0] }
        let degrees = ((azimuth + 22.5).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[min(7, Int(degrees / 45))]
    }
}

/// Studio / Surround / Behind / Orbit, shared by the window and the menu bar.
struct SpatialPresetRow: View {
    @Bindable var reverb: ReverbEngine
    var height: CGFloat = 32

    var body: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                preset("Studio", .studio)
                preset("Surround", .surround)
                preset("Behind", .behind)
                PillowChoice(selected: reverb.orbiting, centered: true, height: height) {
                    reverb.orbiting.toggle()
                    if reverb.orbiting { reverb.spatialEnabled = true }
                } label: { Text("Orbit").scaledFont(11, .medium) }
            }
        }
    }

    private func preset(_ title: String, _ scene: SpatialScene) -> some View {
        PillowChoice(selected: reverb.spatialEnabled && !reverb.orbiting && reverb.spatialScene == scene, centered: true, height: height) {
            reverb.orbiting = false
            reverb.spatialScene = scene
            reverb.spatialEnabled = true
        } label: { Text(title).scaledFont(11, .medium).lineLimit(1).minimumScaleFactor(0.75) }
    }
}
