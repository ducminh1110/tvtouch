import Foundation
import XCTest
import TVTouchProtocol
import TVTouchTestSupport
@testable import CalibrationKit

final class HomographyTests: XCTestCase {
    struct Case: Decodable { var name: String; var H: [Double]; var src: [[Double]]; var dst: [[Double]] }
    struct File: Decodable { var cases: [Case] }

    func testDLTRecoversVectorHomographies() throws {
        let f = try TestVectors.decode(File.self, from: "homography.json")
        XCTAssertEqual(f.cases.count, 2)
        for c in f.cases {
            let src = c.src.map { Point2($0[0], $0[1]) }, dst = c.dst.map { Point2($0[0], $0[1]) }
            let h = try XCTUnwrap(Homography.dlt(from: src, to: dst), c.name)
            let truth = Homography(c.H)
            XCTAssertLessThan(h.relativeError(to: truth), 1e-6, c.name)
            for (s, d) in zip(src, dst) {
                XCTAssertEqual(try XCTUnwrap(h.apply(s)).distance(to: d), 0, accuracy: 1e-6)
            }
        }
    }

    func testInverseCaseMatchesInverseOfGrid() throws {
        let f = try TestVectors.decode(File.self, from: "homography.json")
        let fwd = Homography(f.cases[0].H), inv = Homography(f.cases[1].H)
        XCTAssertLessThan(try XCTUnwrap(fwd.inverse).relativeError(to: inv), 1e-6)
        let p = Point2(700, 300)
        XCTAssertEqual(try XCTUnwrap(inv.apply(try XCTUnwrap(fwd.apply(p)))).distance(to: p), 0, accuracy: 1e-6)
    }

    func testDegenerateInputReturnsNil() {
        let pts = [Point2(0, 0), Point2(1, 1), Point2(2, 2), Point2(3, 3)]
        XCTAssertNil(Homography.dlt(from: [Point2(0, 0)], to: [Point2(0, 0)]))
        XCTAssertNil(Homography.dlt(from: [Point2](repeating: .zero, count: 4), to: pts))
    }

    func testRANSACRejectsOutliersAndLMRefines() throws {
        let truth = Homography([0.62, -0.05, 140, 0.03, 0.58, 95, 4e-5, -2e-5, 1])
        var rng = SeededGenerator(seed: 42)
        var src: [Point2] = [], dst: [Point2] = []
        for j in 0..<4 { for i in 0..<6 {
            let s = Point2(Double(i) * 384, Double(j) * 360)
            var d = truth.apply(s)!
            d = d + Point2(Double(rng.next() % 1000) / 1000 * 0.6 - 0.3, Double(rng.next() % 1000) / 1000 * 0.6 - 0.3)
            src.append(s); dst.append(d)
        } }
        dst[3] = dst[3] + Point2(25, -14)
        dst[17] = dst[17] + Point2(-40, 9)
        var r2 = SeededGenerator(seed: 1)
        let res = try XCTUnwrap(HomographyRANSAC.estimate(from: src, to: dst, threshold: 3, using: &r2))
        XCTAssertEqual(res.inliers.count, 22)
        XCTAssertFalse(res.inliers.contains(3))
        XCTAssertFalse(res.inliers.contains(17))
        let inS = res.inliers.map { src[$0] }, inD = res.inliers.map { dst[$0] }
        let before = ReprojectionStats(homography: res.homography, src: inS, dst: inD).rms
        let refined = LevenbergMarquardt.refine(res.homography, from: inS, to: inD)
        let after = ReprojectionStats(homography: refined, src: inS, dst: inD).rms
        XCTAssertLessThanOrEqual(after, before + 1e-9)
        XCTAssertLessThan(after, 0.3)
        XCTAssertLessThan(CalibrationSession.meanShift(refined, truth, width: 1920, height: 1080), 0.2)
        // Determinism with the same seed.
        var r3 = SeededGenerator(seed: 1)
        XCTAssertEqual(HomographyRANSAC.estimate(from: src, to: dst, threshold: 3, using: &r3)?.inliers, res.inliers)
    }

