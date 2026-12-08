@testable import AirPodsKit
import Testing

@Suite("AirPods control protocol")
struct AirPodsProtocolTests {
    @Test("Setting noise control writes the AACP control message")
    func setListeningMode() {
        #expect(AACP.setListeningMode(.transparency) == [0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x0d, 0x03, 0x00, 0x00, 0x00])
        #expect(AACP.setListeningMode(.noiseCancellation)[7] == 0x02)
        #expect(AACP.setListeningMode(.adaptive)[7] == 0x04)
    }

    @Test("Reads the listening mode the AirPods confirm")
    func listeningModeReply() {
        #expect(AACP.decode([0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x0d, 0x02, 0x00, 0x00, 0x00]) == [.listeningMode(.noiseCancellation)])
    }

    @Test("Splits messages that arrive in one read, skipping the ones it doesn't use")
    func backToBack() {
        // As captured from AirPods Pro 2: noise control, then another setting in the same read.
        let read: [UInt8] = [0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x0d, 0x01, 0x00, 0x00, 0x00,
                             0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x18, 0x00, 0x00, 0x00, 0x00]
        #expect(AACP.decode(read) == [.listeningMode(.off)])
        // A variable-length message the protocol doesn't describe, then a known one.
        let mixed: [UInt8] = [0x04, 0x00, 0x04, 0x00, 0x63, 0x00, 0x05, 0x00, 0x01, 0x01, 0x32, 0x32, 0x32,
                              0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x0d, 0x03, 0x00, 0x00, 0x00]
        #expect(AACP.decode(mixed) == [.listeningMode(.transparency)])
    }

    @Test("Ignores the handshake reply and unknown control settings")
    func ignoresOthers() {
        #expect(AACP.decode([0x01, 0x00, 0x04, 0x00, 0x00, 0x00, 0x01, 0x00, 0x03, 0x00]).isEmpty)
        #expect(AACP.decode([0x04, 0x00, 0x04, 0x00, 0x09, 0x00, 0x0d, 0x09, 0x00, 0x00, 0x00]).isEmpty)
    }

    @Test("Reads each battery, dropping parts that aren't connected")
    func battery() {
        let read: [UInt8] = [0x04, 0x00, 0x04, 0x00, 0x04, 0x00, 0x03,
                             0x04, 0x01, 0x64, 0x02, 0x01,   // left 100%, not charging
                             0x02, 0x01, 0x55, 0x01, 0x01,   // right 85%, charging
                             0x08, 0x01, 0x43, 0x04, 0x01]   // case: not connected
        #expect(AACP.decode(read) == [.battery([
            AirPodsBattery(component: .left, level: 100, isCharging: false),
            AirPodsBattery(component: .right, level: 85, isCharging: true),
        ])])
    }

    @Test("Reads where each earbud is")
    func placement() {
        #expect(AACP.decode([0x04, 0x00, 0x04, 0x00, 0x06, 0x00, 0x00, 0x02]) == [.placement(primary: .inEar, secondary: .inCase)])
    }

    @Test("Recognises AirPods by product ID and offers only their modes")
    func models() {
        let pro2 = AirPodsModel.identify(vendor: 0x004c, product: 0x2024)
        #expect(pro2?.name == "AirPods Pro 2")
        #expect(pro2?.listeningModes == [.noiseCancellation, .transparency, .adaptive, .off])
        #expect(AirPodsModel.identify(vendor: 0x004c, product: 0x200a)?.listeningModes == [.noiseCancellation, .transparency, .off])
        #expect(AirPodsModel.identify(vendor: 0x004c, product: 0x2013)?.listeningModes.isEmpty == true)
        #expect(AirPodsModel.identify(vendor: 0x054c, product: 0x2024) == nil)
    }
}
