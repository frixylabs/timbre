import AirPodsKit
import Foundation
import CoreBluetooth
import Observation

/// Orchestrates the connection lifecycle, the stop-and-wait sequence-number/ACK
/// handshake, and the outbound command queue for a single Sony headset, and exposes
/// the decoded device state as observable properties for SwiftUI.
///
/// Sequence-number handling mirrors Gadgetbridge's `SonyHeadphonesProtocol.java`
/// exactly: a single shared alternating bit. We encode our own commands with the
/// current value; when the device ACKs, we adopt the ACK's sequence number as the new
/// current value. When the device sends us an unsolicited RET/NOTIFY, we reply with an
/// ACK carrying the complement of our current value.
/// What the Mac is playing through.
public enum OutputKind: Equatable, Sendable {
    case sony
    /// AirPods, with their Bluetooth product ID when macOS knows it.
    case airPods(productID: UInt16?)
    /// The Mac's own speakers, or any other output Timbre has no controls for.
    case other

    public var isHeadphones: Bool { self != .other }
}

/// Recognises supported headphones among the Mac's sound outputs, by the IDs macOS
/// keeps for the Bluetooth device behind an output, by name, or by an address seen
/// during discovery.
public enum HeadphonesRegistry {
    nonisolated(unsafe) public static var addresses: Set<String> = []

    public static func kind(name: String, uid: String) -> OutputKind {
        if let address = bluetoothAddress(in: uid), let ids = AirPodsDevice.identity(address: address) {
            if ids.vendor == 0x054c { return .sony }
            if AirPodsModel.identify(vendor: ids.vendor, product: ids.product) != nil { return .airPods(productID: ids.product) }
        }
        if HeadphoneModel.identify(name: name) != nil { return .sony }
        if name.localizedCaseInsensitiveContains("AirPods") { return .airPods(productID: nil) }
        if addresses.contains(where: { matches(uid: uid, address: $0) }) { return .airPods(productID: nil) }
        return .other
    }

    /// True when a Core Audio output is supported headphones.
    public static func isSupportedOutput(name: String, uid: String) -> Bool { kind(name: name, uid: uid).isHeadphones }

    /// True when a Core Audio device UID belongs to the Bluetooth device at `address`.
    public static func matches(uid: String, address: String) -> Bool {
        normalize(uid).contains(normalize(address))
    }

    /// The Bluetooth address in a Core Audio device UID such as "aa-bb-cc-dd-ee-ff:output".
    public static func bluetoothAddress(in uid: String) -> String? {
        let candidate = uid.split(separator: ":").first.map(String.init) ?? uid
        let parts = candidate.split(separator: "-")
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return normalize(candidate)
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: ":", with: "-")
    }
}

@MainActor
@Observable
public final class HeadphonesController {
    public private(set) var connectionState: ConnectionState = .disconnected
    public private(set) var deviceName: String?
    public private(set) var model: HeadphoneModel = .xm6
    public private(set) var protocolVersion: ProtocolVersion = .unknown
    public private(set) var pairedDevices: [PairedDeviceInfo] = []

    public private(set) var ambientSound: AmbientSoundState?
    public private(set) var volume: Int?
    public private(set) var battery: BatteryStatus?
    public private(set) var speakToChatEnabled: Bool?
    public private(set) var speakToChatConfig: SpeakToChatConfigState?
    public private(set) var automaticPowerOff: AutomaticPowerOffMode?
    public private(set) var pauseWhenTakenOff: Bool?
    public private(set) var equalizer: EqualizerState?
    public private(set) var listeningMode: ListeningMode?
    public private(set) var bgmRoomSize: BGMRoomSize?
    public private(set) var devices: [MultipointDevice]?

    /// Sony headphones over their control channel, or Apple headphones over theirs.
    public private(set) var brand: HeadphonesBrand = .sony
    /// The AirPods in use, while `brand` is `.apple`.
    public private(set) var airPodsModel: AirPodsModel?
    /// The AirPods' noise control as they last reported it.
    public private(set) var airPodsListeningMode: AirPodsListeningMode?
    /// True once the AirPods' control channel is open, so noise control works.
    public private(set) var airPodsControlOpen = false
    /// Bluetooth address of the headphones being controlled.
    public private(set) var currentAddress: String?
    /// The Mac's sound output, so that with Sony and AirPods both connected the
    /// ones being listened to are the ones controlled.
    @ObservationIgnored public var preferredOutputUID: String?