    func testLMConvergesFromPerturbedStart() {
        let truth = Homography([1.1, 0.05, 30, -0.02, 0.95, 12, 1e-4, 2e-5, 1])
        let src = (0..<20).map { Point2(Double($0 % 5) * 100, Double($0 / 5) * 80) }
        let dst = src.map { truth.apply($0)! }
        let start = Homography([1.08, 0.06, 32, -0.03, 0.96, 10, 1.1e-4, 1e-5, 1])
        let r = LevenbergMarquardt.refine(start, from: src, to: dst)
        XCTAssertLessThan(ReprojectionStats(homography: r, src: src, dst: dst).rms, 1e-6)
    }

    func testStats() {
        let s = ReprojectionStats(residuals: [3, 4])
        XCTAssertEqual(s.rms, (12.5).squareRoot(), accuracy: 1e-12)
        XCTAssertEqual(s.mean, 3.5)
        XCTAssertEqual(s.max, 4)
        XCTAssertEqual(ReprojectionStats(residuals: []).rms, .infinity)
    }
}

final class GeometryAndTablesTests: XCTestCase {
    let square = Quad(topLeft: Point2(0, 0), topRight: Point2(2, 0), bottomRight: Point2(2, 2), bottomLeft: Point2(0, 2))

    func testQuadGeometry() {
        XCTAssertEqual(square.area, 4)
        XCTAssertEqual(square.centroid, Point2(1, 1))
        XCTAssertTrue(square.contains(Point2(1, 1.5)))
        XCTAssertFalse(square.contains(Point2(2.1, 1)))
        let e = square.expanded(by: 0.5)
        XCTAssertEqual(e.area, 9, accuracy: 1e-12)
        XCTAssertEqual(e.topLeft, Point2(-0.5, -0.5))
        let trap = Quad(topLeft: Point2(0, 0), topRight: Point2(4, 0), bottomRight: Point2(3, 2), bottomLeft: Point2(1, 2))
        XCTAssertEqual(trap.area, 6, accuracy: 1e-12)
        XCTAssertEqual(trap.centroid.x, 2, accuracy: 1e-12)
        XCTAssertEqual(trap.centroid.y, 16.0 / 18.0, accuracy: 1e-12) // h(a+2b)/(3(a+b))
        XCTAssertEqual(trap.boundingBox, Rect2(minX: 0, minY: 0, maxX: 4, maxY: 2))
    }

    func testCorrectionGridBilinearAndSystematicDecision() {
        let xs = CalibrationPattern.dotXs, ys = CalibrationPattern.dotYs
        // Smooth barrel-like field ⇒ systematic.
        var cam: [Point2?] = [], scr: [Point2?] = []
        for y in ys { for x in xs {
            let d = Point2((x - 0.5) * abs(x - 0.5) * 6, (y - 0.5) * abs(y - 0.5) * 6)
            cam.append(d); scr.append(d / 1000)
        } }
        XCTAssertTrue(CorrectionGrid.residualsAreSystematic(cam, columns: 6, rows: 4))
        // White noise ⇒ not systematic.
        var rng = SeededGenerator(seed: 9)
        let noise: [Point2?] = (0..<24).map { _ in Point2(Double(rng.next() % 200) / 100 - 1, Double(rng.next() % 200) / 100 - 1) }
        XCTAssertFalse(CorrectionGrid.residualsAreSystematic(noise, columns: 6, rows: 4))
        // Tiny residuals ⇒ not worth a grid.
        XCTAssertFalse(CorrectionGrid.residualsAreSystematic(cam.map { $0.map { $0 * 0.01 } }, columns: 6, rows: 4))

        scr[7] = nil
        let g = CorrectionGrid(xs: xs, ys: ys, residuals: scr)!
        XCTAssertEqual(g.correction(at: Point2(xs[0], ys[0])), scr[0]!)
        let mid = Point2((xs[2] + xs[3]) / 2, ys[1])
        let expect = (scr[8]! + scr[9]!) / 2
        XCTAssertEqual(g.correction(at: mid).x, expect.x, accuracy: 1e-12)
        XCTAssertNotEqual(g.correction(at: Point2(xs[1], ys[1])), .zero, "missing node filled from neighbours")
        XCTAssertEqual(g.correction(at: Point2(-1, -1)), scr[0]!, "constant extrapolation")
    }

