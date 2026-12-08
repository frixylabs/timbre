import Testing
@testable import Timbre

@Suite("Check for Updates")
struct UpdateTests {
    @Test("A newer release is newer; the same or older isn't", arguments: [
        ("1.0.1", "1.0.0", true), ("1.1", "1.0.9", true), ("2.0.0", "1.9.9", true), ("1.0.0", "1.0", false),
        ("1.0.0", "1.0.0", false), ("0.9.9", "1.0.0", false), ("1.0", "1.0.1", false), ("1.10.0", "1.9.0", true),
    ])
    func newer(candidate: String, current: String, expected: Bool) {
        #expect(Updates.isNewer(candidate, than: current) == expected)
    }
}
