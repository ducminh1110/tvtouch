import Foundation
import XCTest
import TVTouchProtocol
import CalibrationKit
import ReplayCore
@testable import TouchEngine

final class DetectorTests: XCTestCase {
    let scene = SyntheticCameraScene(screenQuad: Quad(topLeft: Point2(20, 20), topRight: Point2(620, 20),
                                                      bottomRight: Point2(620, 340), bottomLeft: Point2(20, 340)))

    private func candidate(_ f: SyntheticFinger) -> FingertipCandidate {
        FingertipCandidate(handId: 0, finger: .index, tipPx: f.tip, dipPx: f.dip, confidence: 0.9)
    }

    func testReflectionGapIsMeasured() {
        var det = ReflectionDetector()
        for gap in [0.0, 2.0, 4.0, 7.0, 12.0, 20.0, 30.0] {
            let f = SyntheticFinger(tip: Point2(300, 180), reflectionGapPx: gap)
            let img = scene.render(fingers: [f], seed: UInt64(gap))
            let m = det.measure(img, candidate: candidate(f))
            guard let g = m.gapPx else { return XCTFail("gap \(gap): \(m)") }
            XCTAssertEqual(g, gap, accuracy: 1.5, "gap \(gap)")
        }
    }

    func testMatteScreenReportsNotFound() {
        var det = ReflectionDetector()
        var matte = scene
        matte.glossy = false
        let f = SyntheticFinger(tip: Point2(300, 180), reflectionGapPx: 0)
        XCTAssertEqual(det.measure(matte.render(fingers: [f]), candidate: candidate(f)), .notFound)
    }

    func testEdgesAreUnmeasurable() {
        var det = ReflectionDetector()
        let f = SyntheticFinger(tip: Point2(2, 5))
        XCTAssertEqual(det.measure(scene.render(fingers: [f]), candidate: candidate(f)), .unmeasurable)
        let flat = GrayImage(width: 64, height: 64, fill: 50)
        XCTAssertEqual(det.measure(flat, candidate: FingertipCandidate(handId: 0, finger: .index, tipPx: Point2(32, 32), confidence: 1)),
                       .unmeasurable, "no texture")
    }

    func testHysteresis() {
        var h = ReflectionHysteresis()
        XCTAssertEqual(h.score(.found(gapPx: 6, ncc: 0.9), touchGapPx: 4, releaseGapPx: 8), 0)
        XCTAssertEqual(h.score(.found(gapPx: 3.5, ncc: 0.9), touchGapPx: 4, releaseGapPx: 8), 1)
        XCTAssertEqual(h.score(.found(gapPx: 6, ncc: 0.9), touchGapPx: 4, releaseGapPx: 8), 1, "inside band keeps touching")
        XCTAssertEqual(h.score(.unmeasurable, touchGapPx: 4, releaseGapPx: 8), nil)
        for _ in 0..<ReflectionHysteresis.maxMissingWhileTouching {
            XCTAssertNil(h.score(.notFound, touchGapPx: 4, releaseGapPx: 8))
        }
        XCTAssertEqual(h.score(.notFound, touchGapPx: 4, releaseGapPx: 8), 0)
        XCTAssertEqual(h.score(.found(gapPx: 6, ncc: 0.9), touchGapPx: 4, releaseGapPx: 8), 0)
        _ = h.score(.found(gapPx: 1, ncc: 0.9), touchGapPx: 4, releaseGapPx: 8)
        XCTAssertEqual(h.score(.found(gapPx: 8, ncc: 0.9), touchGapPx: 4, releaseGapPx: 8), 0)
    }

    func testAvailabilityDisablesAfterTenSecondsWithoutReflection() {
        var a = ReflectionAvailability()
        for _ in 0..<(60 * 9) { a.update(dt: 1.0 / 60, fingertipsMeasured: true, anyFound: false, autoDisableSec: 10) }
        // Time without fingertips does not count.
        for _ in 0..<600 { a.update(dt: 1.0 / 60, fingertipsMeasured: false, anyFound: false, autoDisableSec: 10) }
        XCTAssertFalse(a.disabled)
        for _ in 0..<61 { a.update(dt: 1.0 / 60, fingertipsMeasured: true, anyFound: false, autoDisableSec: 10) }
        XCTAssertTrue(a.disabled)

        var b = ReflectionAvailability()
        b.update(dt: 1.0 / 60, fingertipsMeasured: true, anyFound: true, autoDisableSec: 10)
        for _ in 0..<2000 { b.update(dt: 1.0 / 60, fingertipsMeasured: true, anyFound: false, autoDisableSec: 10) }
        XCTAssertFalse(b.disabled, "once a reflection was seen the screen is glossy")
    }

    func testLaserSpot() {
        let on = SyntheticFinger(tip: Point2(300, 180), laserSpot: true)
        let off = SyntheticFinger(tip: Point2(300, 180), laserSpot: false)
        let contact = on.tip + on.axis * (on.widthPx * 0.3)
        let sOn = LaserDetector.score(scene.render(fingers: [on]), at: contact, radiusPx: 5, saturationLevel: 240)
        let sOff = LaserDetector.score(scene.render(fingers: [off]), at: contact, radiusPx: 5, saturationLevel: 240)
        XCTAssertGreaterThan(try XCTUnwrap(sOn), 0.9)
        XCTAssertEqual(try XCTUnwrap(sOff), 0, accuracy: 1e-9)
        XCTAssertNil(LaserDetector.score(scene.render(fingers: []), at: Point2(1, 1), radiusPx: 5, saturationLevel: 240))
    }

