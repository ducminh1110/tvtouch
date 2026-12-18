import XCTest
import CalibrationKit
@testable import DepthKit

final class PlaneFitTests: XCTestCase {
    func testFitAndSample() throws {
        // Plane z = 1000 + 0.2x.
        var pts: [Point3] = []
        for x in stride(from: -300.0, through: 300, by: 50) { for y in stride(from: -200.0, through: 200, by: 50) { pts.append(Point3(x, y, 1000 + 0.2 * x)) } }
        let p = try XCTUnwrap(Plane3.fit(pts))
        XCTAssertEqual(p.distance(to: Point3(0, 0, 1000)), 0, accuracy: 1e-6)
        XCTAssertEqual(p.distance(to: Point3(0, 0, 900)), 100 / (1 + 0.04).squareRoot(), accuracy: 1e-6)
        XCTAssertEqual(Plane3(array: p.array), p)
        // Depth map of a flat wall at 1000 mm, plane z = 1000 → finger 50 mm in front.
        let intr = DepthIntrinsics(fx: 200, fy: 200, cx: 32, cy: 24)
        var depth = [Float](repeating: 1000, count: 64 * 48)
        depth[24 * 64 + 32] = 950
        let flat = Plane3(normal: Point3(0, 0, 1), d: 1000)
        let s = DepthMapSampler(width: 64, height: 48, depthMm: depth, intrinsics: intr, scale: 0.1, plane: flat)
        XCTAssertEqual(try XCTUnwrap(s.distanceToScreenMm(atCamera: Point2(100, 100))), 0, accuracy: 1e-3)
        XCTAssertNil(s.distanceToScreenMm(atCamera: Point2(9000, 100)))
    }
}
