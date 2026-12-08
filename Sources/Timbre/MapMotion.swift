import AppKit
import QuartzCore
import SwiftUI
import TimbreDesign
import TimbreAudio

/// What the moving parts of the spatial map show.
struct MapMotionState: Equatable {
    /// The saved scene; while orbiting, the orbit starts from its own azimuth.
    var scene: SpatialScene
    var orbit: Orbit?
    var active: Bool
    /// Ripples travel; false shows them still (Reduce Motion).
    var rippling: Bool
    var uiScale: CGFloat
}

/// The moving parts of the spatial map: the ripples and virtual speakers (under the
/// listener's head) or the music orb (over it). Core Animation plays the ripples and
/// the orbit in the window server, so the map does no work per frame while they move.
struct MapMotion: NSViewRepresentable {
    enum Part { case under, orb }
    let part: Part
    let state: MapMotionState

    func makeNSView(context: Context) -> MapMotionView { MapMotionView(part: part) }
    func updateNSView(_ view: MapMotionView, context: Context) { view.apply(state) }
}

final class MapMotionView: PassThroughView {
    private let part: MapMotion.Part
    private var state: MapMotionState?
    private var builtSize = CGSize.zero
    private var orbImageKey: (active: Bool, scale: CGFloat)?

    /// Rotates everything around the listener while orbiting.
    private let spin = CALayer()
    private let clip = CALayer()
    private let clipMask = CAShapeLayer()
    private var ripples: [CAShapeLayer] = []
    private var speakers: [CALayer] = []
    private let orb = CALayer()
    private let epoch = CACurrentMediaTime()

    private static let rippleColor = NSColor(red: 0.55, green: 0.42, blue: 0.27, alpha: 0.45).cgColor
    private static let ripplePeriod = 2.2

    init(part: MapMotion.Part) {
        self.part = part
        super.init(frame: .zero)
        autoresizingMask = []
        guard let root = layer else { return }
        switch part {
        case .under:
            root.addSublayer(clip)
            clip.mask = clipMask
            clip.addSublayer(spin)
            for _ in 0..<3 {
                let ripple = CAShapeLayer()
                ripple.fillColor = nil
                ripple.strokeColor = Self.rippleColor
                ripple.lineWidth = 1.4
                spin.addSublayer(ripple)
                ripples.append(ripple)
            }
            for _ in 0..<2 {
                let dot = CALayer()
                dot.bounds = CGRect(x: 0, y: 0, width: 7, height: 7)
                dot.cornerRadius = 3.5
                spin.addSublayer(dot)
                speakers.append(dot)
            }
        case .orb:
            root.addSublayer(spin)
            spin.addSublayer(orb)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ new: MapMotionState) {
        let old = state
        state = new
        guard new != old else { return }
        rebuild(from: old)
    }

    override func layout() {
        super.layout()
        guard bounds.size != builtSize, bounds.width > 1, bounds.height > 1 else { return }
        builtSize = bounds.size
        rebuild(from: nil)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A layer move can drop running animations, and the screen's scale may differ.
        if window != nil { orbImageKey = nil; rebuild(from: nil) }
    }

    // MARK: Geometry

    private var radius: CGFloat { min(bounds.width, bounds.height) / 2 - 10 }
    private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }

    /// The map point for `scene`, in layer coordinates (bottom-left origin).
    private func point(_ scene: SpatialScene) -> CGPoint {
        let p = SpatialMap.point(for: scene, center: center, radius: radius)
        return CGPoint(x: p.x, y: bounds.height - p.y)
    }

    // MARK: Building

