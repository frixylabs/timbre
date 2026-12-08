import AppKit
import QuartzCore
import SwiftUI
import TimbreDesign
import SonyHeadphonesKit

/// The headphone render, its launch reveal, and the playback motion.
///
/// The still parts (render, colour finish, shadow, reveal, hover tilt) are SwiftUI.
/// The motion that runs for as long as music plays (floating, the cups pumping,
/// the waves) is described once to Core Animation, which plays it in the window
/// server: Timbre itself does no work per frame, however long the music plays.
/// Everything is laid out in the image's own coordinates, so the motion stays
/// attached to the cups at any window size.
struct HeadphoneStage: View {
    let isPlaying: Bool
    let reduceMotion: Bool
    /// Fraction of the stage the headphones fill.
    var fill: CGFloat = 1
    /// Seconds after appearing before the headphones rise into view.
    var revealDelay: Double = 0.15
    /// False once the launch intro has played: a stage recreated later (for example
    /// when a resize switches layouts) appears immediately instead of replaying it.
    var animatesReveal = true
    /// The finish the headphones report; the render is recoloured to match.
    var finish: HeadphoneColor? = nil
    /// Extra blur over the whole stage (promo mode's focus pulls).
    var blur: CGFloat = 0
    /// Which headphones to show.
    var artwork: StageArtwork = .sony

    /// A speaker's centre and radius, as fractions of the image width/height (radius: of width).
    struct Cup: Equatable, Sendable { let x, y, radius, side: Double }

    var body: some View {
        StageRepresentable(settings: StageSettings(isPlaying: isPlaying, reduceMotion: reduceMotion, fill: fill,
                                                   revealDelay: revealDelay, animatesReveal: animatesReveal,
                                                   finish: artwork.tintable ? finish : nil, blur: blur, artwork: artwork))
            .accessibilityElement()
            .accessibilityLabel(artwork.tintable ? "\(finish?.label ?? "Silver") Sony headphones" : artwork.label)
    }

    /// Where the headphones sit in a stage of `size`, in top-left coordinates.
    static func fittedRect(in size: CGSize, fill: CGFloat, artwork: StageArtwork) -> CGRect {
        let aspect = artwork.aspect
        let width = min(size.width * 0.98, size.height * 0.92 * aspect) * fill * artwork.size
        let height = width / aspect
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2 + size.height * 0.02, width: width, height: height)
    }
}

private struct StageSettings: Equatable {
    var isPlaying: Bool
    var reduceMotion: Bool
    var fill: CGFloat
    var revealDelay: Double
    var animatesReveal: Bool
    var finish: HeadphoneColor?
    var blur: CGFloat
    var artwork: StageArtwork
}

private struct StageRepresentable: NSViewRepresentable {
    let settings: StageSettings
    func makeNSView(context: Context) -> StageView { StageView(settings) }
    func updateNSView(_ view: StageView, context: Context) { view.apply(settings) }
}

// MARK: - Still layers (SwiftUI)

/// What the SwiftUI layers draw. They only change on reveal, hover or a new finish.
private struct StageLook: Equatable {
    var fill: CGFloat
    var revealed: Bool
    var sweeping: Bool
    var hovering: Bool
    var finish: HeadphoneColor?
    var blur: CGFloat
    var reduceMotion: Bool
    var revealDelay: Double
    var artwork: StageArtwork
    /// Earbuds at launch: they come out of their case instead of rising from the floor.
    var caseIntro = false
    /// The earbuds during that intro: 0 inside the case, 1 lifted out at their real size
    /// next to it, 2 at full size on the stage once the case has gone.
    var budsPhase = 0

    /// The glow, floor and render appear once the case has gone.
    private var revealStart: Double { revealDelay + (caseIntro ? CaseIntroView.caseLeaves : 0) }
    var revealAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.4).delay(revealStart) : .spring(response: 1.35, dampingFraction: 0.8).delay(revealStart)
    }
    /// The earbuds lifting out of the case, then growing to full size.
    var liftAnimation: Animation { .spring(response: budsPhase == 2 ? 0.95 : 0.8, dampingFraction: 0.8) }
    var sweepAnimation: Animation { .easeInOut(duration: 1.3).delay(revealStart + 0.9) }
}