    /// Raw BGM/cinema flags as last reported; listeningMode is derived from them.
    @ObservationIgnored private var bgmEnabled = false
    @ObservationIgnored private var cinemaEnabled = false
    public private(set) var lastError: String?
    /// True when no supported headphones are paired with this Mac, so the UI can
    /// guide the user to pair them instead of showing a connection error.
    public private(set) var needsPairing = false
    /// The headphones' own finish, remembered so the app shows it before connecting.
    public private(set) var color: HeadphoneColor? = HeadphoneColor(rawValue: UInt8(UserDefaults.standard.integer(forKey: "headphoneColor")))
    /// Set when the headphones connected but didn't report some state within a few
    /// seconds. The UI uses this to stop showing spinners and offer optimistic
    /// controls instead (writes still work even when the initial read was ignored).
    public private(set) var initialStateTimedOut = false

    /// Persists across launches; when off, the protocol log does zero disk I/O.
    public var protocolLoggingEnabled: Bool {
        didSet {
            UserDefaults.standard.set(protocolLoggingEnabled, forKey: "protocolLoggingEnabled")
            protocolLog.isEnabled = protocolLoggingEnabled
        }
    }

    @ObservationIgnored private let readiness = BluetoothReadiness()
    @ObservationIgnored private let connection = RFCOMMConnection()
    @ObservationIgnored private let frameParser = FrameParser()
    @ObservationIgnored private let protocolLog = ProtocolLog()
    @ObservationIgnored private let airPods = AirPodsLink()
    @ObservationIgnored private var airPodsBatteryTask: Task<Void, Never>?

    @ObservationIgnored private var sequenceNumber: UInt8 = 0
    @ObservationIgnored private var outgoingQueue: [(SonyMessageType, [UInt8])] = []
    @ObservationIgnored private var awaitingAck = false
    @ObservationIgnored private var ackTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var initRetryTask: Task<Void, Never>?
    @ObservationIgnored private var stateTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var connectTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var equalizerWriteTask: Task<Void, Never>?
    @ObservationIgnored private var initRetryCount = 0
    @ObservationIgnored private var connectRetryCount = 0
    @ObservationIgnored private var connectTarget: (address: String, name: String?)?

    public init() {
        protocolLoggingEnabled = UserDefaults.standard.bool(forKey: "protocolLoggingEnabled")
        protocolLog.isEnabled = protocolLoggingEnabled
        connection.onEvent = { [weak self] event in
            guard let self else { return }
            Task { @MainActor in
                self.handle(event)
            }
        }
        airPods.onEvent = { [weak self] event in self?.handle(event) }
    }

    // MARK: - Public API

    public func refreshPairedDevices() {
        pairedDevices = RFCOMMConnection.pairedDevices()
    }

    /// Attempts to find and connect to a paired WH-1000XM6. If none is found by name,
    /// call `refreshPairedDevices()` and let the user pick manually via `connect(toAddress:)`.
    public func autoConnect() {
        guard connectionState != .searching else { return }
        connectionState = .searching
        lastError = nil
        readiness.onResult = { [weak self] outcome in
            Task { @MainActor in
                guard let self, self.connectionState == .searching else { return }
                switch outcome {
                case .ready:
                    self.discoverHeadphones()
                    return
                case .denied:
                    self.lastError = "Bluetooth access is off for Timbre. Turn it on in System Settings → Privacy & Security → Bluetooth."
                case .poweredOff:
                    self.lastError = "Bluetooth is off. Turn it on, then try again."
                case .timedOut:
                    // The permission was answered but macOS's Bluetooth daemon never passed it on.
                    // Seen with ad-hoc signed rebuilds; restarting bluetoothd clears it without a reboot.
                    self.lastError = "macOS hasn’t confirmed Bluetooth access yet. Quit and reopen Timbre; if it persists, restart Bluetooth (see README)."
                }
                self.connectionState = .failed(self.lastError ?? "")
            }
        }
        readiness.start()
    }

