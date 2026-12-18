import XCTest
@testable import ReplayCore

final class ReplayTests: XCTestCase {
    func testSyntheticSessionRecallAndNoGhosts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("replay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try ReplaySession.synthesize(to: dir, taps: 4, seed: 9)
        let m = try ReplaySession.run(directory: dir)
        XCTAssertGreaterThanOrEqual(m.recall, 0.95)
        XCTAssertEqual(m.ghostTouches, 0)
        XCTAssertLessThan(m.positionErrorP95Mm, 5)
        XCTAssertFalse(m.isWorse(than: m))
    }
}
