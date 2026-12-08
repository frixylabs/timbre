import Foundation
import Testing
import TimbreAudio
@testable import SonyHeadphonesKit
@testable import Timbre
import TimbreRemoteKit

/// The Mac app's own logic that runs without a window, Bluetooth or Core Audio:
/// what the controls show, and the values that come from saved settings or other apps.
@Suite("Timbre app: labels and formatting")
struct AppLabelTests {
    @Test("Now-playing times: minutes, hours, and a dash for anything no track has")
    func playbackTimes() {
        #expect(NowPlayingBar.time(0) == "0:00")
        #expect(NowPlayingBar.time(59.6) == "1:00")
        #expect(NowPlayingBar.time(3599) == "59:59")
        #expect(NowPlayingBar.time(3600) == "1:00:00")
        #expect(NowPlayingBar.time(3 * 3600 + 5) == "3:00:05")
        #expect(NowPlayingBar.time(-5) == "0:00")
        #expect(NowPlayingBar.time(.nan) == "–:––")
        #expect(NowPlayingBar.time(.infinity) == "–:––")
        #expect(NowPlayingBar.time(1e300) == "–:––")
    }

    @Test("Pitch reads Original at zero and uses a real minus sign")
    func pitchText() {
        #expect(PitchText.long(0) == "Original")
        #expect(PitchText.long(0.004) == "Original")
        #expect(PitchText.short(3) == "+3")
        #expect(PitchText.short(0.5) == "+0.5")
        #expect(PitchText.short(-6) == "−6")
        #expect(PitchText.long(-1.5) == "−1.5 st")
    }

    @Test("Spatial directions name each 45° sector", arguments: [
        (0.0, "Front"), (22.4, "Front"), (22.6, "Front right"), (90, "Right"), (180, "Behind"),
        (270, "Left"), (337.4, "Front left"), (337.5, "Front"), (359.9, "Front"), (360, "Front"),
    ])
    func spatialDirections(azimuth: Double, name: String) {
        #expect(SpatialMap.describe(azimuth) == name)
    }

    /// A saved scene or an iPhone can carry any number; the label must never take the app down.
    /// Fails (the child process traps on an array index or Int(nan)) until `describe` normalises.
    @Test("Spatial direction of a negative, huge or non-finite azimuth doesn't crash")
    func spatialDirectionsOutOfRange() async {
        await #expect(processExitsWith: .success) { _ = SpatialMap.describe(-100) }
        await #expect(processExitsWith: .success) { _ = SpatialMap.describe(.nan) }
        await #expect(processExitsWith: .success) { _ = SpatialMap.describe(.infinity) }
        await #expect(processExitsWith: .success) { _ = SpatialMap.describe(1e300) }
    }

    @Test("An orbit keeps its direction within 0..<360 however long it runs")
    func orbitWraps() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let orbit = Orbit(start: start, azimuth: 350, seconds: 16)
        for seconds in [0.0, 1, 8, 16, 1_000, 86_400] {
            let azimuth = orbit.azimuth(at: start.addingTimeInterval(seconds))
            #expect(azimuth >= 0 && azimuth < 360, "after \(seconds) s: \(azimuth)")
        }
        #expect(abs(orbit.azimuth(at: start.addingTimeInterval(4)) - 80) < 0.001)
    }
}

@Suite("Timbre app: what counts as headphones")
struct OutputKindTests {
    @Test("Sony and AirPods are recognised by name, including renamed, long and right-to-left names", arguments: [
        ("WH-1000XM6", OutputKind.sony), ("Owner’s WH-1000XM5", .sony), ("سماعات WH-1000XM6 الخاصة بي", .sony),
        ("AirPods Pro", .airPods(productID: nil)), ("אוזניות AirPods Max של מישהו", .airPods(productID: nil)),
        (String(repeating: "Very long device name ", count: 20) + "AirPods", .airPods(productID: nil)),
        ("MacBook Pro Speakers", .other), ("WF-1000XM5", .other), ("", .other),
    ])
    func outputKindByName(name: String, kind: OutputKind) {
        // UIDs without a Bluetooth address, so no Bluetooth lookup (and no permission prompt) happens.
        #expect(HeadphonesRegistry.kind(name: name, uid: "BuiltInSpeakerDevice") == kind)
    }

    @Test("A Bluetooth address is read only from a well-formed device UID")
    func bluetoothAddressInUID() {
        #expect(HeadphonesRegistry.bluetoothAddress(in: "AA-BB-CC-DD-EE-FF:output") == "aa-bb-cc-dd-ee-ff")
        #expect(HeadphonesRegistry.bluetoothAddress(in: "aa-bb-cc-dd-ee-ff") == "aa-bb-cc-dd-ee-ff")
        #expect(HeadphonesRegistry.bluetoothAddress(in: "BuiltInSpeakerDevice") == nil)
        #expect(HeadphonesRegistry.bluetoothAddress(in: "AA-BB-CC-DD-EE:output") == nil)
        #expect(HeadphonesRegistry.bluetoothAddress(in: "GG-BB-CC-DD-EE-FF:output") == nil)
        #expect(HeadphonesRegistry.bluetoothAddress(in: "") == nil)
    }

    @Test("An empty remembered address never matches every output")
    func emptyAddressMatchesNothing() {
        // `matches` is a substring test; an empty address must not match any UID.
        #expect(!HeadphonesRegistry.matches(uid: "BuiltInSpeakerDevice", address: ""))
        #expect(HeadphonesRegistry.matches(uid: "AA-BB-CC-DD-EE-FF:output", address: "aa:bb:cc:dd:ee:ff"))
    }
}

@Suite("Timbre app: iPhone and Mac agree")
struct RemoteAgreementTests {
    @Test("The iPhone's spatial presets are the Mac's, so the chosen one lights up on both")
    func spatialPresetsMatch() {
        let mac: [String: SpatialScene] = ["studio": .studio, "surround": .surround, "behind": .behind]
        #expect(Set(RemoteSpatialPreset.all.map(\.id)) == Set(mac.keys))
        for preset in RemoteSpatialPreset.all {
            let scene = mac[preset.id]
            #expect(scene?.azimuth == preset.azimuth && scene?.distance == preset.distance && scene?.width == preset.width, "\(preset.id)")
            let at = RemoteState.Spatial(enabled: true, azimuth: preset.azimuth, distance: preset.distance, width: preset.width,
                                         orbiting: false, orbitSeconds: 20)
            #expect(preset.isCurrent(at))
            var moved = at; moved.width += 5
            #expect(!preset.isCurrent(moved))
            var orbiting = at; orbiting.orbiting = true
            #expect(!preset.isCurrent(orbiting))
            var off = at; off.enabled = false
            #expect(!preset.isCurrent(off))
        }
        // Just under a full turn counts as the front.
        let nearlyFront = RemoteState.Spatial(enabled: true, azimuth: 359.9, distance: 1.6, width: 60, orbiting: false, orbitSeconds: 20)
        #expect(RemoteSpatialPreset.all[0].isCurrent(nearlyFront))
    }
}