    private func discoverHeadphones() {
        // macOS may synchronously initialize its Bluetooth coordinator here.
        // Discover off the main thread so its callbacks can run and the UI stays responsive.
        Task { [weak self] in
            let (devices, connectedAirPods) = await Task.detached { (RFCOMMConnection.pairedDevices(), AirPodsDevice.connected()) }.value
            guard let self, self.connectionState == .searching else { return }
            self.pairedDevices = devices
            // Any XM6 or XM5, by hardware IDs or name; with several paired, the connected one.
            let sony = devices.filter(\.isSupported).sorted { $0.isConnected && !$1.isConnected }
            HeadphonesRegistry.addresses = Set(sony.map(\.id) + connectedAirPods.map(\.address))
            self.needsPairing = sony.isEmpty && connectedAirPods.isEmpty
            let output = self.preferredOutputUID
            let listening = output.flatMap { uid in connectedAirPods.first { HeadphonesRegistry.matches(uid: uid, address: $0.address) } }
            let sonyIsOutput = output.map { uid in sony.contains { HeadphonesRegistry.matches(uid: uid, address: $0.id) } } ?? false
            // The headphones the Mac plays through come first, then connected Sony, then connected AirPods.
            if let pods = listening ?? (sonyIsOutput || sony.first?.isConnected == true ? nil : connectedAirPods.first) {
                self.connectAirPods(pods)
            } else if let match = sony.first {
                self.connect(toAddress: match.id, name: match.name)
            } else {
                self.lastError = "No supported headphones are connected. Pair Sony WH-1000XM6 or WH-1000XM5, or AirPods, in Bluetooth settings; if they are paired, check Privacy & Security → Bluetooth for this app."
                self.connectionState = .failed(self.lastError ?? "")
            }
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard let self, self.connectionState == .searching else { return }
            self.lastError = "macOS Bluetooth discovery did not respond. Close and reopen the remote, then try again."
            self.connectionState = .failed(self.lastError ?? "")
        }
    }

    public func connect(toAddress address: String, name: String?) {
        leaveAirPods()
        currentAddress = address
        connectRetryCount = 0
        model = pairedDevices.first(where: { $0.id == address })?.model
            ?? HeadphoneModel.identify(name: name ?? "") ?? .xm6
        connectTarget = (address, name)
        attemptConnect()
    }

    private func attemptConnect() {
        guard let target = connectTarget else { return }
        // Tear down any live channel first; connecting on top of an open RFCOMM
        // channel leaks it and leaves two delegates fighting over one session.
        connection.disconnect()
        resetSessionState()
        deviceName = target.name
        connectionState = .connecting
        lastError = nil
        protocolLog.startSession(deviceName: target.name)
        connection.connect(toDeviceAddress: target.address)
        startConnectTimeout()
    }