    func testLidarGate() {
        let g = LidarGate(maxDistanceMm: 250)
        XCTAssertTrue(g.accepts(distanceMm: nil))
        XCTAssertTrue(g.accepts(distanceMm: 249))
        XCTAssertFalse(g.accepts(distanceMm: 400))
        XCTAssertEqual(LidarGate.hoverByte(distanceMm: nil), 255)
        XCTAssertEqual(LidarGate.hoverByte(distanceMm: 12.4), 12)
        XCTAssertEqual(LidarGate.hoverByte(distanceMm: 900), 254)
        XCTAssertNil(NoStereoDetector().score(normalized: .zero, timestampUs: 0))
    }

    func testCombinerAndClassifier() {
        let comb = ScoreCombiner(config: TouchConfig())
        let both = EnabledDetectors(reflection: true, laser: true)
        XCTAssertEqual(try XCTUnwrap(comb.combine(DetectorScores(reflection: 1, laser: 1), enabled: both)), 1.7, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(comb.combine(DetectorScores(reflection: 1, laser: 1), enabled: EnabledDetectors(reflection: true, laser: false))), 0.7, accuracy: 1e-12)
        XCTAssertNil(comb.combine(DetectorScores(), enabled: both))

        var c = TouchClassifier()
        XCTAssertFalse(c.update(score: 0.7, downThreshold: 0.6, upThreshold: 0.4, confirmFrames: 2))
        XCTAssertFalse(c.update(score: 0.5, downThreshold: 0.6, upThreshold: 0.4, confirmFrames: 2), "streak broken")
        XCTAssertFalse(c.update(score: 0.7, downThreshold: 0.6, upThreshold: 0.4, confirmFrames: 2))
        XCTAssertFalse(c.update(score: nil, downThreshold: 0.6, upThreshold: 0.4, confirmFrames: 2), "nil keeps streak")
        XCTAssertTrue(c.update(score: 0.7, downThreshold: 0.6, upThreshold: 0.4, confirmFrames: 2))
        XCTAssertTrue(c.update(score: 0.4, downThreshold: 0.6, upThreshold: 0.4, confirmFrames: 2))
        XCTAssertFalse(c.update(score: 0.0, downThreshold: 0.6, upThreshold: 0.4, confirmFrames: 2))
    }

    func testSensitivityShiftsThresholds() {
        var cfg = TouchConfig()
        cfg.sensitivity = 1.0
        XCTAssertEqual(cfg.effectiveTouchDownScore, 0.5, accuracy: 1e-12)
        XCTAssertEqual(cfg.effectiveTouchUpScore, 0.3, accuracy: 1e-12)
        cfg.sensitivity = 0
        XCTAssertEqual(cfg.effectiveTouchDownScore, 0.7, accuracy: 1e-12)
    }
}

final class DwellTests: XCTestCase {
    func testClickThenDragThenDrop() {
        var d = DwellClicker(radiusMm: 8, clickMs: 600, dragMs: 600)
        var t = 0.0
        let dt = 1.0 / 60
        var events: [(Double, DwellEvent)] = []
        func feed(_ p: Point2, until end: Double) {
            while t < end - 1e-9 {
                let e = d.update(position: p, t: t)
                if e != .hover && e != .hold { events.append((t, e)) }
                t += dt
            }
        }
        // Moving pointer: no click.
        for i in 0..<30 { _ = d.update(position: Point2(Double(i) * 10, 0), t: t); t += dt }
        XCTAssertTrue(events.isEmpty)
        let start = t
        feed(Point2(300, 0) + Point2(1, -1), until: start + 0.7)
        XCTAssertEqual(events.count, 2, "click = down + up")
        if case .down(let at)? = events.first?.1 { XCTAssertEqual(at.x, 301, accuracy: 0.01) } else { XCTFail() }
        XCTAssertEqual(events.first!.0 - start, 0.6, accuracy: 2 * dt)
        XCTAssertEqual(events[1].1, .up)
        // Keep still → drag start 600 ms later.
        feed(Point2(301, -1), until: start + 1.35)
        XCTAssertEqual(events.count, 3)
        if case .down = events[2].1 {} else { XCTFail("drag down expected") }
        XCTAssertEqual(events[2].0 - start, 1.2, accuracy: 2 * dt)
        // Drag: move away (holds), then dwell → drop (up).
        for i in 0..<20 {
            XCTAssertEqual(d.update(position: Point2(301 + Double(i) * 5, -1), t: t), .hold)
            t += dt
        }
        let dropStart = t
        feed(Point2(400, -1), until: dropStart + 0.7)
        XCTAssertEqual(events.count, 4)
        XCTAssertEqual(events[3].1, .up)
        // Still after the drop: no new click until the finger moves away.
        feed(Point2(400, -1), until: t + 1.5)
        XCTAssertEqual(events.count, 4)
    }

    func testJitterWithinRadiusStillClicks() {
        var d = DwellClicker(radiusMm: 8, clickMs: 600, dragMs: 600)
        var rng = SeededGenerator(seed: 3)
        var clicked = false
        for i in 0..<45 {
            let p = Point2(100 + Double.random(in: -3...3, using: &rng), 50 + Double.random(in: -3...3, using: &rng))
            if case .down = d.update(position: p, t: Double(i) / 60) { clicked = true }
        }
        XCTAssertTrue(clicked)
    }
}
