import AppKit
import Observation
import SonyHeadphonesKit
import SwiftUI
import TimbreDesign
import TimbreAudio

/// Promo mode: launched with `TIMBRE_DEMO=1`, Timbre performs a ~31 s 16:9 promo
/// in its own window for screen recording: a title card, the launch, listening
/// modes, finishes, effects, spatial sound and the menu bar, then an end card.
/// It uses the real app and puts every setting back afterwards.
@MainActor
@Observable
final class PromoDirector {
    // Only in builds made with TIMBRE_DEV_TOOLS=1 ./build.command: the published app can't record the screen.
    #if TIMBRE_DEV_TOOLS
    static let isRequested = ProcessInfo.processInfo.environment["TIMBRE_DEMO"] == "1"
    #else
    static let isRequested = false
    #endif
    /// The headphones rise once the opening card clears.
    static let introDelay = 2.7

    enum Card: Equatable { case opening, ending }
    private(set) var card: Card? = .opening
    private(set) var cardContentVisible = false
    private(set) var caption: String?
    private(set) var zoom: CGFloat = 1
    private(set) var focus: UnitPoint = .center
    private(set) var finishOverride: HeadphoneColor?
    private(set) var showMenuDrop = false
    /// Captions sit over the (blurred) headphones while the controls are the subject.
    private(set) var captionOverStage = false
    /// Blur on the headphones while the controls are the subject.
    private(set) var stageBlur: CGFloat = 0

    @ObservationIgnored private var started = false
    @ObservationIgnored private let recorder = PromoRecorder()

    /// Sizes the window, starts recording it, then runs the app's launch and the promo timeline.
    func start(headphones: HeadphonesController, reverb: ReverbEngine, launch: @escaping () -> Void,
               setTab: @escaping (PanelTab) -> Void) {
        guard !started else { return }
        started = true
        let window = prepareWindow()
        Task {
            // Let the resized window settle before recording.
            try? await Task.sleep(for: .milliseconds(400))
            var recording = false
            if let window {
                do { try await recorder.start(window: window); recording = true } catch {
                    PromoRecorder.log("could not start recording: \(error)")
                    let alert = NSAlert()
                    alert.messageText = "Timbre can't record the promo yet"
                    alert.informativeText = "Allow Timbre in System Settings → Privacy & Security → Screen & System Audio Recording, then quit Timbre and run the promo again.\n\n\(error.localizedDescription)"
                    alert.runModal()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    return
                }
            }
            launch()
            run(headphones: headphones, reverb: reverb, setTab: setTab)
            if recording {
                try? await Task.sleep(for: .seconds(29))
                await recorder.stop()
            }
        }
    }

    private func run(headphones: HeadphonesController, reverb: ReverbEngine, setTab: @escaping (PanelTab) -> Void) {
        // Remember everything the promo touches.
        let saved = (bass: reverb.bass, amount: reverb.amount, preset: reverb.preset, spatial: reverb.spatialEnabled,
                     scene: reverb.spatialScene, orbitSeconds: reverb.orbitSeconds)
        let savedMode = headphones.ambientSound?.mode
        func mode(_ mode: AmbientSoundMode) {
            guard var state = headphones.ambientSound else { return }
            state.mode = mode
            headphones.setAmbientSound(state)
        }
        let panel = UnitPoint(x: 0.98, y: 0.5) // zooms pin the right edge so the controls stay in frame

        // Opening card, then the app's own launch with one line under it.
        at(0.3) { withAnimation(.easeOut(duration: 1.0)) { self.cardContentVisible = true } }
        at(2.3) { withAnimation(.easeInOut(duration: 0.7)) { self.card = nil } }
        at(3.4) { self.say("Your headphones, now on your Mac.") }
        at(5.4) { self.shot("Launch") }
        at(5.9) { self.say(nil) }

        // 1. Listening modes: from Normal, one click turns noise cancelling on.
        at(6.0) { mode(.off) }
        feature("Noise cancelling in one click.", at: 6.3, zoom: 1.22, panel, blurStage: true, until: 9.9)
        at(7.4) { mode(.noiseCancelling) }
        at(8.4) { mode(.ambientSound) }
        at(9.3) { mode(.noiseCancelling) }
        at(9.7) { self.shot("Noise cancelling") }

        // 2. Finishes.
        feature("Matches the colour of your pair.", at: 10.1, zoom: 1.0, .center, blurStage: false, until: 13.6)
        at(10.8) { self.finish(.black) }
        at(11.6) { self.shot("Black") }
        at(11.8) { self.finish(.blue) }
        at(12.7) { self.shot("Midnight Blue") }
        at(12.8) { self.finish(nil) }

        // 3. Effects.
        at(13.7) { reverb.bass = 0; reverb.amount = 0; reverb.preset = .room; setTab(.effects) }
        feature("Shape your sound.", at: 13.8, zoom: 1.26, panel, blurStage: true, until: 17.4)
        at(14.5) { self.sweep(from: 0, to: 9, seconds: 1.2) { reverb.bass = $0.rounded() } }
        at(15.8) { reverb.preset = .hall }
        at(16.0) { self.sweep(from: 0, to: 0.5, seconds: 1.0) { reverb.amount = $0 } }
        at(17.2) { self.shot("Effects") }

        // 4. Spatial.
        at(17.5) {
            setTab(.spatial)
            reverb.spatialScene = .studio
            reverb.spatialEnabled = true
            reverb.orbitSeconds = 12
            reverb.orbiting = true
        }
        // Framed low enough to include the Orbit Speed slider, which then speeds the orbit up.
        feature("Put the music anywhere.", at: 17.6, zoom: 1.05, UnitPoint(x: 0.98, y: 0.8), blurStage: true, until: 21.2)
        at(19.2) { self.sweep(from: 12, to: 3.5, seconds: 1.4) { reverb.orbitSeconds = $0.rounded() } }
        at(20.9) { self.shot("Spatial") }

        // 5. Menu bar.
        at(21.3) { reverb.orbiting = false }
        feature("Always one click away.", at: 21.4, zoom: 1.0, .center, blurStage: false, until: 24.4)
        at(21.5) { withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { self.showMenuDrop = true } }
        at(24.0) { self.shot("Menu bar") }
        at(24.6) { withAnimation(.easeInOut(duration: 0.4)) { self.showMenuDrop = false } }

        // End card, then quietly restore everything underneath it.
        at(24.9) {
            self.cardContentVisible = false
            withAnimation(.easeInOut(duration: 0.8)) { self.card = .ending }
        }
        at(25.5) { withAnimation(.easeOut(duration: 1.0)) { self.cardContentVisible = true } }
        at(26.4) { self.shot("End card") }
        at(26.6) {
            setTab(.equalizer)
            if let savedMode { mode(savedMode) }
            reverb.orbiting = false
            reverb.spatialScene = saved.scene
            reverb.spatialEnabled = saved.spatial
            reverb.orbitSeconds = saved.orbitSeconds
            reverb.bass = saved.bass
            reverb.amount = saved.amount
            reverb.preset = saved.preset
        }
    }

