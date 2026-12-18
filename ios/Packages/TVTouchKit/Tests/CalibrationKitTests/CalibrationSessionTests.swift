import Foundation
import XCTest
import TVTouchProtocol
@testable import CalibrationKit

final class CalibrationSessionTests: XCTestCase {
    /// A TV that looks small on the ultra-wide (forces a switch to the wide camera).
    static let smallQuad = Quad(topLeft: Point2(0.36, 0.31), topRight: Point2(0.65, 0.30),
                                bottomRight: Point2(0.67, 0.61), bottomLeft: Point2(0.34, 0.62))
    /// A TV that already fills most of the ultra-wide frame.
    static let bigQuad = Quad(topLeft: Point2(0.14, 0.12), topRight: Point2(0.86, 0.14),
                              bottomRight: Point2(0.88, 0.86), bottomLeft: Point2(0.12, 0.88))

    func makeSession(_ rig: SimulatedRig, framing: Bool = true) -> CalibrationSession {
        CalibrationSession(config: TouchConfig(), context: CalibrationContext(hostId: "05c87460e907e28f", displayId: "D1",
                                                                              diagonalInch: 55, orientation: "landscapeRight",
                                                                              videoRotationAngle: 0),
                           display: rig, frames: rig, qrReader: rig,
                           autoFrameCamera: framing ? rig : nil, focusCamera: rig, exposure: rig, crossTaps: rig)
    }

    func testFullCalibrationWithAutoFramingFocusAndCrosses() async throws {
        let rig = SimulatedRig(uwQuad: Self.smallQuad)
        let steps = StepLog()
        let outcome = await makeSession(rig).runFull(nonce: "a1b2c3d4") { steps.append($0.step) }
        guard case .success(let profile, let report) = outcome else { return XCTFail("calibration failed: \(outcome)") }

        // Auto-framing chose the wide camera and zoomed within the limits.
        XCTAssertEqual(profile.optics.lens, .wide)
        XCTAssertGreaterThanOrEqual(profile.optics.zoomFactor, 1)
        XCTAssertLessThanOrEqual(profile.optics.zoomFactor, 1.9)
        XCTAssertEqual(rig.lens, .wide)
        // Focus sweep converged near the sharpest lens position.
        XCTAssertEqual(try XCTUnwrap(profile.optics.lensPosition), rig.bestLensPosition, accuracy: 0.02)
        XCTAssertTrue(rig.exposureLocked)

        // Geometry: matches the true homography of the final optics.
        XCTAssertEqual(profile.dotsTotal, 24)
        XCTAssertGreaterThanOrEqual(profile.dotsFound, 22)
        XCTAssertLessThan(profile.rmsPx, 0.6)
        XCTAssertLessThan(CalibrationSession.meanShift(profile.screenToCamera, rig.trueHomography(), width: 1920, height: 1080), 0.5)

        // Touch offset table compensates the fingertip bias.
        let mapper = try XCTUnwrap(profile.mapper)
        let table = try XCTUnwrap(profile.touchOffset)
        for target in [Point2(0.2, 0.3), Point2(0.7, 0.8)] {
            let cam = rig.trueHomography().apply(Point2(target.x * 1920, target.y * 1080))! + rig.tapBias
            let corrected = table.apply(try XCTUnwrap(mapper.toScreen(cam)))
            XCTAssertEqual(corrected.distance(to: target), 0, accuracy: 0.004)
        }
        XCTAssertEqual(report.crossesMeasured, 5)

        // Protocol interaction.
        XCTAssertEqual(rig.begun, [.full])
        XCTAssertEqual(rig.results.last?.ok, true)
        XCTAssertGreaterThanOrEqual(rig.hidden, 1)
        XCTAssertEqual(rig.shows.filter { $0.pattern == .dots }.count, 6)
        XCTAssertTrue(rig.shows.contains { $0.pattern == .frame })
        XCTAssertEqual(steps.all.last, .done)
        XCTAssertNotNil(profile.referenceThumbnail)

        // Persisted and reloaded.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("calib-\(UUID().uuidString)")
        let store = CalibrationStore(directory: dir)
        try store.save(profile)
        let loaded = try XCTUnwrap(store.load(hostId: profile.hostId, displayId: "D1"))
        XCTAssertEqual(loaded.screenToCamera, profile.screenToCamera)
        XCTAssertEqual(loaded.optics, profile.optics)
        XCTAssertEqual(store.all().count, 1)
        try? FileManager.default.removeItem(at: dir)

        // Quick check right after: no shift.
        let quick = await makeSession(rig).runQuick(nonce: "0badf00d", profile: profile)
        XCTAssertTrue(quick.success)
        XCTAssertLessThan(try XCTUnwrap(quick.shiftPx), 1)
        var monitor = DriftMonitor(referenceCoverage: try XCTUnwrap(quick.coverage), referenceBorderMean: profile.referenceBorderMean)
        XCTAssertEqual(monitor.observe(.restoreCheck(shiftPx: quick.shiftPx)), .accept)

        // The phone is bumped: the quick calibration measures the shift ⇒ full recalibration.
        rig.uwQuad = Self.smallQuad.map { $0 + Point2(0.02, 0.01) }
        let bumped = await makeSession(rig).runQuick(nonce: "0badf00e", profile: profile)
        XCTAssertGreaterThan(try XCTUnwrap(bumped.shiftPx), 4)
        XCTAssertEqual(monitor.observe(.restoreCheck(shiftPx: bumped.shiftPx)), .reframeAndFullCalibrate(reason: "restore_shift"))
    }

