import SwiftUI
import TimbreDesign
import TimbreAudio
import SonyHeadphonesKit

@main
struct TimbreApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    // Owned by the app, so each is created exactly once.
    @State private var headphones: HeadphonesController
    @State private var playback: PlaybackMonitor
    @State private var reverb: ReverbEngine
    @State private var nowPlaying: NowPlaying
    @State private var macEqualizer: MacEqualizer
    @State private var remote: RemoteServer
    private let autoConnector: AutoConnector
    private let statusBar: StatusBarController

    init() {
        let headphones = HeadphonesController()
        let playback = PlaybackMonitor()
        let reverb = ReverbEngine()
        _headphones = State(initialValue: headphones)
        _playback = State(initialValue: playback)
        _reverb = State(initialValue: reverb)
        // AirPods and the Mac's own speakers have no equalizer to control, so theirs runs in Timbre's effects.
        let macEqualizer = MacEqualizer()
        _macEqualizer = State(initialValue: macEqualizer)
        SoundOutput.route(macEqualizer, playback: playback, reverb: reverb)
        let nowPlaying = NowPlaying()
        _nowPlaying = State(initialValue: nowPlaying)
        _remote = State(initialValue: RemoteServer(headphones: headphones, playback: playback, reverb: reverb,
                                                   macEqualizer: macEqualizer, nowPlaying: nowPlaying))
        autoConnector = AutoConnector(headphones: headphones, playback: playback, reverb: reverb)
        statusBar = StatusBarController(headphones: headphones, playback: playback, reverb: reverb, nowPlaying: nowPlaying)
        BackgroundMode.watchMainWindow()
    }

    var body: some Scene {
        Window("Timbre", id: "main") {
            RemoteView(headphones: headphones, playback: playback, reverb: reverb, nowPlaying: nowPlaying, macEqualizer: macEqualizer,
                       remote: remote)
        }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentMinSize)
            .defaultSize(width: 860, height: 580)
            // Opened at login: menu bar only until the window is asked for.
            .defaultLaunchBehavior(BackgroundMode.launchedAtLogin ? .suppressed : .presented)
            .commands {
                CommandGroup(replacing: .appInfo) {
                    AboutCommand()
                    Button("Check for Updates…") { Updates.check() }
                }
                // The ⋯ menu's switches, also in the app menu: reachable from the keyboard and with VoiceOver.
                CommandGroup(after: .appInfo) {
                    Divider()
                    Toggle("Open at Login", isOn: Binding(get: { BackgroundMode.opensAtLogin }, set: { BackgroundMode.setOpensAtLogin($0) }))
                    Toggle("iPhone Remote", isOn: Binding(get: { remote.enabled }, set: { remote.enabled = $0 }))
                    Button("Turn On Timbre for Safari…") { SafariExtension.openSettings() }
                }
            }
        Window("About Timbre", id: "about") { AboutView() }
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentSize)
    }
}

enum PanelTab: String, CaseIterable, Identifiable {
    case equalizer, effects, spatial
    var id: String { rawValue }
    var title: String {
        switch self {
        case .equalizer: "Equalizer"
        case .effects: "Effects"
        case .spatial: "Spatial"
        }
    }
    var symbol: String {
        switch self {
        case .equalizer: "slider.vertical.3"
        case .effects: "sparkles"
        case .spatial: "dot.radiowaves.left.and.right"
        }
    }
}

