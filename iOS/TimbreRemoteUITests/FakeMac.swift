import Foundation
import XCTest

/// Talks to the QA fake Mac (Tools/FakeMac) through its control folder, which the
/// simulator shares with the Mac. Set TEST_RUNNER_TIMBRE_FAKE_DIR when running the tests:
///
///     TEST_RUNNER_TIMBRE_FAKE_DIR=/path/to/fake xcodebuild test …
///
/// Without it, the tests that need a Mac are skipped.
struct FakeMac {
    let dir: URL
    let name: String

    static func fromEnvironment() throws -> FakeMac {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["TIMBRE_FAKE_DIR"], !path.isEmpty else {
            throw XCTSkip("No fake Mac: set TEST_RUNNER_TIMBRE_FAKE_DIR and run Tools/FakeMac.")
        }
        return FakeMac(dir: URL(fileURLWithPath: path), name: env["TIMBRE_FAKE_NAME"] ?? "QA Fake Mac")
    }

    /// One command for the fake Mac: pair-allow, pair-deny, pair-ignore, drop, forget, quit…
    func send(_ command: String) {
        try? command.write(to: dir.appendingPathComponent("cmd"), atomically: true, encoding: .utf8)
        // The fake Mac checks every 0.3 s and deletes the file once read.
        let deadline = Date().addingTimeInterval(3)
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent("cmd").path), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    /// What the Mac reports: space-separated scenario tokens ("sony np-music", "mac", "airpods-max"…).
    func scenario(_ tokens: String) {
        try? tokens.write(to: dir.appendingPathComponent("scenario"), atomically: true, encoding: .utf8)
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    }

    private var logURL: URL { dir.appendingPathComponent("log.txt") }

    /// Lines the fake Mac logged after `mark`.
    func log(after mark: Int) -> [String] {
        let text = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        return Array(text.split(separator: "\n").map(String.init).dropFirst(mark))
    }

    var logMark: Int {
        ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    /// Waits until the fake Mac received a command whose description contains `text`.
    @discardableResult
    func expectCommand(_ text: String, after mark: Int, timeout: TimeInterval = 5,
                       file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if log(after: mark).contains(where: { $0.contains("COMMAND") && $0.contains(text) }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("The Mac never received \(text). Log: \(log(after: mark).suffix(8))", file: file, line: line)
        return false
    }
}