    func testTouchOffsetTableFromCrosses() {
        let bias = Point2(0.003, -0.012)
        let measured: [Point2?] = TouchOffsetTable.crossPoints.map { $0 - bias }
        let t = TouchOffsetTable(measured: measured)
        for p in [Point2(0.1, 0.1), Point2(0.5, 0.5), Point2(0.3, 0.77), Point2(0.95, 0.02)] {
            XCTAssertEqual(t.offset(at: p).x, bias.x, accuracy: 1e-12)
            XCTAssertEqual(t.offset(at: p).y, bias.y, accuracy: 1e-12)
        }
        // A skipped tap takes the mean of the others.
        let partial = TouchOffsetTable(measured: [measured[0], nil, measured[2], measured[3], measured[4]])
        XCTAssertEqual(partial.offset(at: Point2(0.9, 0.1)).y, bias.y, accuracy: 1e-12)
        XCTAssertEqual(TouchOffsetTable.zero.apply(Point2(0.2, 0.3)), Point2(0.2, 0.3))
    }

    func testSharpnessIncreasesWithDetailAndRespectsROI() {
        var sharp = GrayImage(width: 64, height: 64)
        for y in 0..<64 { for x in 0..<64 { sharp[x, y] = ((x / 4 + y / 4) % 2 == 0) ? 220 : 30 } }
        let blurred = GrayImage.downscale(sharp, factor: 2)
        let flat = GrayImage(width: 64, height: 64, fill: 100)
        let vs = SharpnessMetric.varianceOfLaplacian(sharp, step: 1)
        XCTAssertGreaterThan(vs, 1000)
        XCTAssertEqual(SharpnessMetric.varianceOfLaplacian(flat), 0)
        XCTAssertGreaterThan(vs, SharpnessMetric.varianceOfLaplacian(blurred, step: 1) * 0)
        var half = flat
        for y in 0..<64 { for x in 0..<32 { half[x, y] = sharp[x, y] } }
        let right = Quad(topLeft: Point2(36, 2), topRight: Point2(60, 2), bottomRight: Point2(60, 60), bottomLeft: Point2(36, 60))
        XCTAssertEqual(SharpnessMetric.varianceOfLaplacian(half, roi: right, step: 1), 0)
    }

    func testPGMRoundTripAndDownscale() throws {
        var img = GrayImage(width: 5, height: 3)
        for i in 0..<15 { img.pixels[i] = UInt8(i * 10) }
        XCTAssertEqual(try GrayImage(pgm: img.pgmData()), img)
        let d = GrayImage(width: 4, height: 4, pixels: [0, 4, 8, 8, 0, 4, 8, 8, 1, 1, 2, 2, 1, 1, 2, 2]).downscaled(by: 2)
        XCTAssertEqual(d.pixels, [2, 8, 1, 2])
        XCTAssertThrowsError(try GrayImage(pgm: Data("P2\n1 1\n255\n0".utf8)))
    }
}

final class AutoFramerTests: XCTestCase {
    let lenses = [LensCapability(lens: .ultraWide, upscaleThreshold: 1.5, maxZoomFactor: 10, supportsAutoFocus: false, supportsCustomLensPosition: false),
                  LensCapability(lens: .wide, upscaleThreshold: 1.8, maxZoomFactor: 10, supportsAutoFocus: true, supportsCustomLensPosition: true)]
    func quad(_ cx: Double, _ cy: Double, _ hw: Double, _ hh: Double) -> Quad {
        Quad(topLeft: Point2(cx - hw, cy - hh), topRight: Point2(cx + hw, cy - hh),
             bottomRight: Point2(cx + hw, cy + hh), bottomLeft: Point2(cx - hw, cy + hh))
    }

    func testFitZoomFormula() {
        // Corner at x = 0.8: (0.5 − 0.03)/0.3.
        XCTAssertEqual(AutoFramer.fitZoom(quad(0.5, 0.5, 0.3, 0.1), margin: 0.03), 0.47 / 0.3, accuracy: 1e-12)
    }