    /// One feature beat: a quick zoom onto it, a slow drift while it plays,
    /// and the caption sharpening in over the app.
    private func feature(_ text: String, at start: Double, zoom scale: CGFloat, _ point: UnitPoint,
                         blurStage: Bool, until end: Double) {
        at(start) {
            self.captionOverStage = blurStage
            self.focusPull(blurStage)
            // One continuous ease-out curve: a quick move in, then a slow drift for the rest
            // of the beat. A single animation never hands off mid-motion, so it can't hitch.
            let final = scale + (scale > 1.05 ? 0.05 : 0.02)
            withAnimation(.timingCurve(0.16, 1, 0.3, 1, duration: end - start + 0.4)) {
                self.zoom = final; self.focus = point
            }
        }
        at(start + 0.6) { self.say(text) }
        at(end) { self.say(nil) }
    }

    // MARK: Helpers

    private func at(_ seconds: Double, _ action: @escaping () -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            action()
        }
    }

    private func shot(_ name: String) { recorder.snapshot(name) }

    private func say(_ text: String?) {
        withAnimation(.easeOut(duration: 0.55)) { caption = text }
    }

    /// Sets the framing; with 0 seconds it cuts (used under title cards).
    private func camera(_ scale: CGFloat, _ point: UnitPoint, seconds: Double = 1.1) {
        if seconds == 0 {
            var cut = Transaction(); cut.disablesAnimations = true
            withTransaction(cut) { zoom = scale; focus = point }
        } else {
            withAnimation(.easeInOut(duration: seconds)) { zoom = scale; focus = point }
        }
    }

    /// A slow, continuous push-in, so the frame never sits still.
    private func push(_ scale: CGFloat, _ point: UnitPoint, seconds: Double) {
        withAnimation(.easeOut(duration: seconds)) { zoom = scale; focus = point }
    }

    private func focusPull(_ on: Bool) {
        withAnimation(.easeInOut(duration: 0.8)) { stageBlur = on ? 7 : 0 }
    }

    private func finish(_ color: HeadphoneColor?) {
        withAnimation(.easeInOut(duration: 0.8)) { finishOverride = color }
    }

    /// Moves a value smoothly, as if dragged, on a steady 60 fps clock.
    private func sweep(from start: Double, to end: Double, seconds: Double, set: @escaping (Double) -> Void) {
        Task {
            let began = Date()
            while true {
                let t = min(1, Date().timeIntervalSince(began) / seconds)
                set(start + (end - start) * t * t * (3 - 2 * t))
                if t >= 1 { break }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func prepareWindow() -> NSWindow? { PromoWindow.current }
}

/// The promo's captions, cards and menu bar scene, drawn over the window.
struct PromoOverlay: View {
    var director: PromoDirector
    var headphones: HeadphonesController
    var playback: PlaybackMonitor
    var reverb: ReverbEngine
    private let ink = Palette.ink

    var body: some View {
        ZStack {
            if director.showMenuDrop { menuScene.transition(.move(edge: .top).combined(with: .opacity)) }
            HStack(spacing: 0) {
            VStack {
                Spacer()
                if let caption = director.caption {
                    Text(caption)
                        .font(.system(size: 38, weight: .semibold)).tracking(-0.8)
                        .foregroundStyle(ink)
                        // A soft canvas-coloured glow keeps the words legible over the app.
                        .shadow(color: Palette.canvas, radius: 10)
                        .shadow(color: Palette.canvas, radius: 22)
                        .id(caption)
                        .transition(BlurIn())
                }
            }
            .padding(.bottom, director.captionOverStage ? 300 : 92)
            .frame(maxWidth: .infinity)
                // Leave the control panel's side clear while it's the subject.
                if director.captionOverStage { Color.clear.frame(width: 470) }
            }
            if let card = director.card { cardView(card).transition(.opacity) }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func cardView(_ card: PromoDirector.Card) -> some View {
        switch card {
        case .opening:
            ZStack {
                Color.black
                WaveWordmark(visible: director.cardContentVisible)
            }
        case .ending:
            ZStack {
                Palette.canvas
                VStack(spacing: 18) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 170, height: 170)
                        .shadow(color: .black.opacity(0.12), radius: 24, y: 12)
                    Text("Timbre").font(.system(size: 64, weight: .semibold)).tracking(-1.6).foregroundStyle(ink)
                }
                .opacity(director.cardContentVisible ? 1 : 0)
                .scaleEffect(director.cardContentVisible ? 1 : 0.94)
                .blur(radius: director.cardContentVisible ? 0 : 10)
            }
        }
    }

    /// A slice of menu bar with Timbre's icon, and the real popup hanging from it.
    private var menuScene: some View {
        VStack(alignment: .trailing, spacing: 6) {
            HStack(spacing: 16) {
                Spacer()
                Image(systemName: "wifi").font(.system(size: 13, weight: .semibold))
                Image(nsImage: MenuBarGlyph.image(dimmed: false)).renderingMode(.template)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.black.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                Text("Tue 9:41").font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 18).frame(height: 30)
            .background(.ultraThinMaterial)
            MenuBarPanel(headphones: headphones, playback: playback, reverb: reverb)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 30, y: 14)
                .padding(.trailing, 60)
            Spacer()
        }
    }
}

/// Captions sharpen in from a soft blur and drift up slightly.
private struct BlurIn: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .blur(radius: phase.isIdentity ? 0 : 14)
            .opacity(phase.isIdentity ? 1 : 0)
            .offset(y: phase.isIdentity ? 0 : 10)
            .scaleEffect(phase.isIdentity ? 1 : 1.04)
    }
}

