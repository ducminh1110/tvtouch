import XCTest
import CalibrationKit
import TouchEngine
@testable import HandTracking

final class ContactPointTests: XCTestCase {
    func testShiftAlongFinger() {
        let e = ContactPointEstimator(fraction: -0.15)
        let c = FingertipCandidate(handId: 0, finger: .index, tipPx: Point2(100, 100), dipPx: Point2(100, 80), confidence: 1)
        XCTAssertEqual(e.contactPoint(for: c), Point2(100, 97))
        XCTAssertEqual(e.contactPoint(for: FingertipCandidate(handId: 0, finger: .index, tipPx: Point2(5, 5), confidence: 1)), Point2(5, 5))
    }

    func testVisionCoordinateConversion() {
        XCTAssertEqual(ContactPointEstimator.visionToImage(x: 0.25, y: 0.75, width: 1920, height: 1080), Point2(480, 270))
        let r = ContactPointEstimator.visionROI(Rect2(minX: 192, minY: 108, maxX: 960, maxY: 540), width: 1920, height: 1080)
        XCTAssertEqual(r.minX, 0.1, accuracy: 1e-12); XCTAssertEqual(r.maxX, 0.5, accuracy: 1e-12)
        XCTAssertEqual(r.minY, 0.5, accuracy: 1e-12); XCTAssertEqual(r.maxY, 0.9, accuracy: 1e-12)
    }
}
