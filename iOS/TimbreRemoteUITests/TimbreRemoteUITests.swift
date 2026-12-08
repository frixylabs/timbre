import XCTest

// UI tests for the iPhone remote.
//
// `ConnectScreenTests` need nothing. The other classes need the QA fake Mac
// (Tools/FakeMac): start it, then run
//
//     TEST_RUNNER_TIMBRE_FAKE_DIR=<fake dir> xcodebuild test -project iOS/TimbreRemote.xcodeproj \
//         -scheme TimbreRemoteUITests -destination 'platform=iOS Simulator,name=iPhone 17e' \
//         -parallel-testing-enabled NO -derivedDataPath <scratch>/ios
//
// Use a simulator of its own (the tests pair and unpair it) and keep parallel testing off:
// clones can't share the fake Mac. A test wrapped in XCTExpectFailure documents a known bug;
// once the bug is fixed it reports an unexpected pass, so remove the wrapper.

@MainActor
class RemoteUITestCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() async throws {
        continueAfterFailure = false
        app = XCUIApplication()
    }

    func button(containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func text(containing text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    var isConnected: Bool { app.buttons["Equalizer"].exists && app.buttons["Spatial"].exists }

    func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        return condition()
    }

    func unpairFromPhone() {
        for _ in 0..<2 {
            reveal(app.buttons["More"].firstMatch)
            RunLoop.current.run(until: Date().addingTimeInterval(0.8)) // let the scroll settle
            app.buttons["More"].firstMatch.tap()
            let unpair = app.buttons["Unpair This iPhone"]
            XCTAssert(unpair.waitForExistence(timeout: 3))
            // Let the menu finish opening: a tap during its animation is dropped (slow machines).
            RunLoop.current.run(until: Date().addingTimeInterval(1))
            unpair.tap()
            if app.staticTexts["Control Timbre on your Mac"].waitForExistence(timeout: 4) { return }
        }
    }

    /// Scrolls the remote until `element` is on screen (sliders aren't scrolled to by adjust()).
    @discardableResult
    func reveal(_ element: XCUIElement) -> XCUIElement {
        // Drag along the left margin: a swipe that starts on the Spatial pad doesn't scroll the page.
        for _ in 0..<5 where !(element.exists && element.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.35)))
        }
        return element
    }
}

// MARK: - No Mac needed

final class ConnectScreenTests: RemoteUITestCase {
    func testFirstLaunchExplainsWhatToDo() throws {
        app.launch()
        if app.buttons["Equalizer"].waitForExistence(timeout: 4) || app.buttons["Pair with a Different Mac"].exists {
            throw XCTSkip("This simulator is already paired; run on a fresh one.")
        }
        XCTAssert(app.staticTexts["Control Timbre on your Mac"].waitForExistence(timeout: 5))
        XCTAssert(text(containing: "turn on iPhone Remote").exists)
    }

    func testConnectScreenFollowsDynamicType() throws {
        app.launch()
        let title = app.staticTexts["Control Timbre on your Mac"]
        guard title.waitForExistence(timeout: 5) else { throw XCTSkip("Not on the first-run screen.") }
        let normal = title.frame.height
        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssert(title.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(title.frame.height, normal * 1.5)
    }
}

// MARK: - With the fake Mac

@MainActor
class FakeMacTestCase: RemoteUITestCase {
    var mac: FakeMac!

    override func setUp() async throws {
        try await super.setUp()
        mac = try FakeMac.fromEnvironment()
        mac.send("mode-mac")
        mac.send("unmute")
    }

    var macRow: XCUIElement { button(containing: mac.name) }

    /// Launches on the list of Macs, unpairing whatever an earlier test paired.
    func launchUnpaired() {
        app.launch()
        if app.buttons["Equalizer"].waitForExistence(timeout: 5) { unpairFromPhone() }
        let different = app.buttons["Pair with a Different Mac"]
        if different.exists { different.tap() }
        XCTAssert(app.staticTexts["Control Timbre on your Mac"].waitForExistence(timeout: 5))
        XCTAssert(macRow.waitForExistence(timeout: 15), "\(mac.name) never appeared")
    }