    /// Nothing in the connect path (ACL link-up, SDP query, RFCOMM channel open) is
    /// guaranteed to call back: if the headset is busy talking to a phone, or the link
    /// is half-torn-down from a previous session, IOBluetooth simply goes quiet. Without
    /// this the UI spins on "Connecting…" forever. One silent retry covers the common
    /// stale-link case; after that, say so instead of pretending we're still working.
    private func startConnectTimeout() {
        connectTimeoutTask?.cancel()
        connectTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.handleConnectTimeout()
        }
    }

    private func handleConnectTimeout() {
        guard connectionState == .connecting || connectionState == .initializing else { return }
        protocolLog.note("timeout: no answer while \(connectionState == .connecting ? "opening the channel" : "waiting for the first reply")")
        guard connectRetryCount < 1 else {
            lastError = "The headphones didn\u{2019}t answer. Close Sound Connect if it\u{2019}s open on your phone (the XM6 takes one controller at a time), or reset the connection."
            connectionState = .failed(lastError ?? "")
            connection.disconnect()
            return
        }
        connectRetryCount += 1
        attemptConnect()
    }

    /// Reconnects the Bluetooth link to clear a stuck control channel, then connects.
    public func resetConnection() {
        if brand == .apple {
            disconnect(); autoConnect(); return
        }
        guard let target = connectTarget ?? RFCOMMConnection.findLikelyXM6().map({ ($0.id, $0.name) }) else {
            autoConnect(); return
        }
        connectRetryCount = 1 // the reset is the retry
        connectTarget = target
        resetSessionState()
        deviceName = target.name
        connectionState = .connecting
        lastError = nil
        protocolLog.startSession(deviceName: target.name)
        connection.resetLink(toDeviceAddress: target.address)
        // Link reset plus channel open can take longer than a plain connect.
        connectTimeoutTask?.cancel()
        connectTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.handleConnectTimeout()
        }
    }

    public func disconnect() {
        ackTimeoutTask?.cancel()
        initRetryTask?.cancel()
        stateTimeoutTask?.cancel()
        connectTimeoutTask?.cancel()
        equalizerWriteTask?.cancel()
        connectTarget = nil
        connection.disconnect()
        airPods.close()
        airPodsBatteryTask?.cancel()
        connectionState = .disconnected
    }

    /// Re-requests all device state (e.g. after the initial read timed out).
    public func refreshState() {
        guard connectionState == .connected else { return }
        if brand == .apple { readAirPodsBattery(); return }
        requestFullState()
    }

    // MARK: - Raw access (developer tooling)

    /// Called for every decoded inbound message; used by the XM6Probe tool.
    @ObservationIgnored public var rawMessageHandler: ((SonyMessageType, [UInt8]) -> Void)?

    /// Queues a raw payload; used by the XM6Probe tool to verify command layouts.
    public func sendRaw(_ payload: [UInt8], type: SonyMessageType = .command1) {
        enqueue(payload, type: type)
    }

    public func setVolume(_ level: Int) {
        guard connectionState == .connected, model.hasVolumeCommand, volume != nil else { return }
        // Keep the in-flight command, but replace unsent slider values so the
        // headphones follow the latest position instead of replaying a backlog.
        outgoingQueue.removeAll { type, payload in
            type == .command1 && payload.first == 0xa8 && payload.dropFirst().first == 0x20
        }
        enqueue([0xa8, 0x20, UInt8(max(0, min(30, level)))])
    }

    public func refreshVolume() {
        guard connectionState == .connected, model.hasVolumeCommand else { return }
        enqueue([0xa6, 0x20])
    }

    public func setAmbientSound(_ state: AmbientSoundState) {
        guard connectionState == .connected, ambientSound != nil else { return }
        enqueue(SonyCommands.buildAmbientSoundSet(state))
        enqueue(SonyCommands.buildAmbientSoundGet(subtype: state.subtype))
    }

    public func setSpeakToChatEnabled(_ enabled: Bool) {
        speakToChatEnabled = enabled
        enqueue(SonyCommands.buildSpeakToChatEnabledSet(enabled))
    }

    public func setSpeakToChatConfig(_ config: SpeakToChatConfigState) {
        speakToChatConfig = config
        enqueue(SonyCommands.buildSpeakToChatConfigSet(config))
    }

    public func setAutomaticPowerOff(_ mode: AutomaticPowerOffMode) {
        automaticPowerOff = mode
        enqueue(SonyCommands.buildAutomaticPowerOffSet(mode))
    }

    public func setPauseWhenTakenOff(_ enabled: Bool) {
        pauseWhenTakenOff = enabled
        enqueue(SonyCommands.buildPauseWhenTakenOffSet(enabled))
    }

    /// Writes a custom equalizer curve, coalescing rapid changes.
    ///
    /// Slider drags produce a continuous stream of values, and the protocol is
    /// stop-and-wait: one outstanding command at a time, each waiting for an ACK.
    /// Queueing every intermediate value would back the queue up for seconds after
    /// the user let go. Only the latest curve is ever in flight, so dragging stays
    /// responsive and the headphones follow within a moment of the slider settling.
    public func setEqualizerBands(_ bands: [Int]) {
        guard brand == .sony, connectionState == .connected, let equalizer,
              equalizer.subtype == model.equalizerSubtype, bands.count == model.bandCount else { return }
        outgoingQueue.removeAll { type, payload in
            type == .command1 && payload.first == 0x58 && payload.dropFirst().first == model.equalizerSubtype
        }
        enqueue(SonyCommands.buildEqualizerBandsSet(bands: bands, subtype: equalizer.subtype))
    }

    public func setEqualizerPreset(_ preset: EqualizerPreset) {
        guard brand == .sony, connectionState == .connected, let equalizer, equalizer.subtype == model.equalizerSubtype, model.equalizerPresets.contains(preset) else { return }
        equalizerWriteTask?.cancel()
        outgoingQueue.removeAll { type, payload in
            type == .command1 && payload.first == 0x58 && payload.dropFirst().first == model.equalizerSubtype
        }
        enqueue(SonyCommands.buildEqualizerPresetSet(code: preset.rawValue, subtype: equalizer.subtype))
        refreshEqualizer()
    }

    public func refreshEqualizer() {
        guard connectionState == .connected, brand == .sony else { return }
        enqueue(SonyCommands.buildEqualizerGet(subtype: model.equalizerSubtype))
    }

    public func setListeningMode(_ mode: ListeningMode) {
        guard model == .xm6, connectionState == .connected else { return }
        listeningMode = mode
        let roomSize = bgmRoomSize ?? .middle
        enqueue(SonyCommands.buildBGMModeSet(enabled: mode == .backgroundMusic, roomSize: roomSize))
        enqueue(SonyCommands.buildUpmixCinemaSet(enabled: mode == .cinema))
    }

    public func setBGMRoomSize(_ roomSize: BGMRoomSize) {
        guard model == .xm6, connectionState == .connected else { return }
        bgmRoomSize = roomSize
        enqueue(SonyCommands.buildBGMModeSet(enabled: listeningMode == .backgroundMusic, roomSize: roomSize))
    }

    /// Turns off Sony's Background Music and Cinema effects, which bypass the
    /// equalizer while they are on. The UI follows the replies.
    public func turnOffListeningEffects() {
        guard model == .xm6, connectionState == .connected, listeningMode != nil else { return }
        enqueue(SonyCommands.buildBGMModeSet(enabled: false, roomSize: bgmRoomSize ?? .middle))
        enqueue(SonyCommands.buildUpmixCinemaSet(enabled: false))
        if model == .xm6 {
            enqueue(SonyCommands.buildBGMModeGet())
            enqueue(SonyCommands.buildUpmixCinemaGet())
        }
    }

    /// Switch the active playback source to another connected device.
    public func switchPlayback(to device: MultipointDevice) {
        guard let payload = SonyCommands.buildSourceSwitchSet(macAddress: device.macAddress) else { return }
        devices = devices?.map { d in
            var d = d
            d.isPlayback = d.macAddress == device.macAddress
            return d
        }
        enqueue(payload, type: .command2)
        // The device pushes an updated list after a switch; ask anyway as a fallback.
        enqueue(SonyCommands.buildDeviceListGet(), type: .command2)
    }

    // MARK: - Connection events

    private func resetSessionState() {
        sequenceNumber = 0
        outgoingQueue.removeAll()
        awaitingAck = false
        ackTimeoutTask?.cancel()
        initRetryTask?.cancel()
        stateTimeoutTask?.cancel()
        connectTimeoutTask?.cancel()
        equalizerWriteTask?.cancel()
        initRetryCount = 0
        initialStateTimedOut = false
        frameParser.reset()
        ambientSound = nil
        battery = nil
        volume = nil
        speakToChatEnabled = nil
        speakToChatConfig = nil
        automaticPowerOff = nil
        pauseWhenTakenOff = nil
        equalizer = nil
        listeningMode = nil
        bgmRoomSize = nil
        devices = nil
        bgmEnabled = false
        cinemaEnabled = false
        protocolVersion = .unknown
        airPodsListeningMode = nil
    }

    private func handle(_ event: RFCOMMConnectionEvent) {
        // A Sony channel closing after a switch to AirPods says nothing about them.
        guard brand == .sony else { return }
        switch event {
        case .opened:
            connectionState = .initializing
            beginHandshake()

        case .closed:
            connectionState = .disconnected

        case .dataReceived(let bytes):
            protocolLog.log("RX", bytes)
            for message in frameParser.feed(bytes) {
                handle(message: message)
            }

        case .failed(let message):
            protocolLog.note("failed: \(message)")
            lastError = message
            connectionState = .failed(message)

        case .step(let step):
            protocolLog.note(step)
        }
    }

    private func beginHandshake() {
        initRetryCount = 0
        sendInitAttempt()
    }

    private func send(_ message: SonyMessage, note: String = "") {
        let bytes = message.encode()
        protocolLog.log("TX", bytes, note: note)
        connection.write(bytes)
    }

    private func sendInitAttempt() {
        awaitingAck = true
        send(SonyMessage(type: .command1, sequenceNumber: sequenceNumber, payload: SonyCommands.buildInit()), note: "init")

        initRetryTask?.cancel()
        initRetryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_250_000_000)
            guard let self, !Task.isCancelled else { return }
            self.retryInitIfNeeded()
        }
    }

    private func retryInitIfNeeded() {
        guard protocolVersion == .unknown else { return } // already got a reply
        guard initRetryCount < 2 else {
            lastError = "The headphones didn't respond to the connection handshake."
            connectionState = .failed(lastError ?? "")
            return
        }
        initRetryCount += 1
        awaitingAck = false
        sendInitAttempt()
    }

    // MARK: - Message handling

    private func handle(message: SonyMessage) {
        if message.type == .ack {
            guard message.sequenceNumber != sequenceNumber else {
                return // duplicate/unexpected ACK, ignore
            }
            sequenceNumber = message.sequenceNumber
            awaitingAck = false
            ackTimeoutTask?.cancel()
            sendNextQueuedCommand()
            return
        }

        guard !message.payload.isEmpty else { return }

        // Acknowledge receipt of this command from the device. The ACK must carry the
        // complement of the *received message's* sequence number (Gadgetbridge:
        // `encodeAck` = `1 - seq` of the incoming message), NOT our own outgoing
        // sequence counter -- using the wrong one makes the headset consider its
        // replies unacknowledged and it stops responding to further requests.
        let ackSeq = message.sequenceNumber ^ 0x01
        send(SonyMessage(type: .ack, sequenceNumber: ackSeq, payload: []), note: "ack")

        rawMessageHandler?(message.type, message.payload)

        guard let event = SonyEventDecoder.decode(payload: message.payload, messageType: message.type) else { return }
        apply(event)
    }

    private func apply(_ event: HeadphonesEvent) {
        switch event {
        case .protocolInfo(let version):
            protocolVersion = version
            initRetryTask?.cancel()
            connectTimeoutTask?.cancel()
            connectionState = .connected
            requestFullState()
            startStateTimeout()

        case .ambientSound(let state):
            ambientSound = state
        case .volume(let level):
            volume = level
        case .seriesAndColor(_, let code):
            if let finish = HeadphoneColor(rawValue: code) {
                color = finish
                UserDefaults.standard.set(Int(code), forKey: "headphoneColor")
            }
        case .battery(let status):
            battery = status
        case .speakToChatEnabled(let enabled):
            speakToChatEnabled = enabled
        case .speakToChatConfig(let config):
            speakToChatConfig = config
        case .automaticPowerOff(let mode):
            automaticPowerOff = mode
        case .pauseWhenTakenOff(let enabled):
            pauseWhenTakenOff = enabled
        case .equalizer(let state):
            equalizer = state
        case .bgmMode(let enabled, let roomSize):
            bgmEnabled = enabled
            bgmRoomSize = roomSize
            updateListeningMode()
        case .upmixCinema(let enabled):
            cinemaEnabled = enabled
            updateListeningMode()
        case .deviceList(let list):
            devices = list
        }
    }

    private func updateListeningMode() {
        listeningMode = bgmEnabled ? .backgroundMusic : (cinemaEnabled ? .cinema : .standard)
    }

    private func startStateTimeout() {
        stateTimeoutTask?.cancel()
        stateTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.ambientSound == nil || self.battery == nil {
                self.initialStateTimedOut = true
            }
        }
    }

    private func requestFullState() {
        enqueue([0x04, 0x03]) // series and colour
        // Ask for ambient sound in both known v2 dialects; the device answers whichever
        // it speaks and (per the reference implementation) ignores the other.
        enqueue(SonyCommands.buildAmbientSoundGet(subtype: model.ambientSubtype))
        enqueue(SonyCommands.buildBatteryGet())
        if model.hasVolumeCommand { enqueue([0xa6, 0x20]) }
        enqueue(SonyCommands.buildEqualizerGet(subtype: model.equalizerSubtype))
        if model == .xm6 {
            enqueue(SonyCommands.buildBGMModeGet())
            enqueue(SonyCommands.buildUpmixCinemaGet())
        }
    }

    // MARK: - Outbound queue

    private func enqueue(_ payload: [UInt8], type: SonyMessageType = .command1) {
        outgoingQueue.append((type, payload))
        if !awaitingAck {
            sendNextQueuedCommand()
        }
    }

    private func sendNextQueuedCommand() {
        guard !outgoingQueue.isEmpty else { return }
        let (type, payload) = outgoingQueue.removeFirst()
        awaitingAck = true
        send(SonyMessage(type: type, sequenceNumber: sequenceNumber, payload: payload))

        ackTimeoutTask?.cancel()
        ackTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.handleAckTimeout()
        }
    }

    private func handleAckTimeout() {
        guard awaitingAck else { return }
        // Give up waiting and move on; a stale reply arriving late will just be ignored
        // since it won't match the (by-then-advanced) expected sequence number.
        awaitingAck = false
        sendNextQueuedCommand()
    }
}