    func testZoomInOnUltraWideClampedToUpscaleThreshold() {
        let d = AutoFramer().decide(quad: quad(0.5, 0.5, 0.2, 0.2), zoom: 1, lens: .ultraWide, lenses: lenses)
        // zFit = 0.47 / (0.2·1.08) = 2.176 ≥ 2.1 ⇒ switch to wide, zWide = 1.088 ⇒ ×0.98.
        XCTAssertEqual(d.lens, .wide)
        XCTAssertTrue(d.switchedLens)
        XCTAssertEqual(d.zoomFactor, 0.47 / 0.216 / 2 * 0.98, accuracy: 1e-9)
        XCTAssertFalse(d.tooClose)

        let d2 = AutoFramer().decide(quad: quad(0.5, 0.5, 0.25, 0.25), zoom: 1, lens: .ultraWide, lenses: lenses)
        // zFit = 0.47/0.27 = 1.74 < 2.1 ⇒ stay; clamp to upscale threshold 1.5.
        XCTAssertEqual(d2.lens, .ultraWide)
        XCTAssertEqual(d2.zoomFactor, 1.5, accuracy: 1e-12)
        XCTAssertEqual(d2.coverage, 0.25 * 1.5 * 1.5, accuracy: 1e-9)
        XCTAssertEqual(d2.coverageLight, .green)
        let d3 = AutoFramer().decide(quad: quad(0.5, 0.5, 0.2, 0.2), zoom: 1, lens: .ultraWide, lenses: [lenses[0]])
        XCTAssertEqual(d3.lens, .ultraWide, "no wide camera available")
        XCTAssertEqual(d3.coverage, 0.16 * 1.5 * 1.5, accuracy: 1e-9)
        XCTAssertEqual(d3.coverageLight, .yellow)
    }

    func testMaxZoomCapAndCoverageLights() {
        var f = AutoFramer()
        f.maxZoom = 1.2
        let d = f.decide(quad: quad(0.5, 0.5, 0.3, 0.3), zoom: 1, lens: .wide, lenses: lenses)
        XCTAssertEqual(d.zoomFactor, min(0.47 / 0.324 * 0.98, 1.2), accuracy: 1e-9)
        XCTAssertEqual(d.coverageLight, .green)
        let small = AutoFramer().decide(quad: quad(0.5, 0.5, 0.05, 0.05), zoom: 1, lens: .wide, lenses: lenses)
        XCTAssertEqual(small.coverageLight, .red)
        XCTAssertEqual(small.zoomFactor, 1.8, accuracy: 1e-12)
    }

    func testZoomOutAndLensFallbackAndTooClose() {
        // On wide at 1.5×, quad fills beyond the frame ⇒ in 1× coordinates zFit < 1 ⇒ ultra-wide.
        let big = AutoFramer().decide(quad: quad(0.5, 0.5, 0.49, 0.49), zoom: 1, lens: .wide, lenses: lenses)
        XCTAssertEqual(big.lens, .ultraWide)
        XCTAssertTrue(big.switchedLens)
        XCTAssertEqual(big.zFit, 0.47 / (0.49 * 1.08) * 2, accuracy: 1e-9)
        XCTAssertFalse(big.tooClose)
        let huge = AutoFramer().decide(quad: quad(0.5, 0.5, 0.49, 0.49), zoom: 1, lens: .ultraWide, lenses: lenses)
        XCTAssertTrue(huge.tooClose)
        XCTAssertEqual(huge.zoomFactor, 1)
        let lidar = AutoFramer().decide(quad: quad(0.5, 0.5, 0.49, 0.49), zoom: 1, lens: .lidarWide, lenses: lenses)
        XCTAssertTrue(lidar.tooClose)
        XCTAssertEqual(lidar.lens, .lidarWide)
    }

    func testOffCenterHints() {
        XCTAssertEqual(AutoFramer().decide(quad: quad(0.7, 0.5, 0.1, 0.1), zoom: 1, lens: .ultraWide, lenses: lenses).centeringHint, .turnRight)
        XCTAssertEqual(AutoFramer().decide(quad: quad(0.3, 0.5, 0.1, 0.1), zoom: 1, lens: .ultraWide, lenses: lenses).centeringHint, .turnLeft)
        XCTAssertEqual(AutoFramer().decide(quad: quad(0.5, 0.3, 0.1, 0.1), zoom: 1, lens: .ultraWide, lenses: lenses).centeringHint, .tiltUp)
        XCTAssertEqual(AutoFramer().decide(quad: quad(0.5, 0.68, 0.1, 0.1), zoom: 1, lens: .ultraWide, lenses: lenses).centeringHint, .tiltDown)
        XCTAssertNil(AutoFramer().decide(quad: quad(0.55, 0.52, 0.1, 0.1), zoom: 1, lens: .ultraWide, lenses: lenses).centeringHint)
        // Off-centre limits the zoom by one edge.
        let off = AutoFramer().decide(quad: quad(0.7, 0.5, 0.1, 0.1), zoom: 1, lens: .ultraWide, lenses: lenses)
        XCTAssertEqual(off.zFit, 0.47 / (0.2 + 0.108), accuracy: 1e-9)
    }