    func testBigScreenStaysOnUltraWideWithoutAutoFocus() async throws {
        let rig = SimulatedRig(uwQuad: Self.bigQuad)
        let outcome = await makeSession(rig).runFull(nonce: "00c0ffee")
        guard case .success(let profile, _) = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(profile.optics.lens, .ultraWide)
        XCTAssertNil(profile.optics.lensPosition, "fixed-focus lens: no lens position")
        XCTAssertLessThan(profile.rmsPx, 0.6)
    }

    func testTooCloseIsReported() async {
        let rig = SimulatedRig(uwQuad: Quad(topLeft: Point2(0.01, 0.02), topRight: Point2(0.99, 0.02),
                                            bottomRight: Point2(0.99, 0.98), bottomLeft: Point2(0.01, 0.98)))
        let outcome = await makeSession(rig).runFull(nonce: "deadbeef")
        guard case .failure(let reason, let hint, _) = outcome else { return XCTFail() }
        XCTAssertEqual(reason, .tooClose)
        XCTAssertEqual(hint, "calib.hint.too_close")
        XCTAssertEqual(rig.results.last?.reason, .tooClose)
        XCTAssertEqual(rig.results.last?.ok, false)
    }

    func testOccludedAndLowLightReasons() async {
        let rig = SimulatedRig(uwQuad: Self.bigQuad)
        rig.hiddenDots = Set(0..<8)
        guard case .failure(let r1, _, _) = await makeSession(rig, framing: false).runFull(nonce: "11111111") else { return XCTFail() }
        XCTAssertEqual(r1, .occluded)

        let dark = SimulatedRig(uwQuad: Self.bigQuad)
        dark.dotBrightness = 27 // on−off contrast 12 < 18
        guard case .failure(let r2, _, _) = await makeSession(dark, framing: false).runFull(nonce: "22222222") else { return XCTFail() }
        XCTAssertEqual(r2, .lowLight)
        // Dim but detectable dots still calibrate.
        let dim = SimulatedRig(uwQuad: Self.bigQuad)
        dim.dotBrightness = 60
        guard case .success = await makeSession(dim, framing: false).runFull(nonce: "33333333") else { return XCTFail() }
    }

    func testDotDetectorSubPixelAccuracyAndOutOfFrame() {
        let rig = SimulatedRig(uwQuad: Self.bigQuad)
        rig.pattern = .dots
        rig.points = CalibrationPattern.dotPoints.map { NormalizedPoint(x: $0.x, y: $0.y) }
        rig.dotsOn = true
        let on = rig.render()
        rig.dotsOn = false
        let off = rig.render()
        let H = rig.trueHomography()
        let truth = CalibrationPattern.dotPoints.map { H.apply(Point2($0.x * 1920, $0.y * 1080))! }
        var predicted: [Point2?] = truth.map { $0 + Point2(2.5, -1.5) } // coarse estimate is off by a few px
        predicted[0] = Point2(-30, 10)
        let r = DotDetector().detect(on: on, off: off, predicted: predicted, expectedDiameterPx: 9)
        XCTAssertEqual(r.predictedOutOfFrame, [0])
        XCTAssertEqual(r.observations.count, 23)
        for o in r.observations { XCTAssertLessThan(o.camera.distance(to: truth[o.index]), 0.25, "dot \(o.index)") }
        XCTAssertGreaterThan(r.medianPeak, 150)
    }

