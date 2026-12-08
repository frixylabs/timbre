import Foundation
import Network
import Testing
@testable import TimbreRemoteKit

/// A Mac host and an iPhone link talking over a real TCP connection on this machine.
@MainActor
final class Loopback {
    let listener: NWListener
    var host: RemoteHostSession?
    var hostEvents: [String] = []
    var hostMessages: [RemoteMessage] = []
    var phoneEvents: [String] = []
    var phoneMessages: [RemoteMessage] = []
    var stored: [String: Data] = [:]
    var allow = true
    var hostCode: String?
    var phoneCode: String?
    var phoneKey: Data?
    var onAuthenticated: ((RemoteHostSession) -> Void)?
    var onCommand: ((RemoteHostSession, RemoteCommand) -> Void)?
    /// Answer this many connections the way the helper does while Timbre isn't running.
    var launchingAnswers = 0
    /// Accept connections but never answer (a hung Timbre).
    var silent = false
    private var held: [NWConnection] = []

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.start(queue: .main)
    }

    private func accept(_ connection: NWConnection) {
        if silent { held.append(connection); connection.start(queue: .main); return }
        if launchingAnswers > 0 {
            launchingAnswers -= 1
            hostEvents.append("launching")
            RemoteLaunchAnswer.answer(connection, isPaired: { _ in true }) {}
            return
        }
        let session = RemoteHostSession(connection: connection, macID: "mac-1", macName: "Test Mac") { [weak self] in self?.stored[$0] }
        session.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .pairingRequest(_, let code, let decide): self.hostCode = code; self.hostEvents.append("request"); decide(self.allow)
            case .paired(let id, _, let key): self.stored[id] = key; self.hostEvents.append("paired")
            case .authenticated: self.hostEvents.append("authenticated"); self.onAuthenticated?(session)
            case .message(let message):
                self.hostMessages.append(message)
                if case .command(let command) = message { self.onCommand?(session, command) }
            case .closed: self.hostEvents.append("closed")
            }
        }
        host = session
        session.start()
    }

    func connect(phoneID: String, key: Data?) async throws -> RemoteLink {
        while listener.state != .ready || (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let connection = NWConnection(host: "127.0.0.1", port: listener.port!, using: .tcp)
        let link = RemoteLink(connection: connection, phoneID: phoneID, phoneName: "Test iPhone", key: key)
        link.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .pairingCode(let code): self.phoneCode = code
            case .paired(_, _, let key): self.phoneKey = key; self.phoneEvents.append("paired")
            case .connected: self.phoneEvents.append("connected")
            case .message(let message): self.phoneMessages.append(message)
            case .launching: self.phoneEvents.append("launching")
            case .refused: self.phoneEvents.append("refused")
            case .notRecognized: self.phoneEvents.append("notRecognized")
            case .closed: self.phoneEvents.append("closed")
            }
        }
        link.start()
        return link
    }

    func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }
}

let sampleState = RemoteState(
    macName: "Test Mac", output: .init(kind: .mac, name: "MacBook Pro Speakers"), headphones: nil, volume: 0.5,
    effects: .init(bass: 3, reverb: 0.4, reverbPreset: "hall", reverbEngine: "convolution", pitch: 0, pitchKeepsVoice: false),
    spatial: .init(enabled: false, azimuth: 0, distance: 1.5, width: 60, orbiting: false, orbitSeconds: 16),
    equalizer: .init(bandLabels: ["31"], minGain: -10, maxGain: 10, presets: [.init(code: 0, name: "Off")], presetCode: 0,
                     bands: [0], ready: true, status: "Off"),
    isPlaying: true, note: nil, artworkID: "mac")

@Suite("iPhone Remote")
@MainActor
struct RemoteTests {
    @Test("Pairing shows the same code on both sides, then messages flow both ways, encrypted")
    func pairing() async throws {
        let loop = try Loopback()
        let link = try await loop.connect(phoneID: "phone-1", key: nil)
        try await loop.wait { loop.phoneEvents.contains("connected") }
        #expect(loop.hostCode != nil && loop.hostCode == loop.phoneCode)
        #expect(loop.phoneKey != nil && loop.phoneKey == loop.stored["phone-1"])
        link.send(.reverb(0.7))
        loop.host?.send(.state(sampleState))
        try await loop.wait { !loop.hostMessages.isEmpty && !loop.phoneMessages.isEmpty }
        #expect(loop.hostMessages == [.command(.reverb(0.7))])
        #expect(loop.phoneMessages == [.state(sampleState)])
        link.close()
    }