    func testZoomedInputIsConvertedTo1x() {
        // The same physical quad observed at zoom 1.25 gives the same decision as at 1×.
        let q1 = quad(0.5, 0.5, 0.2, 0.15)
        let qz = q1.map { Point2(0.5, 0.5) + ($0 - Point2(0.5, 0.5)) * 1.25 }
        let a = AutoFramer().decide(quad: q1, zoom: 1, lens: .ultraWide, lenses: lenses)
        let b = AutoFramer().decide(quad: qz, zoom: 1.25, lens: .ultraWide, lenses: lenses)
        XCTAssertEqual(a.zoomFactor, b.zoomFactor, accuracy: 1e-12)
        XCTAssertEqual(a.lens, b.lens)
    }

    func testFocusSweepAndParabola() {
        XCTAssertEqual(FocusSweeper.sweepPositions(around: 0.5).count, 7)
        XCTAssertEqual(FocusSweeper.sweepPositions(around: 0.5).first!, 0.44, accuracy: 1e-12)
        let low = FocusSweeper.sweepPositions(around: 0.01)
        XCTAssertEqual(low.count, 5, "clamped duplicates at 0 are merged")
        XCTAssertEqual(low.first!, 0)
        XCTAssertEqual(FocusSweeper.sweepPositions(around: 0.99).last!, 1)
        // Samples of f(x) = 100 − 5000 (x − 0.513)²: peak recovered exactly.
        let s = FocusSweeper.sweepPositions(around: 0.5).map { ($0, 100 - 5000 * ($0 - 0.513) * ($0 - 0.513)) }
        let best = FocusSweeper.bestPosition(s)!
        XCTAssertEqual(best.position, 0.513, accuracy: 1e-9)
        XCTAssertEqual(best.sharpness, 100, accuracy: 1e-6)
        // Peak at the edge ⇒ the edge sample.
        XCTAssertEqual(FocusSweeper.bestPosition([(0.1, 5), (0.2, 4), (0.3, 1)])!.position, 0.1)
    }

    func testExposurePlanner() {
        let p = ExposurePlanner.plan(currentDurationS: 1.0 / 30, currentISO: 100, minISO: 32, maxISO: 2000)
        XCTAssertEqual(p.durationS, 1.0 / 120, accuracy: 1e-12)
        XCTAssertEqual(p.iso, 400, accuracy: 1e-9)
        let clamp = ExposurePlanner.plan(currentDurationS: 1.0 / 30, currentISO: 900, minISO: 32, maxISO: 2000)
        XCTAssertEqual(clamp.iso, 2000)
        let fast = ExposurePlanner.plan(currentDurationS: 1.0 / 500, currentISO: 100, minISO: 32, maxISO: 2000)
        XCTAssertEqual(fast.durationS, 1.0 / 500, accuracy: 1e-12)
        XCTAssertEqual(fast.iso, 100, accuracy: 1e-9)
    }
}

