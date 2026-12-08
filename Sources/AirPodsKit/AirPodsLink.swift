import CoreBluetooth
import Foundation
import IOBluetooth
import ObjectiveC
import os

/// A connected pair of AirPods, as IOBluetooth sees them.
public struct AirPodsDevice: Equatable, Sendable {
    /// Bluetooth address string.
    public let address: String
    /// The name the user gave them.
    public let name: String
    public let model: AirPodsModel

    /// The Bluetooth vendor and product IDs of the paired device at `address`, as macOS
    /// recorded them; nil for devices it has no IDs for.
    public static func identity(address: String) -> (vendor: UInt16, product: UInt16)? {
        guard let device = IOBluetoothDevice(addressString: address) else { return nil }
        let vendor = device.number(for: "vendorID"), product = device.number(for: "productID")
        return vendor == 0 && product == 0 ? nil : (vendor, product)
    }

    /// Every Apple headphone currently connected to this Mac that Timbre knows.
    public static func connected() -> [AirPodsDevice] {
        guard let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return [] }
        return paired.compactMap { device in
            guard device.isConnected(), let address = device.addressString,
                  let model = AirPodsModel.identify(vendor: device.number(for: "vendorID"),
                                                    product: device.number(for: "productID")) else { return nil }
            return AirPodsDevice(address: address, name: device.name ?? model.name, model: model)
        }
    }
}

/// Noise control and battery for AirPods, over their own control channel.
///
/// macOS keeps its own session on the AirPods' control channel and offers no
/// public way in; its private one needs an entitlement only Apple's apps have.
/// AirPods do accept a second session on the same channel, though, which is how
/// this works: it opens the channel through the device's CoreBluetooth classic
/// peer (IOBluetooth's own L2CAP wrapper releases the channel the moment it
/// opens, on macOS 26), keeps it alive itself, and speaks AACP on it.
///
/// Every private piece is looked up at run time and checked, so if a macOS
/// update removes one, AirPods simply show as connected without noise control.
@MainActor
public final class AirPodsLink: NSObject, StreamDelegate {
    /// Off: on macOS 26, AirPods answered a second session only when it opened while
    /// they were connecting, racing macOS's own session; on AirPods already connected
    /// they ignored it. Until there's a dependable way in, Timbre doesn't open it.
    public static let noiseControlEnabled = false

    public enum Event: Sendable {
        /// The control channel is open; noise control works.
        case opened
        /// The AirPods are connected, but their control channel couldn't be opened.
        case controlUnavailable
        /// The AirPods left this Mac (for another device, the case, or out of range).
        case disconnected
        case message(AACPEvent)
    }

    public var onEvent: ((Event) -> Void)?
    public private(set) var isOpen = false

    private var device: IOBluetoothDevice?
    private var peer: NSObject?
    private var previousCallback: AnyObject?
    private var channel: CBL2CAPChannel?
    private var pending: [[UInt8]] = []
    private var openTimeout: Task<Void, Never>?
    private var disconnectNotification: IOBluetoothUserNotification?

    /// Message kinds and sizes only, never contents (one message carries the serial number).
    private let log = Logger(subsystem: "app.timbre.mac", category: "AirPods")
    private typealias ChannelCallback = @convention(block) (AnyObject?, AnyObject?) -> Void
    private typealias OpenChannel = @convention(c) (AnyObject, Selector, UInt16) -> Void
    private static let setCallbackSelector = NSSelectorFromString("setConnectL2CAPCallback:")
    private static let openSelector = NSSelectorFromString("openL2CAPChannel:")

    /// Follows the AirPods at `address` until they disconnect, and opens their
    /// control channel when `control` is set (models with noise control).
    public func start(address: String, control: Bool) {
        close()
        guard let device = IOBluetoothDevice(addressString: address), device.isConnected() else {
            onEvent?(.disconnected); return
        }
        self.device = device
        disconnectNotification = device.register(forDisconnectNotification: self, selector: #selector(deviceDisconnected))
        guard control else { return }
        if !openChannel(device) { onEvent?(.controlUnavailable) }
    }

    @objc private func deviceDisconnected() {
        close()
        onEvent?(.disconnected)
    }

    private func openChannel(_ device: IOBluetoothDevice) -> Bool {
        guard let ivar = class_getInstanceVariable(IOBluetoothDevice.self, "_peer"),
              let peer = object_getIvar(device, ivar) as? NSObject,
              peer.responds(to: Self.setCallbackSelector), peer.responds(to: Self.openSelector) else { return false }
        self.peer = peer
        previousCallback = peer.value(forKey: "connectL2CAPCallback") as AnyObject?

        let previous = previousCallback.map { unsafeBitCast($0, to: ChannelCallback.self) }
        let callback: ChannelCallback = { [weak self] channel, error in
            if let channel = channel as? CBL2CAPChannel, channel.psm == AACP.psm {
                // Held from here on; CoreBluetooth only keeps a weak reference.
                nonisolated(unsafe) let opened = channel
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.attach(opened) } }
            }
            previous?(channel, error)
        }
        peer.perform(Self.setCallbackSelector, with: unsafeBitCast(callback, to: AnyObject.self))
        let openChannel = unsafeBitCast(peer.method(for: Self.openSelector), to: OpenChannel.self)
        openChannel(peer, Self.openSelector, AACP.psm)

        openTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled, !self.isOpen else { return }
            self.closeChannel()
            self.onEvent?(.controlUnavailable)
        }
        return true
    }

    /// Stops following the AirPods and closes the channel. macOS's own session
    /// with them is unaffected.
    public func close() {
        disconnectNotification?.unregister()
        disconnectNotification = nil
        closeChannel()
        device = nil
    }

    private func closeChannel() {
        openTimeout?.cancel(); openTimeout = nil
        if let channel {
            for stream in [channel.inputStream as Stream?, channel.outputStream].compactMap({ $0 }) {
                stream.delegate = nil
                stream.close()
                stream.remove(from: .main, forMode: .default)
            }
        }
        if let peer {
            peer.perform(Self.setCallbackSelector, with: previousCallback)
        }
        channel = nil
        peer = nil
        previousCallback = nil
        pending.removeAll()
        isOpen = false
    }

    public func setListeningMode(_ mode: AirPodsListeningMode) {
        send(AACP.setListeningMode(mode))
    }

    /// Battery levels macOS already knows, for before the AirPods report their own.
    public func cachedBatteries() -> [AirPodsBattery] {
        guard let device else { return [] }
        let parts: [(String, AirPodsBattery.Component)] = [("batteryPercentLeft", .left), ("batteryPercentRight", .right),
                                                          ("batteryPercentCase", .chargingCase), ("batteryPercentSingle", .single)]
        return parts.compactMap { selector, component in
            let level = device.byte(for: selector)
            return level > 0 && level <= 100 ? AirPodsBattery(component: component, level: Int(level), isCharging: false) : nil
        }
    }

    private func attach(_ channel: CBL2CAPChannel) {
        guard self.channel == nil, peer != nil else { return }
        self.channel = channel
        for stream in [channel.inputStream as Stream?, channel.outputStream].compactMap({ $0 }) {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .default)
            stream.open()
        }
    }

    private func send(_ bytes: [UInt8]) {
        pending.append(bytes)
        if isOpen { flush() }
    }

    /// Writes queued messages. The channel's stream doesn't reliably report space
    /// right after opening, so this just tries; a message it can't take stays queued
    /// for the next space-available event.
    private func flush() {
        guard let output = channel?.outputStream else { return }
        while let bytes = pending.first {
            let written = bytes.withUnsafeBufferPointer { output.write($0.baseAddress!, maxLength: $0.count) }
            guard written == bytes.count else { break }
            log.debug("sent \(written) bytes, opcode \(bytes.count > 4 ? bytes[4] : 0)")
            pending.removeFirst()
        }
    }

    nonisolated public func stream(_ stream: Stream, handle event: Stream.Event) {
        // Both streams are scheduled on the main run loop.
        nonisolated(unsafe) let stream = stream
        MainActor.assumeIsolated { handle(stream, event) }
    }

    private func handle(_ stream: Stream, _ event: Stream.Event) {
        guard let channel else { return }
        log.debug("\(stream === channel.inputStream ? "input" : "output") event \(event.rawValue)")
        switch event {
        case .openCompleted where stream === channel.outputStream:
            openTimeout?.cancel(); openTimeout = nil
            isOpen = true
            log.info("control channel open")
            pending.insert(contentsOf: [AACP.handshake, AACP.setFeatures, AACP.requestNotifications], at: 0)
            flush()
            onEvent?(.opened)
        case .hasSpaceAvailable:
            flush()
        case .hasBytesAvailable:
            guard let input = stream as? InputStream else { return }
            var buffer = [UInt8](repeating: 0, count: 2048)
            while input.hasBytesAvailable {
                let count = input.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                log.debug("received \(count) bytes, opcode \(count > 4 ? buffer[4] : 0)")
                for message in AACP.decode(Array(buffer[0..<count])) { onEvent?(.message(message)) }
            }
        case .errorOccurred, .endEncountered:
            log.info("control channel ended: \(event == .errorOccurred ? "error" : "closed")")
            let stillConnected = device?.isConnected() == true
            closeChannel()
            if stillConnected { onEvent?(.controlUnavailable) } else { close(); onEvent?(.disconnected) }
        default:
            break
        }
    }
}

private extension IOBluetoothDevice {
    /// Reads one of IOBluetooth's undocumented byte-sized properties, or 0.
    func byte(for name: String) -> UInt8 {
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt8
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else { return 0 }
        return unsafeBitCast(method(for: selector), to: Getter.self)(self, selector)
    }

    /// Reads one of IOBluetooth's undocumented 16-bit properties, or 0.
    func number(for name: String) -> UInt16 {
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt16
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else { return 0 }
        return unsafeBitCast(method(for: selector), to: Getter.self)(self, selector)
    }
}