    @Test("A paired iPhone reconnects with its key; an unknown or wrong key gets nowhere")
    func resume() async throws {
        let loop = try Loopback()
        loop.stored["phone-1"] = Data(repeating: 7, count: 32)
        let good = try await loop.connect(phoneID: "phone-1", key: Data(repeating: 7, count: 32))
        try await loop.wait { loop.phoneEvents.contains("connected") }
        good.send(.bass(6))
        try await loop.wait { !loop.hostMessages.isEmpty }
        #expect(loop.hostMessages == [.command(.bass(6))])
        good.close()

        // Someone who knows the iPhone's ID but not its key: the Mac drops their first message.
        loop.hostMessages = []; loop.phoneEvents = []; loop.hostEvents = []
        let impostor = try await loop.connect(phoneID: "phone-1", key: Data(repeating: 9, count: 32))
        try await loop.wait { loop.phoneEvents.contains("connected") }
        impostor.send(.bass(18))
        try await loop.wait { loop.hostEvents.contains("closed") }
        #expect(loop.hostMessages.isEmpty)

        loop.phoneEvents = []
        let unknown = try await loop.connect(phoneID: "phone-unknown", key: Data(repeating: 7, count: 32))
        try await loop.wait { loop.phoneEvents.contains("notRecognized") }
        #expect(loop.phoneEvents.contains("notRecognized"))
        unknown.close()
    }

    @Test("A pairing declined on the Mac stores nothing and accepts nothing")
    func declined() async throws {
        let loop = try Loopback()
        loop.allow = false
        let link = try await loop.connect(phoneID: "phone-2", key: nil)
        try await loop.wait { loop.phoneEvents.contains("refused") || loop.phoneEvents.contains("closed") }
        link.send(.bass(18))
        try await Task.sleep(for: .milliseconds(100))
        #expect(loop.stored.isEmpty)
        #expect(loop.hostMessages.isEmpty)
        #expect(!loop.phoneEvents.contains("connected"))
    }

    @Test("The pairing code is six digits, grouped three and three")
    func codeFormat() {
        let code = RemoteCrypto.code(for: .init(size: .bits256))
        #expect(code.count == 7 && code.dropFirst(3).first == " ")
        let digits = code.replacingOccurrences(of: " ", with: "")
        #expect(digits.allSatisfy { $0.isNumber })
    }
}

@Suite("iPhone widgets")
@MainActor
struct QuickVisitTests {
    @Test("A one-shot visit reads the state, applies one change, and returns the Mac's answer")
    func visit() async throws {
        let loop = try Loopback()
        loop.stored["phone-q"] = Data(repeating: 5, count: 32)
        // A Mac that sends its state on connect and again after each command.
        var volume = 0.5
        loop.onAuthenticated = { session in session.send(.state(sampleState.with(volume: volume))) }
        loop.onCommand = { session, command in
            if case .volume(let value) = command { volume = value }
            session.send(.state(sampleState.with(volume: volume)))
        }
        while loop.listener.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        let mac = PairedMac(macID: "mac-1", macName: "ignored", key: Data(repeating: 5, count: 32), phoneID: "phone-q")
        let state = try await RemoteQuick.visit(mac, endpoint: .hostPort(host: "127.0.0.1", port: loop.listener.port!)) { state in
            .volume((state.volume ?? 0) + 0.25)
        }
        #expect(state.volume == 0.75)
        #expect(volume == 0.75)
    }
}

extension RemoteState {
    func with(volume: Double) -> RemoteState { var copy = self; copy.volume = volume; return copy }
}

@Suite("iPhone widgets: when the Mac isn't simply there")
@MainActor
struct QuickVisitFailureTests {
    let key = Data(repeating: 5, count: 32)
    var mac: PairedMac { PairedMac(macID: "mac-1", macName: "ignored", key: key, phoneID: "phone-q") }

