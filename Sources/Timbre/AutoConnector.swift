import AppKit
import Observation
import SonyHeadphonesKit

/// Connects without a button: at launch, whenever supported headphones become the
/// Mac's sound output, when the app is brought forward, and again after a failed
/// attempt: 5, 15 and 30 seconds later, then every minute while they are the sound
/// output. Sony headphones accept one controller at a time, so this takes over
/// as soon as another (Sound Connect on a phone) lets go. With Sony and AirPods
/// both connected, it follows whichever the Mac plays through. Lives for the whole
/// app, so it works from the menu bar with no window open.
@MainActor
final class AutoConnector {
    private let headphones: HeadphonesController
    private let playback: PlaybackMonitor
    private let reverb: ReverbEngine
    private var retries = 0
    private var signalSources: [DispatchSourceSignal] = []
    private var retryTask: Task<Void, Never>?
    private static let retryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(30)]

    init(headphones: HeadphonesController, playback: PlaybackMonitor, reverb: ReverbEngine) {
        self.headphones = headphones
        self.playback = playback
        self.reverb = reverb
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.connectIfNeeded() }
        }
        // Close the control channel on every quit. A channel left open by a process that
        // died makes the headphones ignore new requests until the link is reset.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.headphones.disconnect()
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
        }
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            source.resume()
            signalSources.append(source)
        }
        headphones.preferredOutputUID = playback.outputUID
        watchOutput()
        watchConnection()
        Task { self.connectIfNeeded() }
    }

    private func watchOutput() {
        withObservationTracking { _ = (playback.headphonesAreOutput, playback.outputUID) } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchOutput()
                self.headphones.preferredOutputUID = self.playback.outputUID
                guard self.playback.headphonesAreOutput else { return }
                if self.isControllingOtherHeadphones {
                    // The Mac now plays through the other headphones: control those instead.
                    self.headphones.disconnect()
                    self.headphones.autoConnect()
                } else {
                    self.connectIfNeeded()
                }
            }
        }
    }

    /// True when connected to one pair while the Mac plays through another supported pair.
    private var isControllingOtherHeadphones: Bool {
        guard headphones.isConnected || headphones.isBusy, let address = headphones.currentAddress,
              let uid = playback.outputUID else { return false }
        return !HeadphonesRegistry.matches(uid: uid, address: address)
    }

    private func watchConnection() {
        withObservationTracking { _ = headphones.connectionState } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchConnection()
                switch self.headphones.connectionState {
                case .connected:
                    self.retries = 0; self.retryTask?.cancel()
                    // Discovery may have just identified a renamed XM6 by its hardware IDs.
                    self.playback.recheck()
                    self.reverb.update()
                case .failed: self.scheduleRetry()
                default: break
                }
            }
        }
    }

    private func scheduleRetry() {
        guard playback.headphonesAreOutput else { return }
        let delay = retries < Self.retryDelays.count ? Self.retryDelays[retries] : .seconds(60)
        retries += 1
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.connectIfNeeded()
        }
    }

    func connectIfNeeded() {
        guard !headphones.isConnected, !headphones.isBusy else { return }
        headphones.autoConnect()
    }
}