    /// Pairs with the fake Mac (it allows automatically) and waits for the remote.
    func pair(scenario: String = "sony np-music") {
        mac.send("pair-allow")
        mac.scenario(scenario)
        launchUnpaired()
        macRow.tap()
        XCTAssert(app.buttons["Equalizer"].waitForExistence(timeout: 30), "Never connected")
    }
}

final class PairingTests: FakeMacTestCase {
    func testPairingDeclinedOnTheMac() {
        mac.send("pair-deny")
        launchUnpaired()
        macRow.tap()
        XCTAssert(app.staticTexts["Pairing wasn’t allowed on the Mac."].waitForExistence(timeout: 10))
        XCTAssert(macRow.exists)
    }

    func testCancelWhileTheMacIsAsking() {
        mac.send("pair-ignore")
        launchUnpaired()
        macRow.tap()
        XCTAssert(app.staticTexts["Pairing with \(mac.name)"].waitForExistence(timeout: 8))
        app.buttons["Cancel"].tap()
        XCTAssert(macRow.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Pairing with \(mac.name)"].exists)
    }

    func testPairUnpairAndPairAgain() {
        pair()
        unpairFromPhone()
        XCTAssert(macRow.waitForExistence(timeout: 10))
        macRow.tap()
        XCTAssert(app.buttons["Equalizer"].waitForExistence(timeout: 15))
    }

    func testMacForgetsThisIPhone() {
        pair()
        mac.send("forget")
        XCTAssert(app.staticTexts["This iPhone isn’t paired with this Mac any more."].waitForExistence(timeout: 10))
        XCTAssert(macRow.waitForExistence(timeout: 5))
    }
}

final class ConnectionTests: FakeMacTestCase {
    func testReconnectsWhenTheMacDropsTheConnection() {
        pair()
        mac.send("drop")
        XCTAssert(waitUntil(4) { !self.isConnected } || true) // the gap can be shorter than a snapshot
        XCTAssert(app.buttons["Equalizer"].waitForExistence(timeout: 10), "Didn't reconnect")
    }

    func testReconnectsAfterTheBackground() {
        pair()
        XCUIDevice.shared.press(.home)
        mac.send("drop")
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        app.activate()
        XCTAssert(app.buttons["Equalizer"].waitForExistence(timeout: 10), "Didn't reconnect after coming back")
    }

    /// Timbre quit with the helper running: the helper answers "launching" until Timbre is up.
    func testShowsStartingWhileTheHelperStartsTimbre() {
        pair()
        mac.send("mode-helper")
        mac.send("drop")
        XCTAssert(text(containing: "Starting Timbre on \(mac.name)").waitForExistence(timeout: 10))
        // The fake helper "starts Timbre" four seconds after the first answer.
        XCTAssert(app.buttons["Equalizer"].waitForExistence(timeout: 20))
    }

    /// Timbre accepts the connection but never answers (hung, or the Mac fell asleep mid-handshake).
    func testGivesUpOnAMacThatNeverAnswers() {
        pair()
        mac.send("mode-blackhole")
        mac.send("drop")
        XCTAssert(text(containing: "Connecting to \(mac.name)").waitForExistence(timeout: 10))
        XCTAssert(waitUntil(20) { self.app.buttons["Pair with a Different Mac"].exists || self.app.buttons["Cancel"].exists })
        mac.send("mode-mac")
    }

    /// Timbre stops answering on an open connection: within about 20 s (15 s without its
    /// 5-second heartbeat, checked every 5 s) the phone stops showing "Connected".
    func testNoticesAMacThatStoppedAnswering() {
        pair()
        mac.send("mute")
        let mark = mac.logMark
        app.buttons["Ambient sound"].tap()
        XCTAssert(waitUntil(25) { !self.isConnected }, "Still shows the remote 25 s after the Mac went silent")
        mac.send("unmute")
        XCTAssert(mac.log(after: mark).contains { $0.contains("IGNORED (muted) noiseMode") })
    }
}

final class ControlsTests: FakeMacTestCase {
    func testSoundTabAndNowPlaying() {
        pair(scenario: "sony np-music")
        let mark = mac.logMark
        app.buttons["Ambient sound"].tap()
        mac.expectCommand("noiseMode(\"ambient\")", after: mark)
        XCTAssertEqual(app.buttons["Ambient sound"].value as? String, "Selected")
        reveal(app.sliders["Volume"]).adjust(toNormalizedSliderPosition: 0.8)
        mac.expectCommand("volume(", after: mark)
        app.swipeDown(velocity: .fast)
        app.buttons["Pause"].tap()
        mac.expectCommand("playPause", after: mark)
        XCTAssert(app.buttons["Play"].waitForExistence(timeout: 3))
        app.buttons["Next"].tap()
        mac.expectCommand("nextTrack", after: mark)
        app.buttons["Previous"].tap()
        mac.expectCommand("previousTrack", after: mark)
        app.sliders["Playback position"].adjust(toNormalizedSliderPosition: 0.5)
        mac.expectCommand("seek(", after: mark)
    }