    func ready(_ loop: Loopback) async throws -> NWEndpoint {
        while loop.listener.state != .ready || (loop.listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        return .hostPort(host: "127.0.0.1", port: loop.listener.port!)
    }

    @Test("Timbre quit: the visit waits while the helper starts it, then makes the change")
    func waitsForTheHelper() async throws {
        let loop = try Loopback()
        loop.stored["phone-q"] = key
        loop.launchingAnswers = 2
        var volume = 0.5
        loop.onAuthenticated = { session in session.send(.state(sampleState.with(volume: volume))) }
        loop.onCommand = { session, command in
            if case .volume(let value) = command { volume = value }
            session.send(.state(sampleState.with(volume: volume)))
        }
        let endpoint = try await ready(loop)
        let started = ContinuousClock.now
        let state = try await RemoteQuick.visit(mac, endpoint: endpoint, timeout: .seconds(3), startup: .seconds(10)) {
            .volume(($0.volume ?? 0) + 0.0625)
        }
        #expect(loop.hostEvents.filter { $0 == "launching" }.count == 2)
        #expect(state.volume == 0.5625)
        #expect(ContinuousClock.now - started < .seconds(8))
    }

    @Test("Timbre never comes up: the visit gives up after the startup time")
    func helperButNoTimbre() async throws {
        let loop = try Loopback()
        loop.launchingAnswers = 1_000
        let endpoint = try await ready(loop)
        let started = ContinuousClock.now
        await #expect(throws: RemoteQuickError.launching) {
            _ = try await RemoteQuick.visit(mac, endpoint: endpoint, timeout: .seconds(2), startup: .seconds(3))
        }
        #expect(ContinuousClock.now - started < .seconds(7))
    }

    @Test("A Mac that forgot this iPhone: not recognized, nothing changed")
    func refused() async throws {
        let loop = try Loopback()
        let endpoint = try await ready(loop)
        // The refusal isn't authenticated, so it's reported as "not recognized" and the pairing stays.
        await #expect(throws: RemoteQuickError.notRecognized) {
            _ = try await RemoteQuick.visit(mac, endpoint: endpoint, timeout: .seconds(2)) { _ in .volume(1) }
        }
        #expect(loop.hostMessages.isEmpty)
    }

    @Test("Nobody listening: unreachable, within the timeout")
    func nobodyListening() async throws {
        let loop = try Loopback()
        let endpoint = try await ready(loop)
        loop.listener.cancel()
        try await Task.sleep(for: .milliseconds(100))
        let started = ContinuousClock.now
        await #expect(throws: RemoteQuickError.unreachable) {
            _ = try await RemoteQuick.visit(mac, endpoint: endpoint, timeout: .seconds(2))
        }
        #expect(ContinuousClock.now - started < .seconds(4))
    }

    @Test("Timbre hung (accepts, never answers): unreachable, within the timeout")
    func silentMac() async throws {
        let loop = try Loopback()
        loop.silent = true
        let endpoint = try await ready(loop)
        let started = ContinuousClock.now
        await #expect(throws: RemoteQuickError.unreachable) {
            _ = try await RemoteQuick.visit(mac, endpoint: endpoint, timeout: .seconds(2))
        }
        #expect(ContinuousClock.now - started < .seconds(4))
    }

    @Test("A state that was already on its way (a track tick) isn't taken for the Mac's answer")
    func unrelatedStateFirst() async throws {
        let loop = try Loopback()
        loop.stored["phone-q"] = key
        var volume = 0.5
        loop.onAuthenticated = { session in session.send(.state(sampleState.with(volume: volume))) }
        loop.onCommand = { session, command in
            // The Mac's 1-second now-playing update left just before the command arrived.
            var tick = sampleState.with(volume: volume)
            tick.note = "position tick"
            session.send(.state(tick))
            if case .volume(let value) = command { volume = value }
            session.send(.state(sampleState.with(volume: volume)))
        }
        let endpoint = try await ready(loop)
        let state = try await RemoteQuick.visit(mac, endpoint: endpoint, timeout: .seconds(3)) { .volume(($0.volume ?? 0) + 0.25) }
        #expect(volume == 0.75)
        #expect(state.volume == 0.75)
    }
}
