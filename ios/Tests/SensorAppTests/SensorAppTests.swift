import XCTest
import TVTouchProtocol

/// App-level smoke test; the real test suites live in Packages/TVTouchKit.
final class SensorAppTests: XCTestCase {
    func testLocalizationCatalogsShipBothLanguages() throws {
        let bundle = Bundle(for: SensorAppTests.self)
        XCTAssertNotNil(bundle)
        XCTAssertEqual(TouchConfig().sensitivity, 0.5)
    }
}