    func testQRCornerAssignmentIsRotationRobust() throws {
        let rig = SimulatedRig(uwQuad: Self.bigQuad)
        rig.pattern = .qr
        rig.shows = [CalibShow(pattern: .qr, nonce: "a1b2c3d4")]
        let H = rig.trueHomography()
        let g = CalibQRGeometry(widthPx: 1920, heightPx: 1080)
        // Detector reports every code's corners rotated by one position (as if the phone were upside down).
        let codes = ScreenCorner.allCases.map { c -> DetectedQRCode in
            let pts = g.corners(of: c).map { H.apply(Point2($0.x, $0.y))! }
            return DetectedQRCode(payload: CalibQRPayload(corner: c, widthPx: 1920, heightPx: 1080, nonce: "a1b2c3d4").string,
                                  corners: [pts[2], pts[3], pts[0], pts[1]])
        } + [DetectedQRCode(payload: "https://example.com", corners: [.zero, .zero, .zero, .zero]),
             DetectedQRCode(payload: "TVT1:TL:1920x1080:ffffffff", corners: [.zero, .zero, .zero, .zero])]
        let r = try XCTUnwrap(CalibrationQRCorners.correspondences(from: codes, nonce: "a1b2c3d4"))
        XCTAssertEqual(r.corners.count, 4)
        XCTAssertEqual(r.screen.count, 16)
        XCTAssertLessThan(r.homography.relativeError(to: H), 1e-6)
        XCTAssertEqual(r.displayWidthPx, 1920)
    }

    func testValidatorReasons() {
        let v = CalibrationValidator()
        XCTAssertTrue(v.evaluate(dotsFound: 24, dotsTotal: 24, rmsPx: 1.2, detection: nil, sharpness: 100).ok)
        func det(out: [Int] = [], low: [Int] = [], peak: Double = 200, area: Double = 1, found: Int = 24) -> DotDetectionResult {
            DotDetectionResult(observations: (0..<found).map { DotObservation(index: $0, camera: .zero, peak: peak, area: 10) },
                               predictedOutOfFrame: out, lowContrast: low, medianPeak: peak, meanOffLuma: 10, meanAreaRatio: area)
        }
        XCTAssertEqual(v.evaluate(dotsFound: 16, dotsTotal: 24, rmsPx: 1, detection: det(out: Array(0..<8), found: 16), sharpness: 100).reason, .outOfFrame)
        XCTAssertEqual(v.evaluate(dotsFound: 18, dotsTotal: 24, rmsPx: 1, detection: det(found: 18), sharpness: 10).reason, .blurry)
        XCTAssertEqual(v.evaluate(dotsFound: 18, dotsTotal: 24, rmsPx: 1, detection: det(peak: 25, found: 18), sharpness: 100).reason, .lowLight)
        XCTAssertEqual(v.evaluate(dotsFound: 18, dotsTotal: 24, rmsPx: 1, detection: det(found: 18), sharpness: 100).reason, .occluded)
        XCTAssertEqual(v.evaluate(dotsFound: 24, dotsTotal: 24, rmsPx: 3, detection: det(), sharpness: 100).reason, .blurry)
        XCTAssertEqual(v.evaluate(dotsFound: 24, dotsTotal: 24, rmsPx: 3, detection: det(), sharpness: 100).hintKey, "calib.hint.blurry")
        for r in CalibFailureReason.allCases {
            XCTAssertFalse(CalibrationValidator.hintText(for: r, vietnamese: true).isEmpty)
            XCTAssertFalse(CalibrationValidator.hintText(for: r, vietnamese: false).isEmpty)
        }
    }
}

final class StepLog: @unchecked Sendable {
    private var steps: [CalibrationStep] = []
    private let lock = SimpleLock()
    func append(_ s: CalibrationStep) { lock.withLock { steps.append(s) } }
    var all: [CalibrationStep] { lock.withLock { steps } }
}