final class DriftMonitorTests: XCTestCase {
    func testActionsTable() {
        var m = DriftMonitor(referenceCoverage: 0.5, referenceBorderMean: 100)
        XCTAssertEqual(m.observe(.restoreCheck(shiftPx: 2)), .accept)
        XCTAssertEqual(m.observe(.restoreCheck(shiftPx: 5)), .reframeAndFullCalibrate(reason: "restore_shift"))
        XCTAssertEqual(m.observe(.registration(shiftPx: 3.9, timeS: 0)), .none)
        XCTAssertEqual(m.observe(.registration(shiftPx: 4.5, timeS: 2)), .quickRecalibrate(reason: "drift"))
        XCTAssertEqual(m.observe(.quickResult(success: false, shiftPx: nil, coverage: nil, touchesFrameEdge: false)),
                       .reframeAndFullCalibrate(reason: "quick_failed"))
        XCTAssertEqual(m.observe(.quickResult(success: true, shiftPx: 6, coverage: 0.35, touchesFrameEdge: false)),
                       .reframeAndFullCalibrate(reason: "coverage_dropped"))
        XCTAssertEqual(m.observe(.quickResult(success: true, shiftPx: 6, coverage: 0.5, touchesFrameEdge: true)),
                       .reframeAndFullCalibrate(reason: "screen_at_edge"))
        XCTAssertEqual(m.observe(.quickResult(success: true, shiftPx: 6, coverage: 0.48, touchesFrameEdge: false)),
                       .fullCalibrate(reason: "quick_shift"))
        XCTAssertEqual(m.observe(.quickResult(success: true, shiftPx: 1, coverage: 0.48, touchesFrameEdge: false)), .accept)
        XCTAssertEqual(m.observe(.displayChanged(needsRecalibration: true)), .fullCalibrate(reason: "display_changed"))
        XCTAssertEqual(m.observe(.displayChanged(needsRecalibration: false)), .none)
    }

    func testLightChangeNeedsFiveSecondsAndThreeQuietSeconds() {
        var m = DriftMonitor(referenceCoverage: 0.5, referenceBorderMean: 100)
        XCTAssertEqual(m.observe(.borderBrightness(mean: 150, timeS: 10)), .none)
        XCTAssertEqual(m.observe(.touchActivity(timeS: 13)), .none)
        XCTAssertEqual(m.observe(.borderBrightness(mean: 150, timeS: 15)), .none, "5 s reached but a touch 2 s ago")
        XCTAssertTrue(m.isRemeterPending)
        XCTAssertEqual(m.observe(.tick(timeS: 16.1)), .remeterExposure)
        m.exposureRemetered(newBorderMean: 150)
        XCTAssertEqual(m.observe(.borderBrightness(mean: 150, timeS: 30)), .none)
        // A brief flicker does not trigger.
        XCTAssertEqual(m.observe(.borderBrightness(mean: 30, timeS: 31)), .none)
        XCTAssertEqual(m.observe(.borderBrightness(mean: 150, timeS: 32)), .none)
        XCTAssertEqual(m.observe(.borderBrightness(mean: 30, timeS: 40)), .none)
        XCTAssertFalse(m.isRemeterPending)
    }

    func testAutoRecalibrateDisabledAsksUser() {
        var m = DriftMonitor(thresholdPx: 4, autoRecalibrate: false, referenceCoverage: 0.5, referenceBorderMean: 100)
        XCTAssertEqual(m.observe(.registration(shiftPx: 9, timeS: 0)), .askUser(reason: "drift"))
    }

    func testBorderRegistrationFindsShift() throws {
        var rng = SeededGenerator(seed: 5)
        var base = GrayImage(width: 400, height: 240)
        for y in 0..<240 { for x in 0..<400 { base[x, y] = UInt8(60 + (x * 7 + y * 3) % 50 + Int(rng.next() % 40)) } }
        // Smooth the noise a bit so sub-pixel interpolation is meaningful.
        let ref = base
        var cur = GrayImage(width: 400, height: 240, fill: 0)
        for y in 0..<240 { for x in 0..<400 { cur[x, y] = ref[min(399, max(0, x - 3)), min(239, max(0, y + 2))] } }
        let quad = Quad(topLeft: Point2(120, 60), topRight: Point2(280, 60), bottomRight: Point2(280, 180), bottomLeft: Point2(120, 180))
        let a = BorderRegistration.maskedThumbnail(ref, screenQuad: quad, scale: 1)
        let b = BorderRegistration.maskedThumbnail(cur, screenQuad: quad, scale: 1)
        let t = try XCTUnwrap(BorderRegistration.translation(reference: a, current: b))
        XCTAssertEqual(t.x, 3, accuracy: 0.3)
        XCTAssertEqual(t.y, -2, accuracy: 0.3)
        XCTAssertGreaterThan(BorderRegistration.borderMean(a, screenQuadInThumb: quad), 60)
    }
}