// MARK: - Shared controls (Sony and AirPods)

/// The shape of an equalizer: bands, their labels, the gain range and the presets.
public struct EqualizerLayout: Equatable, Sendable {
    public var bandCount: Int
    public var bandLabels: [String]
    public var gainRange: ClosedRange<Int>
    public var presets: [EqualizerPreset]

    /// Timbre's own equalizer, run on the Mac for headphones that have none to control.
    public static let mac = EqualizerLayout(
        bandCount: 10, bandLabels: ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"],
        gainRange: -10...10, presets: [.off, .bassBoost, .vocal, .bright, .mellow, .custom])

    /// Each Mac preset's curve, in dB per band.
    public static func macCurve(_ preset: EqualizerPreset) -> [Int]? {
        switch preset {
        case .off: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .bassBoost: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]
        case .vocal: [-2, -2, -1, 0, 2, 3, 3, 2, 0, -1]
        case .bright: [0, 0, 0, 0, 0, 1, 2, 3, 4, 4]
        case .mellow: [2, 2, 1, 1, 0, -1, -2, -3, -3, -4]
        default: nil
        }
    }
}

extension HeadphonesController {
    /// The product, e.g. "WH-1000XM6" or "AirPods Pro 2".
    public var productName: String {
        brand == .apple ? airPodsModel?.name ?? "AirPods" : model.rawValue
    }

