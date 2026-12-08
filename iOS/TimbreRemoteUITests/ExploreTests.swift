import XCTest

/// Exploration helpers, not for CI: dump the accessibility tree and run the accessibility audit
/// on whatever screen the app shows.
final class ExploreTests: XCTestCase {
    @MainActor
    func testDumpCurrentScreen() throws {
        let app = XCUIApplication()
        app.launch()
        _ = app.buttons["Equalizer"].waitForExistence(timeout: 6)
        print("=== TREE BEGIN\n\(app.debugDescription)\n=== TREE END")
        let tab = ProcessInfo.processInfo.environment["TIMBRE_TAB"] ?? ""
        if !tab.isEmpty, app.buttons[tab].exists {
            app.buttons[tab].tap()
            print("=== TREE \(tab) BEGIN\n\(app.debugDescription)\n=== TREE END")
        }
    }

    @MainActor
    func testAccessibilityAuditReport() throws {
        let app = XCUIApplication()
        app.launch()
        let connected = app.buttons["Equalizer"].waitForExistence(timeout: 6)
        var screens = [connected ? "Main" : "Connect"]
        if connected { screens += ["Equalizer", "Effects", "Spatial"] }
        for screen in screens {
            if connected { app.buttons[screen].tap() }
            try app.performAccessibilityAudit(for: .all) { issue in
                let label = issue.element?.label ?? "-"
                let type = issue.element.map { String(describing: $0.elementType.rawValue) } ?? "-"
                print("AUDIT [\(screen)] \(issue.auditType.rawValue) | \(issue.compactDescription) | element: \(label) (type \(type))")
                return true // report, don't fail
            }
        }
    }
}

/// Exploration: puts Timbre's widget on the Home Screen and its controls in Control Center
/// through SpringBoard, printing what it sees at each step.
@MainActor
final class WidgetExploreTests: XCTestCase {
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    @MainActor
    func dump(_ step: String) {
        print("=== SB \(step) BEGIN\n\(springboard.debugDescription.prefix(6000))\n=== SB END")
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = step
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    func testAddHomeScreenWidget() throws {
        XCUIDevice.shared.press(.home)
        sleep(1)
        // Long-press an empty spot to enter editing mode.
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62)).press(forDuration: 1.6)
        sleep(1)
        dump("editing")
        let edit = springboard.buttons["Edit"]
        if edit.waitForExistence(timeout: 3) { edit.tap(); sleep(1) }
        dump("edit-menu")
        let add = springboard.buttons["Add Widget"]
        guard add.waitForExistence(timeout: 3) else { throw XCTSkip("No Add Widget button") }
        add.tap()
        sleep(2)
        dump("gallery")
        let search = springboard.searchFields.firstMatch
        if search.waitForExistence(timeout: 3) { search.tap(); search.typeText("Timbre"); sleep(2) }
        dump("search")
        let tip = springboard.buttons["Continue"]
        if tip.waitForExistence(timeout: 2) { tip.tap(); sleep(1) }
        let timbre = springboard.cells.matching(NSPredicate(format: "label CONTAINS 'Timbre'")).firstMatch
        let timbreText = springboard.staticTexts["Timbre"].firstMatch
        if timbre.exists { timbre.tap() } else if timbreText.exists { timbreText.tap() } else { throw XCTSkip("Timbre not in the gallery") }
        sleep(2)
        dump("timbre-widgets")
        // The gallery's own "Add Widget" button isn't in SpringBoard's tree: tap where it sits.
        let addButton = springboard.buttons["Add Widget"]
        if addButton.exists { addButton.tap() } else { springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap() }
        sleep(3)
        dump("after-add")
        let done = springboard.buttons["Done"]
        if done.waitForExistence(timeout: 3) { done.tap() }
        sleep(8)
        dump("home-with-widget")
    }

    @MainActor
    func testTapHomeScreenWidgetButtons() throws {
        XCUIDevice.shared.press(.home)
        sleep(4)
        dump("home")
        let plus = springboard.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'add' OR label CONTAINS[c] 'plus' OR identifier CONTAINS 'plus'")).firstMatch
        print("plus exists: \(plus.exists) label: \(plus.exists ? plus.label : "-")")
        if plus.exists { plus.tap(); sleep(5); dump("after-plus") }
    }
}

/// Exploration: does the ⋯ menu stay open while the Mac keeps sending updates (a track playing)?
@MainActor
final class MenuExploreTests: XCTestCase {
    func testMenuStaysOpenWhilePlaying() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssert(app.buttons["Equalizer"].waitForExistence(timeout: 8))
        let more = app.buttons["More"].firstMatch
        for _ in 0..<4 where !more.isHittable { app.swipeUp(velocity: .slow) }
        more.tap()
        let unpair = app.buttons["Unpair This iPhone"]
        var seen: [String] = []
        for i in 0..<12 {
            seen.append("t+\(Double(i) * 0.5)s: \(unpair.exists ? "open" : "closed")")
            if i == 0 || i == 3 || i == 8 {
                let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "menu-\(i)"; a.lifetime = .keepAlways; add(a)
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        print("MENU " + seen.joined(separator: " | "))
        if unpair.exists {
            print("UNPAIR frame \(unpair.frame) hittable \(unpair.isHittable)")
            unpair.tap()
            RunLoop.current.run(until: Date().addingTimeInterval(2))
            print("AFTER-UNPAIR connected: \(app.buttons["Equalizer"].exists) connectScreen: \(app.staticTexts["Control Timbre on your Mac"].exists)")
            let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "after-unpair"; a.lifetime = .keepAlways; add(a)
        }
    }
}

/// Exploration: how often does "Unpair This iPhone" do nothing while a track plays (state arriving every second)?
@MainActor
final class UnpairRepeatExploreTests: XCTestCase {
    func testUnpairRepeatedly() throws {
        let app = XCUIApplication()
        app.launch()
        let name = ProcessInfo.processInfo.environment["TIMBRE_FAKE_NAME"] ?? "QA Fake Mac"
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        var results: [String] = []
        for round in 0..<8 {
            if !app.buttons["Equalizer"].waitForExistence(timeout: 3) {
                if app.buttons["Pair with a Different Mac"].exists { app.buttons["Pair with a Different Mac"].tap() }
                XCTAssert(row.waitForExistence(timeout: 10)); row.tap()
                XCTAssert(app.buttons["Equalizer"].waitForExistence(timeout: 15))
            }
            let more = app.buttons["More"].firstMatch
            for _ in 0..<4 where !more.isHittable { app.swipeUp(velocity: .slow) }
            more.tap()
            let unpair = app.buttons["Unpair This iPhone"]
            guard unpair.waitForExistence(timeout: 3) else { results.append("\(round): menu didn't open"); continue }
            unpair.tap()
            let worked = app.staticTexts["Control Timbre on your Mac"].waitForExistence(timeout: 4)
            results.append("\(round): \(worked ? "unpaired" : "NOTHING HAPPENED")")
            if !worked {
                let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = "unpair-failed-\(round)"; a.lifetime = .keepAlways; add(a)
            }
        }
        print("UNPAIRS " + results.joined(separator: " | "))
    }
}
