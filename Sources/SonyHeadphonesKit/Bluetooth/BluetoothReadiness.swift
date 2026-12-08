import Foundation
import CoreBluetooth

/// Initializes Bluetooth asynchronously, so permission dialogs never block the UI.
/// Reports exactly once per `start()`: ready, refused, or timed out. IOBluetooth's
/// paired-device registry blocks its caller until CoreBluetooth reports a state, so
/// discovery must not begin before this says `.ready`.
final class BluetoothReadiness: NSObject, CBCentralManagerDelegate {
    enum Outcome { case ready, denied, poweredOff, timedOut }

    private var manager: CBCentralManager?
    private var timeoutWork: DispatchWorkItem?
    private var pending = false
    var onResult: ((Outcome) -> Void)?

    func start(timeout: TimeInterval = 20) {
        pending = true
        // An explicit denial never produces a state callback worth waiting for.
        if CBCentralManager.authorization == .denied || CBCentralManager.authorization == .restricted {
            finish(.denied); return
        }
        if let manager { report(manager.state) } else {
            manager = CBCentralManager(delegate: self, queue: .main)
        }
        guard pending else { return }
        let work = DispatchWorkItem { [weak self] in self?.finish(.timedOut) }
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) { report(central.state) }

    private func report(_ state: CBManagerState) {
        switch state {
        case .poweredOn: finish(.ready)
        case .unauthorized: finish(.denied)
        case .poweredOff, .unsupported: finish(.poweredOff)
        default: break
        }
    }

    private func finish(_ outcome: Outcome) {
        guard pending else { return }
        pending = false
        timeoutWork?.cancel()
        timeoutWork = nil
        onResult?(outcome)
    }
}