/// The parts of the stage, each hosted on its own layer so Core Animation can move it.
private enum StagePart: Equatable { case glow, floor, body, cup(Int) }

private struct StagePartView: View {
    let part: StagePart
    let look: StageLook

    var body: some View {
        GeometryReader { geo in
            let fit = HeadphoneStage.fittedRect(in: geo.size, fill: look.fill, artwork: look.artwork)
            content(fit: fit)
        }
        .blur(radius: look.blur)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func content(fit: CGRect) -> some View {
        switch part {
        case .glow:
            Ellipse().fill(Color.white.opacity(0.8)).blur(radius: fit.width * 0.1)
                .frame(width: fit.width * 0.95, height: fit.height * 0.8)
                .scaleEffect(look.revealed ? 1 : 0.35).opacity(look.revealed ? 1 : 0)
                .animation(look.revealAnimation, value: look.revealed)
                .position(x: fit.midX, y: fit.midY)
        case .floor:
            GroundShadow(width: fit.width * 0.62, height: fit.height * 0.07, blur: fit.width * 0.034).equatable()
                .scaleEffect(x: look.revealed ? 1 : 0.25, y: 1).opacity(look.revealed ? 1 : 0)
                .animation(look.revealAnimation, value: look.revealed)
                .position(x: fit.midX + fit.width * 0.04, y: fit.maxY - fit.height * 0.01)
        case .body:
            HeadphoneRender(artwork: look.artwork, size: fit.size, finish: look.finish, sweeping: look.sweeping,
                            sweepAnimation: look.sweepAnimation).equatable()
                .modifier(StageTransforms(look: look, fit: fit))
        case .cup(let index):
            CupCopy(artwork: look.artwork, cup: look.artwork.cups[index], size: fit.size, finish: look.finish).equatable()
                .modifier(StageTransforms(look: look, fit: fit))
        }
    }
}

/// The hover tilt and the launch reveal, identical for the render and its cup copies
/// so they always line up.
private struct StageTransforms: ViewModifier {
    let look: StageLook
    let fit: CGRect

    func body(content: Content) -> some View {
        if look.caseIntro {
            // Launch with earbuds: they start inside the case (clipped at its opening by
            // the stage), lift out at their real size next to it, then grow into place.
            let small = CaseIntroView.budsScale
            let opening = CaseIntroView.openingY(in: fit)
            let (scale, lift): (CGFloat, CGFloat) = switch look.budsPhase {
            case 0: (small, opening - fit.maxY + small * fit.height * 1.05)
            case 1: (small, opening - fit.maxY - fit.height * 0.12)
            default: (1, 0)
            }
            hoverTilt(content)
                .scaleEffect(scale, anchor: .bottom)
                .offset(y: lift)
                .animation(look.liftAnimation, value: look.budsPhase)
                .frame(width: fit.width, height: fit.height)
                .position(x: fit.midX, y: fit.midY)
        } else {
            reveal(hoverTilt(content))
        }
    }

    private func hoverTilt(_ content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(look.hovering ? -5 : 3), axis: (x: 0, y: 1, z: 0))
            .rotationEffect(.degrees(look.hovering ? -2 : 0))
            .animation(.easeInOut(duration: 0.6), value: look.hovering)
    }

    private func reveal(_ content: some View) -> some View {
        content
            // Launch reveal: rises out of the floor, tipped back and out of focus.
            .rotation3DEffect(.degrees(look.revealed ? 0 : 32), axis: (x: 1, y: -0.35, z: 0), perspective: 0.6)
            .scaleEffect(look.revealed ? 1 : 0.74)
            .offset(y: look.revealed ? 0 : fit.height * 0.32)
            .blur(radius: look.revealed ? 0 : 24)
            .opacity(look.revealed ? 1 : 0)
            .animation(look.revealAnimation, value: look.revealed)
            .frame(width: fit.width, height: fit.height)
            .position(x: fit.midX, y: fit.midY)
    }
}

/// The soft shadow on the floor.
private struct GroundShadow: View, Equatable {
    let width: CGFloat
    let height: CGFloat
    let blur: CGFloat

    var body: some View {
        Ellipse().fill(Color(red: 0.45, green: 0.38, blue: 0.28).opacity(0.22))
            .blur(radius: blur)
            .frame(width: width, height: height)
    }
}