    /// The noise-control choices these headphones offer, in display order.
    public var noiseModes: [NoiseControlMode] {
        switch brand {
        case .sony: [.noiseCancelling, .ambient, .off]
        case .apple: airPodsControlOpen ? airPodsModel?.listeningModes.map(NoiseControlMode.init) ?? [] : []
        }
    }

    /// The current noise control, nil until the headphones report it.
    public var noiseMode: NoiseControlMode? {
        switch brand {
        case .sony: ambientSound.map { NoiseControlMode($0.mode) }
        case .apple: airPodsListeningMode.map(NoiseControlMode.init)
        }
    }

    public func setNoiseMode(_ mode: NoiseControlMode) {
        guard connectionState == .connected else { return }
        switch brand {
        case .sony:
            guard var state = ambientSound, let sonyMode = mode.sony else { return }
            state.mode = sonyMode
            setAmbientSound(state)
        case .apple:
            guard let airPodsMode = mode.airPods, airPodsListeningMode != nil else { return }
            // Shown at once; the AirPods confirm (or correct) it straight after.
            airPodsListeningMode = airPodsMode
            airPods.setListeningMode(airPodsMode)
        }
    }

    /// True when the headphones' volume is the Mac's Bluetooth volume (no volume command).
    public var usesMacVolume: Bool { brand == .apple || !model.hasVolumeCommand }