/// The opening title: letters ripple up into place, a gentle wave keeps running
/// through the word, and faint rings spread out behind it like sound.
private struct WaveWordmark: View {
    let visible: Bool
    private let letters = Array("Timbre")

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                Canvas { drawing, size in
                    guard visible else { return }
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    for ring in 0..<3 {
                        let phase = (t / 2.4 + Double(ring) / 3).truncatingRemainder(dividingBy: 1)
                        let r = 70 + phase * 520
                        drawing.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                                       with: .color(.white.opacity((1 - phase) * 0.16)), lineWidth: 1.5)
                    }
                }
                HStack(spacing: -2) {
                    ForEach(letters.indices, id: \.self) { index in
                        Text(String(letters[index]))
                            .font(.system(size: 92, weight: .semibold))
                            .foregroundStyle(.white)
                            .offset(y: visible ? sin(t * 2.6 - Double(index) * 0.7) * 5 : 46)
                            .opacity(visible ? 1 : 0)
                            .blur(radius: visible ? 0 : 10)
                            .animation(.spring(response: 0.7, dampingFraction: 0.72).delay(Double(index) * 0.08), value: visible)
                    }
                }
            }
        }
    }
}

/// Promo mode's stage: a borderless 1280×720 pt window (2560×1440 px on Retina),
/// owned by Timbre rather than SwiftUI, so nothing resizes or restyles it while
/// it's being recorded.
final class PromoWindow: NSWindow {
    @MainActor static private(set) var current: PromoWindow?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    @MainActor
    static func present<Content: View>(_ content: Content) {
        guard current == nil else { return }
        let window = PromoWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                                 styleMask: [.borderless], backing: .buffered, defer: false)
        current = window // registered before the hosted view appears and asks for it
        window.contentView = NSHostingView(rootView: content.frame(width: 1280, height: 720))
        window.isReleasedWhenClosed = false
        window.center()
        // Hide the regular window; the promo plays here instead.
        for other in NSApp.windows where other !== window && other.canBecomeMain { other.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}