/// The tinted headphone render with its sheen and drop shadow.
private struct HeadphoneRender: View, Equatable {
    let artwork: StageArtwork
    let size: CGSize
    let finish: HeadphoneColor?
    let sweeping: Bool
    let sweepAnimation: Animation

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.artwork == b.artwork && a.size == b.size && a.finish == b.finish && a.sweeping == b.sweeping
    }

    var body: some View {
        if let image = artwork.image {
            Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
                .overlay { sheen(image) }
                .modifier(FinishTint(finish: finish))
                .animation(.easeInOut(duration: 0.8), value: finish)
                .shadow(color: Color(red: 0.78, green: 0.71, blue: 0.60).opacity(0.3), radius: 22, x: 8, y: 25)
        }
    }

    /// A light sweep across the shell once the headphones land.
    private func sheen(_ image: NSImage) -> some View {
        Color.clear.overlay {
            LinearGradient(colors: [.clear, .white.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(width: size.width * 0.35, height: size.height * 1.6)
                .rotationEffect(.degrees(18))
                .offset(x: sweeping ? size.width * 1.2 : -size.width * 1.2)
                .animation(sweepAnimation, value: sweeping)
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .blendMode(.plusLighter)
        .mask(Image(nsImage: image).resizable())
        .allowsHitTesting(false)
    }
}

/// One cup of the render, cut out with a soft edge, for the speaker-cone pump.
/// Unscaled it matches the render exactly, so it's invisible until it pumps.
private struct CupCopy: View, Equatable {
    let artwork: StageArtwork
    let cup: HeadphoneStage.Cup
    let size: CGSize
    let finish: HeadphoneColor?

    var body: some View {
        if let image = artwork.image {
            let mask = RadialGradient(gradient: Gradient(stops: [.init(color: .black, location: 0),
                                                                 .init(color: .black, location: 0.8),
                                                                 .init(color: .clear, location: 1)]),
                                      center: UnitPoint(x: cup.x, y: cup.y), startRadius: 0, endRadius: cup.radius * size.width)
            Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
                .mask(mask)
                .modifier(FinishTint(finish: finish))
                .animation(.easeInOut(duration: 0.8), value: finish)
        }
    }
}

/// A steady pulse standing in for the music: macOS reports only that audio is
/// playing, not its level, so motion is timed rather than audio-reactive.
enum Beat {
    static let period = 60.0 / 112.0
    /// Four beats, one accented: the motion repeats after this long.
    static let bar = 4 * period

    static func pulse(_ t: TimeInterval) -> Double {
        let beatIndex = Int(t / period)
        let phase = t.truncatingRemainder(dividingBy: period) / period
        let accent = beatIndex % 4 == 0 ? 1.0 : (beatIndex % 2 == 0 ? 0.7 : 0.5)
        return accent * exp(-phase * 7)
    }
}

/// Recolours the silver render to another finish, keeping its shading and highlights.
/// Every finish uses the same filter chain with different values, so a change of
/// finish animates smoothly instead of cross-fading between two filtered images.
private struct FinishTint: ViewModifier {
    let finish: HeadphoneColor?

    private var look: (saturation: Double, tint: Color, contrast: Double, brightness: Double) {
        switch finish {
        case .black: (0, Color(white: 0.36), 1.2, 0.02)
        case .blue: (0, Color(red: 0.27, green: 0.32, blue: 0.46), 1.15, 0)
        case .pink: (0, Color(red: 0.88, green: 0.74, blue: 0.74), 1.05, 0)
        case .red: (0, Color(red: 0.70, green: 0.30, blue: 0.30), 1.1, 0)
        case .white: (0.2, .white, 1, 0.05)
        case .silver, nil: (1, .white, 1, 0)
        }
    }

    func body(content: Content) -> some View {
        let look = look
        content
            .saturation(look.saturation)
            .colorMultiply(look.tint)
            .contrast(look.contrast)
            .brightness(look.brightness)
    }
}

// MARK: - Motion (Core Animation)

/// A plain layer-backed view that ignores clicks, so scrolling and clicks reach the window.
class PassThroughView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class StageView: PassThroughView {
    private var settings: StageSettings
    private var look: StageLook
    private var hosts: [(part: StagePart, view: NSHostingView<StagePartView>)] = []

    private let floorView = PassThroughView(frame: .zero)
    private let liftView = PassThroughView(frame: .zero)
    private let buzzView = PassThroughView(frame: .zero)
    private let cupViews = [PassThroughView(frame: .zero), PassThroughView(frame: .zero)]
    private let wavesView = PassThroughView(frame: .zero)
    private let beatLayer = CALayer()
    private var rings: [CAShapeLayer] = []

    /// Zero point of every motion, so animations rebuilt later stay in phase.
    private let epoch = CACurrentMediaTime()
    // Playback level ramps from `rampFrom` to `rampTo` over 1.4 s from `rampStart`.
    private var rampStart: CFTimeInterval = 0
    private var rampFrom = 0.0, rampTo = 0.0
    private static let rampSeconds = 1.4
    private var builtSize = CGSize.zero
    private var revealScheduled = false
    /// The AirPods case, only while the launch intro plays.
    private var caseIntro: CaseIntroView?
    private let budsClip = CALayer()
    /// True while the earbuds are still coming out of the case.
    private var clipsBuds = false
    private var trackingArea: NSTrackingArea?

    private static let sand = NSColor(red: 0.64, green: 0.53, blue: 0.36, alpha: 0.65)

    init(_ settings: StageSettings) {
        self.settings = settings
        look = StageLook(fill: settings.fill, revealed: !settings.animatesReveal, sweeping: !settings.animatesReveal,
                         hovering: false, finish: settings.finish, blur: settings.blur,
                         reduceMotion: settings.reduceMotion, revealDelay: settings.revealDelay, artwork: settings.artwork,
                         caseIntro: settings.artwork.hasCase && settings.animatesReveal && !settings.reduceMotion)
        super.init(frame: .zero)
        autoresizingMask = []

        let glow = host(.glow)
        addSubview(glow)
        addSubview(floorView)
        floorView.addSubview(host(.floor))
        if look.caseIntro {
            let intro = CaseIntroView()
            addSubview(intro)
            caseIntro = intro
            clipsBuds = true
            budsClip.backgroundColor = NSColor.black.cgColor
        }
        addSubview(liftView)
        liftView.addSubview(wavesView)
        liftView.addSubview(buzzView)
        buzzView.addSubview(host(.body))
        for (index, view) in cupViews.enumerated() {
            buzzView.addSubview(view)
            view.addSubview(host(.cup(index)))
        }
        wavesView.layer?.addSublayer(beatLayer)
        for _ in 0..<(2 * 4) {
            let ring = CAShapeLayer()
            ring.fillColor = nil
            ring.strokeColor = Self.sand.cgColor
            ring.lineCap = .round
            beatLayer.addSublayer(ring)
            rings.append(ring)
        }
        wavesView.layer?.opacity = 0
        if settings.isPlaying && !settings.reduceMotion {
            // Playing already: float straight away if the stage is only being rebuilt.
            rampFrom = settings.animatesReveal ? 0 : 1
            rampTo = 1
            rampStart = CACurrentMediaTime()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func host(_ part: StagePart) -> NSHostingView<StagePartView> {
        let view = NSHostingView(rootView: StagePartView(part: part, look: look))
        view.sizingOptions = []
        view.autoresizingMask = [.width, .height]
        hosts.append((part, view))
        return view
    }

    private func pushLook() {
        for (part, view) in hosts { view.rootView = StagePartView(part: part, look: look) }
    }

    func apply(_ new: StageSettings) {
        let old = settings
        settings = new
        var updated = look
        updated.fill = new.fill
        updated.finish = new.finish
        updated.blur = new.blur
        updated.reduceMotion = new.reduceMotion
        updated.revealDelay = new.revealDelay
        if new.artwork != old.artwork {
            // Other headphones connected: cross-fade to them and move the motion to their speakers.
            let fade = CATransition()
            fade.type = .fade
            fade.duration = settings.reduceMotion ? 0.2 : 0.6
            layer?.add(fade, forKey: "artwork")
            updated.artwork = new.artwork
            builtSize = .zero
            needsLayout = true
        }
        if updated != look { look = updated; pushLook() }
        if new.fill != old.fill { builtSize = .zero; needsLayout = true }
        if new.isPlaying != old.isPlaying || new.reduceMotion != old.reduceMotion { playbackChanged() }
    }

    // MARK: Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // A layer move can drop running animations; rebuild them.
        builtSize = .zero
        needsLayout = true
        guard !look.revealed, !revealScheduled else { return }
        revealScheduled = true
        // After the first frame has shown the hidden state, so the reveal animates.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.look.revealed = true
            self.look.sweeping = !self.settings.reduceMotion
            self.pushLook()
            if let intro = self.caseIntro {
                self.playCaseIntro(intro)
            } else {
                self.updateWaves(delay: self.settings.revealDelay + 0.5)
            }
        }
    }

    /// The case rises and opens, the earbuds lift out above its opening, then it drops away.
    private func playCaseIntro(_ intro: CaseIntroView) {
        let delay = settings.revealDelay
        intro.play(delay: delay)
        updateWaves(delay: delay + CaseIntroView.caseLeaves + 0.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + CaseIntroView.budsRise) { [weak self] in
            guard let self else { return }
            self.look.budsPhase = 1
            self.pushLook()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + CaseIntroView.caseLeaves) { [weak self] in
            guard let self else { return }
            // Clear of the case now: no more clipping, and they grow to full size as it drops away.
            self.clipsBuds = false
            self.buzzView.layer?.mask = nil
            self.look.budsPhase = 2
            self.pushLook()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + CaseIntroView.finished) { [weak self] in
            guard let self else { return }
            self.caseIntro?.isPlaying = false
            self.caseIntro?.removeFromSuperview()
            self.caseIntro = nil
        }
    }

    override func layout() {
        super.layout()
        for view in [floorView, liftView, buzzView, wavesView] + cupViews { view.frame = view.superview?.bounds ?? bounds }
        for (_, view) in hosts { view.frame = view.superview?.bounds ?? bounds }
        if let caseIntro, bounds.width > 1 {
            // The earbuds show only above the case's opening while they lift out.
            let opening = caseIntro.place(below: fit, in: bounds.size)
            budsClip.frame = CGRect(x: 0, y: bounds.height - opening, width: bounds.width, height: opening)
            if clipsBuds { buzzView.layer?.mask = budsClip }
        }
        guard bounds.size != builtSize, bounds.width > 1, bounds.height > 1 else { return }
        builtSize = bounds.size
        beatLayer.frame = wavesView.bounds
        buildWaves()
        installMotion()
        updateWaves(delay: 0)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { setHovering(true) }
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    private func setHovering(_ hovering: Bool) {
        guard look.hovering != hovering else { return }
        look.hovering = hovering
        pushLook()
    }

    // MARK: Geometry (bottom-left origin, like the layers)

    private var fit: CGRect { HeadphoneStage.fittedRect(in: bounds.size, fill: settings.fill, artwork: settings.artwork) }

    /// A point given in the stage's top-left coordinates, in layer coordinates.
    private func layerPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: bounds.height - y) }

    private func cupCenter(_ cup: HeadphoneStage.Cup) -> CGPoint {
        layerPoint(fit.minX + cup.x * fit.width, fit.minY + cup.y * fit.height)
    }

    /// Scale (and rotate) about `pivot`, then translate, for a layer of this stage's size.
    private func transform(_ layer: CALayer, pivot: CGPoint, scaleX: Double = 1, scaleY: Double = 1,
                           degrees: Double = 0, dx: Double = 0, dy: Double = 0) -> NSValue {
        let anchor = CGPoint(x: layer.anchorPoint.x * layer.bounds.width, y: layer.anchorPoint.y * layer.bounds.height)
        let px = pivot.x - anchor.x, py = pivot.y - anchor.y
        var m = CATransform3DMakeTranslation(px + dx, py + dy, 0)
        if degrees != 0 { m = CATransform3DRotate(m, degrees * .pi / 180, 0, 0, 1) }
        m = CATransform3DScale(m, scaleX, scaleY, 1)
        m = CATransform3DTranslate(m, -px, -py, 0)
        return NSValue(caTransform3D: m)
    }

    // MARK: Playback motion

    private func level(at t: CFTimeInterval) -> Double {
        let p = min(1, max(0, (t - rampStart) / Self.rampSeconds))
        return rampFrom + (rampTo - rampFrom) * p * p * (3 - 2 * p)
    }

    private func playbackChanged() {
        let now = CACurrentMediaTime()
        rampFrom = level(at: now)
        rampTo = settings.isPlaying && !settings.reduceMotion ? 1 : 0
        rampStart = now
        installMotion()
        updateWaves(delay: 0)
    }

    private enum Motion: String, CaseIterable { case lift, floorScale, floorFade, buzz, cup0, cup1, beat }

    /// Describes the playback motion to Core Animation: one repeating animation per
    /// moving part while playing, plus a one-off ramp while playback starts or stops.
    private func installMotion() {
        let layers = motionLayers()
        for (layer, key, _) in layers { layer?.removeAnimation(forKey: key); layer?.removeAnimation(forKey: key + ".ramp") }
        guard bounds.width > 1, fit.height > 1 else { return }
        let now = CACurrentMediaTime()
        let rampEnd = rampStart + Self.rampSeconds
        for (layer, key, value) in layers {
            guard let layer else { continue }
            let period = key == Motion.lift.rawValue || key.hasPrefix("floor") ? 3.8 : Beat.bar
            if rampTo > 0 {
                // Steady motion, anchored to the epoch so rebuilding never jumps.
                layer.add(keyframes(key: key, start: epoch, duration: period, samples: Int(period * 60), repeating: true) {
                    value($0, 1)
                }, forKey: key)
            }
            if now < rampEnd, rampFrom != rampTo {
                layer.add(keyframes(key: key, start: now, duration: rampEnd - now, samples: max(8, Int((rampEnd - now) * 60)),
                                    repeating: false) { value($0, self.level(at: $0)) }, forKey: key + ".ramp")
            }
        }
    }

    /// Each moving layer, its key, and its value at a time for a playback level.
    private func motionLayers() -> [(CALayer?, String, (CFTimeInterval, Double) -> Any)] {
        let fit = fit
        let floorPivot = layerPoint(fit.midX + fit.width * 0.04, fit.maxY - fit.height * 0.01)
        let center = layerPoint(fit.midX, fit.midY)
        let epoch = epoch
        func lift(_ t: CFTimeInterval, _ level: Double) -> Double {
            // Float a few points up while playing, drifting slowly up and down.
            level * fit.height * (0.014 + 0.008 * sin((t - epoch) * 2 * .pi / 3.8))
        }
        func beat(_ t: CFTimeInterval, _ level: Double) -> Double { level * Beat.pulse(t - epoch) }
        var result: [(CALayer?, String, (CFTimeInterval, Double) -> Any)] = [
            (liftView.layer, Motion.lift.rawValue, { [unowned self] t, l in
                self.transform(self.liftView.layer!, pivot: center, dy: lift(t, l)) }),
            (floorView.layer, Motion.floorScale.rawValue, { [unowned self] t, l in
                self.transform(self.floorView.layer!, pivot: floorPivot, scaleX: 1 - 2.5 * lift(t, l) / fit.height) }),
            (floorView.layer, Motion.floorFade.rawValue, { t, l in NSNumber(value: 1 - 2.7 * lift(t, l) / fit.height) }),
            // A very small buzz, as if the drivers were moving the shell.
            (buzzView.layer, Motion.buzz.rawValue, { [unowned self] t, l in
                let b = beat(t, l), s = t - epoch
                return self.transform(self.buzzView.layer!, pivot: center, degrees: -b * 0.12 * sin(s * 43),
                                      dx: b * 0.45 * sin(s * 71), dy: -b * 0.35 * cos(s * 59)) }),
            (beatLayer, Motion.beat.rawValue, { t, l in NSNumber(value: (0.4 + 0.25 * beat(t, l)) / 0.65) }),
        ]
        // The cups pump like speaker cones.
        for (index, view) in cupViews.enumerated() {
            let pivot = cupCenter(settings.artwork.cups[index])
            result.append((view.layer, index == 0 ? Motion.cup0.rawValue : Motion.cup1.rawValue, { [unowned self] t, l in
                let s = 1 + beat(t, l) * 0.011
                return self.transform(view.layer!, pivot: pivot, scaleX: s, scaleY: s) }))
        }
        return result
    }

    private func keyframes(key: String, start: CFTimeInterval, duration: CFTimeInterval, samples: Int, repeating: Bool,
                           _ value: (CFTimeInterval) -> Any) -> CAKeyframeAnimation {
        let keyPath = key == Motion.floorFade.rawValue || key == Motion.beat.rawValue ? "opacity" : "transform"
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        var values: [Any] = [], times: [NSNumber] = []
        for i in 0...samples {
            let f = Double(i) / Double(samples)
            values.append(value(start + f * duration))
            times.append(NSNumber(value: f))
        }
        animation.values = values
        animation.keyTimes = times
        animation.calculationMode = .linear
        animation.duration = duration
        animation.beginTime = start
        if repeating { animation.repeatCount = .infinity }
        return animation
    }

    // MARK: Waves

    /// Four arcs leave each cup on its outer side, every 2.6 s, fading as they go.
    private func buildWaves() {
        let fit = fit
        let period = 2.6
        for (cupIndex, cup) in settings.artwork.cups.enumerated() {
            let center = cupCenter(cup)
            let radius = cup.radius * fit.width
            let facing = cup.side < 0 ? 180.0 : 0.0
            for ring in 0..<4 {
                let layer = rings[cupIndex * 4 + ring]
                layer.removeAllAnimations()
                layer.frame = beatLayer.bounds
                func path(_ phase: Double) -> CGPath {
                    let spread = 34 + phase * 22
                    return Self.arc(center: center, radius: radius * (1.06 + phase * 0.95),
                                    from: (facing - spread) * .pi / 180, to: (facing + spread) * .pi / 180)
                }
                func width(_ phase: Double) -> CGFloat { fit.width * (0.0035 + (1 - phase) * 0.003) }
                func fade(_ phase: Double) -> Float { Float(pow(1 - phase, 1.6) * min(1, phase * 6)) }
                if settings.reduceMotion {
                    let phase = (0.6 / period + Double(ring) / 4).truncatingRemainder(dividingBy: 1)
                    layer.path = path(phase); layer.lineWidth = width(phase); layer.opacity = fade(phase)
                    continue
                }
                layer.path = path(0); layer.lineWidth = width(0); layer.opacity = 0
                let samples = 26
                let phases = (0...samples).map { Double($0) / Double(samples) }
                let shape = CAKeyframeAnimation(keyPath: "path")
                shape.values = phases.map(path)
                let line = CAKeyframeAnimation(keyPath: "lineWidth")
                line.values = phases.map(width)
                let alpha = CAKeyframeAnimation(keyPath: "opacity")
                alpha.values = phases.map(fade)
                let group = CAAnimationGroup()
                group.animations = [shape, line, alpha]
                for animation in [shape, line, alpha] { animation.duration = period; animation.calculationMode = .linear }
                group.duration = period
                group.repeatCount = .infinity
                group.beginTime = epoch
                group.timeOffset = Double(ring) / 4 * period
                layer.add(group, forKey: "wave")
            }
        }
    }

    /// Shows the waves while music plays.
    private func updateWaves(delay: Double) {
        guard let layer = wavesView.layer else { return }
        let target: Float = settings.isPlaying && look.revealed ? 1 : 0
        guard layer.opacity != target else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
        fade.toValue = target
        fade.duration = 0.6
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.beginTime = CACurrentMediaTime() + delay
        fade.fillMode = .backwards
        layer.opacity = target
        layer.add(fade, forKey: "visibility")
    }

    /// An arc as four cubic segments, so arcs of any size interpolate smoothly.
    private static func arc(center: CGPoint, radius: CGFloat, from start: Double, to end: Double) -> CGPath {
        let path = CGMutablePath()
        let step = (end - start) / 4
        let k = 4.0 / 3.0 * tan(step / 4) * radius
        func point(_ a: Double) -> CGPoint { CGPoint(x: center.x + radius * cos(a), y: center.y + radius * sin(a)) }
        var a = start
        path.move(to: point(a))
        for _ in 0..<4 {
            let b = a + step
            let p0 = point(a), p3 = point(b)
            path.addCurve(to: p3, control1: CGPoint(x: p0.x - k * sin(a), y: p0.y + k * cos(a)),
                          control2: CGPoint(x: p3.x + k * sin(b), y: p3.y - k * cos(b)))
            a = b
        }
        return path
    }
}