    /// The headphones' own equalizer (Sony).
    public var equalizerLayout: EqualizerLayout {
        EqualizerLayout(bandCount: model.bandCount, bandLabels: model.bandLabels,
                        gainRange: model.gainRange, presets: model.equalizerPresets)
    }

    /// True when the headphones' equalizer can be changed now.
    public var equalizerReady: Bool {
        guard brand == .sony, connectionState == .connected, let equalizer else { return false }
        return equalizer.subtype == model.equalizerSubtype
    }

    // MARK: AirPods

    func connectAirPods(_ device: AirPodsDevice) {
        connection.disconnect()
        resetSessionState()
        brand = .apple
        airPodsModel = device.model
        deviceName = device.name
        currentAddress = device.address
        connectTarget = nil
        lastError = nil
        let control = AirPodsLink.noiseControlEnabled && device.model.hasNoiseControl
        // Without a control channel to open, they're ready now.
        connectionState = control ? .connecting : .connected
        airPods.start(address: device.address, control: control)
        readAirPodsBattery()
        airPodsBatteryTask?.cancel()
        airPodsBatteryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                self?.readAirPodsBattery()
            }
        }
    }

    /// Back to Sony: the AirPods session and the Mac equalizer end.
    func leaveAirPods() {
        guard brand == .apple else { return }
        airPods.close()
        airPodsBatteryTask?.cancel()
        brand = .sony
        airPodsModel = nil
    }

    func handle(_ event: AirPodsLink.Event) {
        guard brand == .apple else { return }
        switch event {
        case .opened:
            airPodsControlOpen = true
            connectionState = .connected
        case .controlUnavailable:
            // Still usable for battery, volume and effects; noise control stays hidden.
            airPodsControlOpen = false
            connectionState = .connected
        case .disconnected:
            airPodsControlOpen = false
            airPodsBatteryTask?.cancel()
            connectionState = .disconnected
        case .message(.listeningMode(let mode)):
            airPodsListeningMode = mode
        case .message(.battery(let parts)):
            apply(parts)
        case .message(.placement):
            break
        }
    }

    func readAirPodsBattery() {
        apply(airPods.cachedBatteries())
    }

    /// One figure for the badge: the emptier earbud (or the headphones' single battery).
    private func apply(_ parts: [AirPodsBattery]) {
        let worn = parts.filter { $0.component != .chargingCase }
        guard let lowest = worn.min(by: { $0.level < $1.level }) else { return }
        battery = BatteryStatus(level: lowest.level, isCharging: worn.contains(where: \.isCharging))
    }
}

extension NoiseControlMode {
    init(_ mode: AmbientSoundMode) {
        switch mode {
        case .noiseCancelling: self = .noiseCancelling
        case .ambientSound: self = .ambient
        case .off: self = .off
        }
    }

    init(_ mode: AirPodsListeningMode) {
        switch mode {
        case .noiseCancellation: self = .noiseCancelling
        case .transparency: self = .ambient
        case .adaptive: self = .adaptive
        case .off: self = .off
        }
    }

    var sony: AmbientSoundMode? {
        switch self {
        case .noiseCancelling: .noiseCancelling
        case .ambient: .ambientSound
        case .off: .off
        case .adaptive: nil
        }
    }

    var airPods: AirPodsListeningMode? {
        switch self {
        case .noiseCancelling: .noiseCancellation
        case .ambient: .transparency
        case .adaptive: .adaptive
        case .off: .off
        }
    }
}