    private func rebuild(from old: MapMotionState?) {
        guard let state, bounds.width > 1, bounds.height > 1 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for layer in [spin, clip] { layer.frame = bounds }

        // While orbiting, everything is laid out at the orbit's starting angle and spun.
        var base = state.scene
        if let orbit = state.orbit { base.azimuth = orbit.azimuth }
        let source = point(base)
        // A scene picked or dragged by hand glides there, as the rest of the interface does.
        let glide = old != nil && old?.orbit == nil && state.orbit == nil && old?.scene != state.scene

        switch part {
        case .under:
            clipMask.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                     width: radius * 2, height: radius * 2), transform: nil)
            let half = base.width / 2
            for (dot, angle) in zip(speakers, [base.azimuth - half, base.azimuth + half]) {
                dot.backgroundColor = Palette.inkColor.withAlphaComponent(state.active ? 0.25 : 0.12).cgColor
                move(dot, to: point(SpatialScene(azimuth: angle, distance: base.distance, width: 0)), glide: glide)
            }
            buildRipples(from: source, visible: state.active, moving: state.rippling)
        case .orb:
            let key = (state.active, state.uiScale)
            if orbImageKey.map({ $0.active != key.0 || $0.scale != key.1 }) ?? true {
                orbImageKey = key
                renderOrb(active: state.active, scale: state.uiScale)
            }
            move(orb, to: source, glide: glide)
        }
        spinAround(state.orbit, reset: old?.orbit != state.orbit || old == nil)
    }

    private func move(_ layer: CALayer, to position: CGPoint, glide: Bool) {
        let from = layer.presentation()?.position ?? layer.position
        layer.position = position
        guard glide, from != position else { layer.removeAnimation(forKey: "glide"); return }
        // The same spring as the rest of the interface: response 0.35 s, damping 0.8.
        let spring = CASpringAnimation(keyPath: "position")
        spring.fromValue = NSValue(point: from)
        spring.toValue = NSValue(point: position)
        spring.mass = 1
        spring.stiffness = pow(2 * .pi / 0.35, 2)
        spring.damping = 2 * 0.8 * sqrt(spring.stiffness)
        spring.duration = spring.settlingDuration
        layer.add(spring, forKey: "glide")
    }

    private func spinAround(_ orbit: Orbit?, reset: Bool) {
        guard reset else { return }
        spin.removeAnimation(forKey: "orbit")
        orb.removeAnimation(forKey: "upright")
        guard let orbit else { return }
        // Clockwise on screen (negative in layer coordinates), from the orbit's start.
        let start = CACurrentMediaTime() - Date().timeIntervalSince(orbit.start)
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi
        turn.duration = orbit.seconds
        turn.repeatCount = .infinity
        turn.beginTime = start
        spin.add(turn, forKey: "orbit")
        if part == .orb {
            // Keep the note upright as it travels.
            let upright = CABasicAnimation(keyPath: "transform.rotation.z")
            upright.fromValue = 0
            upright.toValue = 2 * Double.pi
            upright.duration = orbit.seconds
            upright.repeatCount = .infinity
            upright.beginTime = start
            orb.add(upright, forKey: "upright")
        }
    }

    /// Three rings leave the source every 2.2 s and fade as they reach the listener.
    private func buildRipples(from source: CGPoint, visible: Bool, moving: Bool) {
        let reach = hypot(source.x - center.x, source.y - center.y) + 14
        func circle(_ phase: Double) -> CGPath {
            let r = 10 + phase * reach
            return CGPath(ellipseIn: CGRect(x: source.x - r, y: source.y - r, width: r * 2, height: r * 2), transform: nil)
        }
        for (ring, layer) in ripples.enumerated() {
            layer.removeAllAnimations()
            layer.isHidden = !visible
            guard visible else { continue }
            if !moving {
                let phase = (0.5 / Self.ripplePeriod + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
                layer.path = circle(phase)
                layer.opacity = Float(1 - phase)
                continue
            }
            let samples = 22
            let phases = (0...samples).map { Double($0) / Double(samples) }
            let shape = CAKeyframeAnimation(keyPath: "path")
            shape.values = phases.map(circle)
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = phases.map { Float(1 - $0) }
            let group = CAAnimationGroup()
            group.animations = [shape, fade]
            for animation in [shape, fade] { animation.duration = Self.ripplePeriod; animation.calculationMode = .linear }
            group.duration = Self.ripplePeriod
            group.repeatCount = .infinity
            group.beginTime = epoch
            group.timeOffset = Double(ring) / 3 * Self.ripplePeriod
            layer.path = circle(0)
            layer.opacity = 0
            layer.add(group, forKey: "ripple")
        }
    }

    /// Draws the SwiftUI orb once into the layer; Core Animation only moves it.
    private func renderOrb(active: Bool, scale: CGFloat) {
        let renderer = ImageRenderer(content: MapOrb(active: active, scale: scale))
        renderer.scale = window?.backingScaleFactor ?? 2
        guard let image = renderer.cgImage else { return }
        orb.contents = image
        orb.bounds = CGRect(x: 0, y: 0, width: MapOrb.side, height: MapOrb.side)
    }
}

/// The glowing music source on the map.
private struct MapOrb: View {
    static let side: CGFloat = 52
    let active: Bool
    let scale: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Palette.sand.opacity(active ? 0.45 : 0.2)).frame(width: 34, height: 34).blur(radius: 6)
            Circle().fill(active ? Palette.ink : Palette.ink.opacity(0.4)).frame(width: 18, height: 18)
            Image(systemName: "music.note").font(.system(size: 9 * scale, weight: .bold)).foregroundStyle(.white)
        }
        .frame(width: Self.side, height: Self.side)
    }
}