struct RemoteView: View {
    @Bindable var headphones: HeadphonesController
    var playback: PlaybackMonitor
    @Bindable var reverb: ReverbEngine
    var nowPlaying: NowPlaying
    var macEqualizer: MacEqualizer
    var remote: RemoteServer? = nil
    /// True for the copy of this view hosted in promo mode's own fixed window.
    var promoHost = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openWindow) private var openWindow
    @State private var tab: PanelTab = .equalizer
    /// Height of the volume and listening-mode controls under the stage, so the launch can
    /// start the headphones in the middle of the window.
    @State private var quickSoundHeight: CGFloat = 0
    /// Set when launched in promo mode (TIMBRE_DEMO=1).
    @State private var promo: PromoDirector? = PromoDirector.isRequested ? PromoDirector() : nil
    /// Launch sequence: the headphones arrive large and centred, then settle left
    /// while the controls appear.
    @State private var settled = false
    @State private var chromeVisible = false
    /// Set once the launch sequence has finished.
    @State private var introPlayed = false
    @State private var showingTutorial = false
    /// The headphones on the stage: guessed from the sound output at launch, then
    /// whichever headphones connect.
    @State private var artwork = StageArtwork.atLaunch()
    /// Bumped to rebuild the stage and replay the launch (development only).
    @State private var introRun = 0
    private let ink = Palette.ink
    /// Playing through the Mac's own speakers (or anything that isn't supported headphones).
    private var onMac: Bool { SoundOutput.isMac(playback) }
    /// The panel grows with the window, from 300 pt up to 400 pt, scaling its controls with it.
    private static func panelWidth(for windowWidth: CGFloat) -> CGFloat { min(400, max(300, windowWidth * 0.34)) }
    private static let spacing: CGFloat = 20
    /// Headphones at rest are this fraction of the stage they're given.
    private static let restScale: CGFloat = 0.7
    /// The player shortcuts beside the stage, and the gap to them.
    private static let shortcutsWidth: CGFloat = 64 + 8
    private static let quickSoundSpacing: CGFloat = 14
    private var showsShortcuts: Bool { !NowPlaying.startablePlayers.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 7) {
                    Image(systemName: "waveform").scaledFont(13, .semibold)
                    Text("TIMBRE").scaledFont(11, .semibold).tracking(4)
                }
                Spacer()
                ConnectionBadge(headphones: headphones, macOutput: onMac ? playback.outputName ?? "Mac speakers" : nil)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassEffect(.regular, in: .capsule)
            }
            .padding(.horizontal, 30).padding(.top, 26)
            .opacity(chromeVisible ? 1 : 0)

            GeometryReader { geo in
                if geo.size.width >= 640 {
                    let panelWidth = Self.panelWidth(for: geo.size.width)
                    let stageWidth = geo.size.width - panelWidth - Self.spacing
                    // The headphones' own share of the left side: the shortcuts sit beside them and
                    // volume below.
                    let stageSize = CGSize(width: stageWidth - (showsShortcuts ? Self.shortcutsWidth : 0),
                                           height: geo.size.height - quickSoundHeight - Self.quickSoundSpacing)
                    // No taller than wide, so volume sits right under the picture; the two are
                    // centred together.
                    let stageHeight = max(160, min(stageSize.height, stageSize.width * 0.95))
                    HStack(spacing: Self.spacing) {
                        VStack(spacing: Self.quickSoundSpacing) {
                            HStack(spacing: 8) {
                                stage(fill: Self.restScale)
                                    .id(introRun)
                                    .scaleEffect(settled ? 1 : 1 / Self.restScale)
                                    // The launch starts them in the middle of the window.
                                    .offset(x: settled ? 0 : (geo.size.width - stageSize.width) / 2,
                                            y: settled ? 0 : (quickSoundHeight + Self.quickSoundSpacing) / 2)
                                if showsShortcuts { PlayerShortcuts(nowPlaying: nowPlaying).opacity(chromeVisible ? 1 : 0) }
                            }
                            .frame(height: stageHeight)
                            underStage
                                .frame(maxWidth: 440)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { quickSoundHeight = $0 }
                                .opacity(chromeVisible ? 1 : 0)
                        }
                        .frame(width: stageWidth, height: geo.size.height)
                        .zIndex(1)
                        ScrollView {
                            panel(width: panelWidth).frame(minHeight: geo.size.height)
                        }
                        // Fades the bottom edge when controls continue below it.
                        .scrollIndicators(.automatic).scrollEdgeEffectStyle(.soft, for: .bottom)
                        .frame(width: panelWidth)
                    }
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                stage(fill: 0.85)
                                if showsShortcuts { PlayerShortcuts(nowPlaying: nowPlaying).opacity(chromeVisible ? 1 : 0) }
                            }
                            .frame(height: min(geo.size.width * 0.5, 260))
                            underStage
                                .frame(width: 300).padding(.bottom, 6)
                                .opacity(chromeVisible ? 1 : 0)
                            panel(width: 300)
                        }.frame(maxWidth: .infinity).padding(.bottom, 12)
                    }
                    // Fades the bottom edge when controls continue below it.
                    .scrollIndicators(.automatic).scrollEdgeEffectStyle(.soft, for: .bottom)
                }
            }
            .padding(.horizontal, 24).padding(.top, 8)

            HStack {
                Text(onMac ? (playback.outputName ?? artwork.label)
                     : headphones.brand == .sony ? headphones.color.map { "\(headphones.productName) · \($0.label.uppercased())" } ?? headphones.productName
                     : headphones.productName)
                    .scaledFont(10, .medium).tracking(1.5).inkText(0.6)
                    .lineLimit(1).layoutPriority(-1)
                Spacer(minLength: 12)
                Menu {
                    Button("Bluetooth Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!)
                    }
                    Button("Refresh Status") { headphones.refreshState() }.disabled(!headphones.isConnected)
                    Button("Reset Connection") { headphones.resetConnection() }
                    Divider()
                    Toggle("Open at Login", isOn: Binding(get: { BackgroundMode.opensAtLogin }, set: { BackgroundMode.setOpensAtLogin($0) }))
                        .help("Starts Timbre in the menu bar when you log in, without its window, so the menu bar and iPhone Remote are always ready.")
                    if let remote {
                        Toggle("iPhone Remote", isOn: Binding(get: { remote.enabled }, set: { remote.enabled = $0 }))
                        // Local Network access denied, or the port taken: say so where it's switched on.
                        if remote.enabled, let problem = remote.problem { Text(problem) }
                        if !remote.pairedPhones.isEmpty {
                            Menu("Paired iPhones") {
                                ForEach(remote.pairedPhones) { phone in
                                    Button("Forget “\(phone.name)”") { remote.forget(phone) }
                                }
                            }
                        }
                        Divider()
                    }
                    Button("Turn On Timbre for Safari…") { SafariExtension.openSettings() }
                        .help("Shows what's playing on music sites in Safari here, with play, pause, skip and seek.")
                    Button("Show Tutorial") { showingTutorial = true }
                    Button("Check for Updates…") { Updates.check() }
                    Button("About Timbre") { openWindow(id: "about") }
                    Toggle("Record Bluetooth Diagnostics", isOn: $headphones.protocolLoggingEnabled)
                    if headphones.isConnected || headphones.isBusy {
                        Divider()
                        Button("Disconnect") { headphones.disconnect() }
                    }
                } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden).buttonStyle(.glass).controlSize(.small).fixedSize()
                .accessibilityLabel("More").help("More")
            }
            .padding(.horizontal, 30).padding(.bottom, 16).padding(.top, 10)
            .opacity(chromeVisible ? 1 : 0)
        }
        .overlay {
            if showingTutorial {
                // Over the headphones, leaving the controls clear so each step can show its feature.
                GeometryReader { geo in
                    let content = geo.size.width - 48
                    let stageWidth = content >= 640 ? content - Self.panelWidth(for: content) - Self.spacing : content
                    TutorialCard(done: finishTutorial) { step in
                        switch step {
                        case 0: tab = .equalizer
                        case 1: tab = .effects
                        case 2: tab = .spatial
                        default: break // the card opens the menu bar popup itself
                        }
                    }
                    .position(x: 24 + stageWidth / 2, y: geo.size.height / 2)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: showingTutorial)
        .scaleEffect(promo?.zoom ?? 1, anchor: promo?.focus ?? .center)
        .overlay {
            if let promo { PromoOverlay(director: promo, headphones: headphones, playback: playback, reverb: reverb) }
        }
        .clipped()
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("app.timbre.replayIntro"))) { _ in
            // Development aid (TIMBRE_DEV=1, in builds made with TIMBRE_DEV_TOOLS=1): replays the launch so
            // it can be checked without relaunching.
            #if TIMBRE_DEV_TOOLS
            guard ProcessInfo.processInfo.environment["TIMBRE_DEV"] == "1" else { return }
            settled = false; chromeVisible = false; introPlayed = false
            introRun += 1
            DispatchQueue.main.async { launch() }
            #endif
        }
        .onChange(of: StageArtwork.current(for: headphones, playback: playback), initial: true) { _, shown in
            guard promo == nil, let shown else { return }
            shown.remember(address: shown.kind == .mac ? nil : headphones.currentAddress)
            if shown != artwork { artwork = shown }
        }
        .frame(minWidth: 520, minHeight: 520)
        .foregroundStyle(ink)
        .background(Palette.canvas)
        .preferredColorScheme(.light)
        .onAppear {
            StatusBarController.shared?.openMainWindow = { [openWindow] in openWindow(id: "main") }
            BackgroundMode.mainWindowShown()
            if let promo, promoHost {
                // Promo mode starts recording first, then runs the launch itself.
                promo.start(headphones: headphones, reverb: reverb, launch: launch) { newTab in
                    withAnimation(.easeInOut(duration: 0.25)) { tab = newTab }
                }
            } else if promo != nil {
                // Play the promo in a fixed window SwiftUI can't resize or restyle mid-recording.
                PromoWindow.present(RemoteView(headphones: headphones, playback: playback, reverb: reverb,
                                               nowPlaying: nowPlaying, macEqualizer: macEqualizer, promoHost: true))
            } else {
                launch()
            }
        }
    }

    private func finishTutorial() {
        showingTutorial = false
        UserDefaults.standard.set(true, forKey: "tutorialSeen")
    }

    /// A beat before the headphones rise into view.
    private var introDelay: Double { promo != nil ? PromoDirector.introDelay : (reduceMotion ? 0 : 0.15) }

    private func launch() {
        if reduceMotion {
            settled = true
            withAnimation(.easeOut(duration: 0.3).delay(introDelay)) { chromeVisible = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + introDelay + 0.4) {
                introPlayed = true
                if promo == nil, !UserDefaults.standard.bool(forKey: "tutorialSeen") { showingTutorial = true }
            }
            return
        }
        // The stage's own reveal brings the headphones up large in the centre;
        // then they glide into place as the controls follow. Earbuds first come out
        // of their case, which takes a little longer.
        let caseTime = artwork.hasCase && promo == nil ? CaseIntroView.caseLeaves - 0.55 : 0
        withAnimation(.spring(response: 1.0, dampingFraction: 0.86).delay(introDelay + 1.55 + caseTime)) { settled = true }
        withAnimation(.easeOut(duration: 0.7).delay(introDelay + 1.85 + caseTime)) { chromeVisible = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + introDelay + 2.6 + caseTime) {
            introPlayed = true
            if promo == nil, !UserDefaults.standard.bool(forKey: "tutorialSeen") { showingTutorial = true }
        }
    }

    /// Under the stage, as on the iPhone: volume and the listening mode, then what's playing.
    private var underStage: some View {
        VStack(spacing: 12) {
            QuickSound(headphones: headphones, onMac: onMac)
            NowPlayingBar(nowPlaying: nowPlaying)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: nowPlaying.track)
    }

    /// The headphones (or the Mac) floating on their stage.
    private func stage(fill: CGFloat) -> some View {
        HeadphoneStage(isPlaying: playback.isPlaying, reduceMotion: reduceMotion, fill: fill,
                       revealDelay: introDelay, animatesReveal: !introPlayed, finish: promo?.finishOverride ?? headphones.color,
                       blur: promo?.stageBlur ?? 0, artwork: artwork)
            .opacity(promo.map { 1 - Double($0.stageBlur) / 20 } ?? 1)
    }

    private func panel(width: CGFloat) -> some View {
        VStack(spacing: 12) {
            GlassTabs(selection: $tab, reduceMotion: reduceMotion).frame(width: width - 16)
            Group {
                switch tab {
                case .equalizer:
                    let source: any EqualizerSource = SoundOutput.usesMacEqualizer(playback) ? macEqualizer : headphones
                    EqualizerPanel(headphones: headphones, source: source).id(ObjectIdentifier(source))
                case .effects: effectsTab
                case .spatial: spatialTab
                }
            }
            .frame(width: width)
            .transition(.opacity)
        }
        .environment(\.uiScale, width / 300)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: tab)
        .opacity(chromeVisible ? 1 : 0)
        .offset(x: chromeVisible || reduceMotion ? 0 : 28)
    }

    /// Out-of-the-head sound, placed anywhere around the listener.
    private var spatialTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel(text: "SPATIAL SOUND")
                    .help("Places Mac audio in a space around your head with Apple's 3D audio (HRTF), so it sounds out of your head instead of inside it.")
                Spacer()
                Toggle("Spatial sound", isOn: $reverb.spatialEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small).tint(ink)
            }
            // Width on one side of the map, orbit speed on the other while orbiting (as on the
            // iPhone); neither while spatial sound is off. The columns keep their room so the map
            // stays centred.
            HStack(spacing: 2) {
                ZStack {
                    if reverb.spatialEnabled {
                        SideSlider(value: reverb.spatialScene.width, range: 20...170, step: 5, title: "WIDTH",
                                   text: "\(Int(reverb.spatialScene.width))°", high: "arrow.left.and.line.vertical.and.arrow.right",
                                   low: "arrow.right.and.line.vertical.and.arrow.left",
                                   help: "How far apart the left and right sides of the music are.") { reverb.spatialScene.width = $0 }
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .frame(width: 40)
                SpatialMap(scene: $reverb.spatialScene, active: reverb.spatialEnabled, reduceMotion: reduceMotion, orbit: reverb.orbit) {
                    reverb.orbiting = false
                    if !reverb.spatialEnabled { reverb.spatialEnabled = true }
                }
                ZStack {
                    if reverb.spatialEnabled && reverb.orbiting {
                        SideSlider(value: 44 - reverb.orbitSeconds, range: 4...40, step: 1, title: "SPEED",
                                   text: "\(Int(reverb.orbitSeconds)) s", high: "hare.fill", low: "tortoise.fill",
                                   help: "How fast the sound circles around you.") { reverb.orbitSeconds = 44 - $0 }
                            .accessibilityLabel("Orbit speed")
                            .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                }
                .frame(width: 40)
            }
            .scaledHeight(250)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: reverb.spatialEnabled)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: reverb.orbiting)
            Text(reverb.orbiting ? "Orbiting around you" : "\(SpatialMap.describe(reverb.spatialScene.azimuth)) · \(String(format: "%.1f", reverb.spatialScene.distance)) m")
                .scaledFont(11, .medium).inkText(0.7)
                .frame(maxWidth: .infinity)
            SpatialPresetRow(reverb: reverb)
            if let note = reverb.shortNote {
                Text(note).scaledFont(10).inkText(0.5)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    /// Bass, reverb and pitch, all processed on the Mac for audio it plays through the XM6.
    private var effectsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            EffectSlider(title: "BASS", value: $reverb.bass, range: 0...18, step: 1,
                         text: reverb.bass < 0.1 ? "Off" : "+\(Int(reverb.bass)) dB",
                         help: "Adds clean bass, with a limiter that keeps kicks tidy. Higher settings lower overall loudness a little to make room.",
                         low: "speaker.fill", high: "b.circle.fill", reset: 0)
            Divider().opacity(0.5)
            VStack(alignment: .leading, spacing: 10) {
                EffectSlider(title: "REVERB", value: $reverb.amount, range: 0...1, step: nil,
                             text: ReverbEngine.reverbText(reverb.amount),
                             help: "Places the sound in a room or a concert hall.",
                             low: "person.fill", high: "building.columns.fill", reset: 0,
                             accessory: AnyView(ReverbEngineMenu(reverb: reverb)))
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(ReverbPreset.allCases) { preset in
                            PillowChoice(selected: reverb.preset == preset, centered: true, height: 34) { reverb.preset = preset } label: {
                                Text(preset.label).scaledFont(12, .medium)
                            }
                        }
                    }
                }
            }
            Divider().opacity(0.5)
            EffectSlider(title: "PITCH", value: $reverb.pitch, range: -6...6, step: 0.5,
                         text: PitchText.long(reverb.pitch),
                         help: "Raises or lowers pitch without changing speed. Lower pitch with Hall reverb gives a slowed + reverb sound.",
                         low: "arrow.down", high: "arrow.up", reset: 0)
            if abs(reverb.pitch) >= 0.01 {
                HStack {
                    Text("Natural voice").scaledFont(11, .medium).inkText(0.75)
                    Spacer()
                    Toggle("Natural voice", isOn: $reverb.pitchKeepsVoice).labelsHidden().toggleStyle(.switch)
                        .controlSize(.mini).tint(ink)
                }
                .help("Keeps singers sounding like themselves instead of chipmunk-high or giant-low. Off shifts everything alike.")
            }
            if let note = reverb.shortNote {
                Text(note).scaledFont(10).inkText(0.5)
                    .onTapGesture {
                        if reverb.status == .denied {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
                        }
                    }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

/// The reverb engine, as a small label next to REVERB that opens a menu to choose.
struct ReverbEngineMenu: View {
    @Bindable var reverb: ReverbEngine

    var body: some View {
        Menu {
            Picker("Reverb engine", selection: $reverb.engineKind) {
                Text("Convolution — real and modelled spaces").tag(ReverbEngineKind.convolution)
                Text("Classic — the original, smooth and dense").tag(ReverbEngineKind.algorithmic)
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 3) {
                Text(reverb.engineKind.label).scaledFont(10, .medium)
                Image(systemName: "chevron.up.chevron.down").scaledFont(7, .semibold)
            }
            .inkText(0.7)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Palette.ink.opacity(0.06), in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Reverb engine: Convolution plays the music through a recorded or modelled space; Classic is Timbre's original reverb.")
        .accessibilityLabel("Reverb engine, \(reverb.engineKind.label)")
    }
}