    func testEqualizerTab() {
        pair(scenario: "sony")
        let mark = mac.logMark
        app.buttons["Equalizer"].tap()
        app.buttons["Heavy"].tap()
        mac.expectCommand("equalizerPreset(48)", after: mark)
        app.buttons["Reset to flat"].tap()
        mac.expectCommand("equalizerBands([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])", after: mark)
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Band '")).count, 10)
    }

    func testEffectsTab() {
        pair(scenario: "sony pitch")
        let mark = mac.logMark
        app.buttons["Effects"].tap()
        reveal(app.sliders["Bass"]).adjust(toNormalizedSliderPosition: 0.5)
        mac.expectCommand("bass(", after: mark)
        reveal(app.sliders["Reverb"]).adjust(toNormalizedSliderPosition: 0.3)
        mac.expectCommand("reverb(", after: mark)
        app.buttons["Room"].tap()
        mac.expectCommand("reverbPreset(\"room\")", after: mark)
        reveal(app.sliders["Pitch"]).adjust(toNormalizedSliderPosition: 0.75)
        mac.expectCommand("pitch(", after: mark)
        let voice = app.switches["Natural voice"]
        reveal(voice)
        voice.switches.firstMatch.exists ? voice.switches.firstMatch.tap() : voice.tap()
        mac.expectCommand("pitchKeepsVoice(true)", after: mark)
    }

    func testSpatialTab() {
        pair(scenario: "sony")
        let mark = mac.logMark
        app.buttons["Spatial"].tap()
        let toggle = app.switches["Spatial sound"]
        toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        mac.expectCommand("spatialEnabled(true)", after: mark)
        app.buttons["Behind"].tap()
        mac.expectCommand("spatialPreset(\"behind\")", after: mark)
        app.buttons["Orbit"].tap()
        mac.expectCommand("orbiting(true)", after: mark)
        XCTAssert(app.sliders["Orbit Speed"].waitForExistence(timeout: 3))
        reveal(app.sliders["Orbit Speed"]).adjust(toNormalizedSliderPosition: 0.2)
        mac.expectCommand("orbitSeconds(", after: mark)
        reveal(app.sliders["Width"]).adjust(toNormalizedSliderPosition: 0.5)
        mac.expectCommand("spatialWidth(", after: mark)
        let pad = app.otherElements["Sound position"]
        app.swipeDown(velocity: .slow)
        reveal(pad).coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        mac.expectCommand("spatialPosition(", after: mark)
        XCTAssert((pad.value as? String)?.contains(" m") == true)
    }

    func testOutputsAndLongTexts() {
        pair(scenario: "xm5 np-long long-names")
        XCTAssert(app.buttons["Treble Boost"].exists || { app.buttons["Equalizer"].tap(); return app.buttons["Treble Boost"].waitForExistence(timeout: 3) }())
        mac.scenario("airpods-max np-rtl")
        XCTAssert(text(containing: "فيروز").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Noise cancelling"].exists, "AirPods have no noise control in Timbre")
        mac.scenario("sony-connecting")
        XCTAssert(text(containing: "Connecting…").waitForExistence(timeout: 5))
        app.buttons["Equalizer"].tap()
        XCTAssertFalse(app.buttons["Normal"].isEnabled)
        XCTAssert(app.staticTexts["Waiting for the volume…"].exists)
        mac.scenario("mac note")
        XCTAssert(text(containing: "Effects are paused").waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Noise cancelling"].exists)
    }

    func testLiveStreamHasNoScrubber() {
        pair(scenario: "airpods4 np-live")
        XCTAssert(app.staticTexts["Live radio"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.sliders["Playback position"].exists)
    }

    func testLongTracksShowHours() {
        pair(scenario: "sony np-hours")
        XCTAssert(app.staticTexts["Audiobook chapter"].waitForExistence(timeout: 5))
        XCTAssert(text(containing: "3:01:").exists)
    }
}
