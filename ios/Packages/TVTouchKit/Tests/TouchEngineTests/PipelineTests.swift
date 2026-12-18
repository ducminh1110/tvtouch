import Foundation
import XCTest
import TVTouchProtocol
import CalibrationKit
import ReplayCore
@testable import TouchEngine

final class PipelineTests: XCTestCase {
    let quad = Quad(topLeft: Point2(60, 40), topRight: Point2(590, 30), bottomRight: Point2(610, 330), bottomLeft: Point2(40, 320))

    private func calibration() throws -> PipelineCalibration {
        let screen = [Point2(0, 0), Point2(1920, 0), Point2(1920, 1080), Point2(0, 1080)]
        let h = try XCTUnwrap(Homography.dlt(from: screen, to: quad.corners))
        let m = try XCTUnwrap(ScreenMapper(screenToCamera: h, displayWidthPx: 1920, displayHeightPx: 1080))
        return PipelineCalibration(mapper: m, space: MillimeterSpace(diagonalInch: 55, aspect: 16.0 / 9.0))
    }

    func testTapOnGlossyScreen() throws {
        let cal = try calibration()
        var pipe = TouchPipeline(calibration: cal)
        let scene = SyntheticCameraScene(screenQuad: quad)
        let target = Point2(0.4, 0.55)
        let tip = try XCTUnwrap(cal.mapper.toCamera(target))
        // Approach (gap 24 → 0), hold, lift.
        let gaps: [Double] = [24, 20, 16, 12, 9, 6, 3, 1, 0, 0, 0, 0, 0, 0, 2, 6, 10, 14, 18, 22, 26, 26, 26]
        var states: [TouchPointState] = []
        var downPos: Point2?
        for (i, g) in gaps.enumerated() {
            let f = SyntheticFinger(tip: tip, reflectionGapPx: g)
            let img = scene.render(fingers: [f], seed: UInt64(i))
            let c = FingertipCandidate(handId: 0, finger: .index, tipPx: tip, dipPx: f.dip, confidence: 0.85)
            let out = pipe.process(timestampUs: UInt64(1_000_000 + i * 16_667), candidates: [c], luma: img)
            XCTAssertEqual(out.mode, .touch)
            for p in out.points {
                states.append(p.state)
                if p.state == .down { downPos = Point2(Coordinates.fromU16(p.x), Coordinates.fromU16(p.y)) }
                XCTAssertEqual(p.sizeMm10, 120)
                XCTAssertEqual(p.confidence, 217)
            }
        }
        XCTAssertEqual(states.filter { $0 == .down }.count, 1, "\(states)")
        XCTAssertEqual(states.filter { $0 == .up }.count, 3, "\(states)")
        let d = try XCTUnwrap(downPos)
        XCTAssertEqual(d.x, target.x, accuracy: 0.002)
        XCTAssertEqual(d.y, target.y, accuracy: 0.002)
        XCTAssertEqual(states.last, .hover)
    }

    func testOutsideAndLowConfidenceAreDropped() throws {
        let cal = try calibration()
        var pipe = TouchPipeline(calibration: cal)
        let inside = try XCTUnwrap(cal.mapper.toCamera(Point2(1.01, 0.5)))   // 1 % outside: kept, clamped
        let outside = try XCTUnwrap(cal.mapper.toCamera(Point2(1.05, 0.5)))  // 5 % outside: dropped
        let out = pipe.process(timestampUs: 0, candidates: [
            FingertipCandidate(handId: 0, finger: .index, tipPx: inside, confidence: 0.9),
            FingertipCandidate(handId: 1, finger: .index, tipPx: outside, confidence: 0.9),
            FingertipCandidate(handId: 1, finger: .index, tipPx: Point2(300, 200), confidence: 0.2),
        ], luma: nil)
        XCTAssertEqual(out.fingertipCount, 1)
        XCTAssertEqual(out.points.count, 1)
        XCTAssertEqual(out.points[0].x, 65535)
    }

    struct FixedDepth: DepthSampler {
        var mm: Double
        func distanceToScreenMm(atCamera cameraPx: Point2) -> Double? { mm }
    }

    func testLidarGateAndHover() throws {
        var cfg = TouchConfig()
        cfg.lidarEnabled = true
        var pipe = TouchPipeline(config: cfg, calibration: try calibration())
        let c = FingertipCandidate(handId: 0, finger: .index, tipPx: Point2(300, 180), confidence: 0.9)
        XCTAssertTrue(pipe.process(timestampUs: 0, candidates: [c], luma: nil, depth: FixedDepth(mm: 600)).points.isEmpty)
        let out = pipe.process(timestampUs: 16_667, candidates: [c], luma: nil, depth: FixedDepth(mm: 40))
        XCTAssertEqual(out.points.first?.hoverMm, 40)
    }

    func testMatteScreenFallsBackToDwellInAutoMode() throws {
        var pipe = TouchPipeline(calibration: try calibration())
        var matte = SyntheticCameraScene(screenQuad: quad)
        matte.glossy = false
        let tip = Point2(320, 180)
        let f = SyntheticFinger(tip: tip)
        let img = matte.render(fingers: [f])
        let c = FingertipCandidate(handId: 0, finger: .index, tipPx: tip, dipPx: f.dip, confidence: 0.9)
        var modeAt9 = InputMode.touch
        var last: PipelineOutput?
        for i in 0..<(30 * 11) {
            last = pipe.process(timestampUs: UInt64(i) * 33_333, candidates: [c], luma: img)
            if i == 30 * 9 { modeAt9 = last!.mode }
        }
        XCTAssertEqual(modeAt9, .touch)
        XCTAssertEqual(last?.mode, .dwell)
        XCTAssertEqual(last?.reflectionAutoDisabled, true)
        // In dwell mode the still finger clicks.
        var sawDown = false
        for i in 0..<40 {
            let out = pipe.process(timestampUs: UInt64(330 + i) * 33_333, candidates: [c], luma: img)
            if out.points.contains(where: { $0.state == .down }) { sawDown = true }
        }
        XCTAssertTrue(sawDown)
        // Explicit touch mode never falls back.
        var cfg = TouchConfig()
        cfg.detectMode = .touch
        pipe.setConfig(cfg)
        XCTAssertEqual(pipe.mode, .touch)
    }

    func testNoCalibrationOutputsNothing() {
        var pipe = TouchPipeline()
        let out = pipe.process(timestampUs: 0, candidates: [FingertipCandidate(handId: 0, finger: .index, tipPx: Point2(1, 1), confidence: 1)], luma: nil)
        XCTAssertTrue(out.points.isEmpty)
    }
}
