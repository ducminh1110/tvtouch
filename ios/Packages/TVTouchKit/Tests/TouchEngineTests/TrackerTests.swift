import Foundation
import XCTest
import TVTouchProtocol
import CalibrationKit
import ReplayCore
@testable import TouchEngine

final class TrackerTests: XCTestCase {
    let dt = 1.0 / 60

    private func obs(_ p: Point2, gap: Double?, hand: Int = 0, finger: FingerKind = .index) -> TrackObservation {
        TrackObservation(handId: hand, finger: finger, positionMm: p, confidence: 0.9,
                         reflection: gap.map { .found(gapPx: $0, ncc: 0.9) } ?? .notFound)
    }

    func testDownMoveUpSequenceWithSlopAndUpRepeats() {
        var tr = TouchTracker()
        var t = 0.0
        var out = tr.update([obs(Point2(100, 100), gap: 20)], t: t)
        XCTAssertEqual(out.map(\.state), [.hover])
        XCTAssertEqual(out[0].id, 0)
        t += dt
        out = tr.update([obs(Point2(100, 100), gap: 2)], t: t)
        XCTAssertEqual(out.map(\.state), [.hover], "needs 2 confirming frames")
        t += dt
        out = tr.update([obs(Point2(100.5, 100), gap: 2)], t: t)
        XCTAssertEqual(out.map(\.state), [.down])
        XCTAssertEqual(out[0].positionMm, Point2(100.5, 100), "down frame is not filtered")
        // Small motion < 4 mm: move at the down position.
        t += dt
        out = tr.update([obs(Point2(102.5, 100), gap: 2)], t: t)
        XCTAssertEqual(out.map(\.state), [.move])
        XCTAssertEqual(out[0].positionMm, Point2(100.5, 100))
        // Large drag: position follows.
        var lastX = 100.5
        for i in 1...20 {
            t += dt
            out = tr.update([obs(Point2(102.5 + Double(i) * 6, 100), gap: 3)], t: t)
            XCTAssertEqual(out.map(\.state), [.move])
            lastX = out[0].positionMm.x
        }
        XCTAssertGreaterThan(lastX, 180)
        // Lift: two frames above the release gap, then 3 ups, then hover again.
        t += dt
        out = tr.update([obs(Point2(222.5, 100), gap: 12)], t: t)
        XCTAssertEqual(out.map(\.state), [.move])
        t += dt
        out = tr.update([obs(Point2(222.5, 100), gap: 12)], t: t)
        XCTAssertEqual(out.map(\.state), [.up])
        let upPos = out[0].positionMm
        for _ in 0..<2 {
            t += dt
            out = tr.update([obs(Point2(222.5, 100), gap: 12)], t: t)
            XCTAssertEqual(out.map(\.state), [.up])
            XCTAssertEqual(out[0].positionMm, upPos)
        }
        t += dt
        out = tr.update([obs(Point2(222.5, 100), gap: 12)], t: t)
        XCTAssertEqual(out.map(\.state), [.hover])
        XCTAssertEqual(out[0].id, 0, "id kept while the finger is tracked")
    }

    func testLostTrackExtrapolatesThenReleases() {
        var tr = TouchTracker()
        var t = 0.0
        for i in 0..<10 {
            _ = tr.update([obs(Point2(100 + Double(i) * 8, 100), gap: 1)], t: t)
            t += dt
        }
        var out = tr.update([], t: t)
        XCTAssertEqual(out.map(\.state), [.move], "extrapolating")
        let x0 = out[0].positionMm.x
        t += dt
        out = tr.update([], t: t)
        XCTAssertGreaterThan(out[0].positionMm.x, x0, "keeps moving with velocity")
        var ups = 0
        var lastState: TouchPointState?
        for _ in 0..<12 {
            t += dt
            out = tr.update([], t: t)
            if let s = out.first?.state { lastState = s; if s == .up { ups += 1 } }
        }
        XCTAssertEqual(ups, 3)
        XCTAssertEqual(lastState, .up)
        XCTAssertEqual(tr.trackCount, 0)
        XCTAssertTrue(out.isEmpty)
    }

    func testReacquiredWithinWindowKeepsId() {
        var tr = TouchTracker()
        var t = 0.0
        for _ in 0..<4 { _ = tr.update([obs(Point2(100, 100), gap: 1)], t: t); t += dt }
        _ = tr.update([], t: t); t += dt
        _ = tr.update([], t: t); t += dt
        let out = tr.update([obs(Point2(101, 100), gap: 1)], t: t)
        XCTAssertEqual(out.map(\.state), [.move])
        XCTAssertEqual(out[0].id, 0)
    }

    func testIdsAreStableAndReusedLowestFirst() {
        var tr = TouchTracker()
        var t = 0.0
        let a = Point2(100, 100), b = Point2(400, 100), c = Point2(700, 100)
        var out: [TrackedPoint] = []
        for _ in 0..<3 {
            out = tr.update([obs(a, gap: 1, finger: .index), obs(b, gap: 1, finger: .middle), obs(c, gap: 1, finger: .ring)], t: t)
            t += dt
        }
        let idOf = { (x: Double) in out.first { abs($0.positionMm.x - x) < 5 }?.id }
        XCTAssertEqual(Set(out.map(\.id)), [0, 1, 2])
        let idB = idOf(400)
        // Swap observation order: ids follow positions, not order.
        out = tr.update([obs(c, gap: 1, finger: .ring), obs(a, gap: 1, finger: .index), obs(b, gap: 1, finger: .middle)], t: t)
        t += dt
        XCTAssertEqual(idOf(400), idB)
        // Lift the finger with id 0 quickly (lost) → after its ups id 0 is free and reused.
        let idA = try! XCTUnwrap(idOf(100))
        for _ in 0..<14 {
            out = tr.update([obs(b, gap: 1, finger: .middle), obs(c, gap: 1, finger: .ring)], t: t)
            t += dt
        }
        XCTAssertFalse(out.contains { $0.id == idA })
        for _ in 0..<3 {
            out = tr.update([obs(b, gap: 1, finger: .middle), obs(c, gap: 1, finger: .ring), obs(Point2(1000, 500), gap: 1, finger: .thumb)], t: t)
            t += dt
        }
        XCTAssertEqual(out.first { abs($0.positionMm.x - 1000) < 5 }?.id, idA)
    }

    func testGateRejectsTeleport() {
        var tr = TouchTracker()
        var t = 0.0
        for _ in 0..<3 { _ = tr.update([obs(Point2(100, 100), gap: 1)], t: t); t += dt }
        // 300 mm in one frame > 80 mm gate: the old track is lost, a new one starts.
        let out = tr.update([obs(Point2(400, 100), gap: 1)], t: t)
        XCTAssertEqual(tr.trackCount, 2)
        XCTAssertEqual(out.first { $0.id == 0 }?.state, .move, "old track extrapolating")
    }

    func testPalmRejection() {
        var tr = TouchTracker()
        let palm = (0..<5).map { i in obs(Point2(100 + Double(i) * 20, 300), gap: 2, hand: 1, finger: FingerKind.allCases[i]) }
        let other = obs(Point2(800, 300), gap: 2, hand: 0)
        var out: [TrackedPoint] = []
        for i in 0..<4 { out = tr.update(palm + [other], t: Double(i) * dt) }
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].positionMm.x, 800, accuracy: 1)
        // Three tips near the screen are allowed (e.g. three-finger gesture).
        var tr2 = TouchTracker()
        for i in 0..<4 { out = tr2.update(Array(palm.prefix(3)), t: Double(i) * dt) }
        XCTAssertEqual(out.filter { $0.state == .down || $0.state == .move }.count, 3)
    }

    func testOnlyIndexHovers() {
        var tr = TouchTracker()
        let out = tr.update([obs(Point2(100, 100), gap: 30, finger: .index), obs(Point2(130, 100), gap: 30, finger: .middle)], t: 0)
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].finger, .index)
    }

    func testDwellModeClicks() {
        var tr = TouchTracker(mode: .dwell)
        var states: [TouchPointState] = []
        for i in 0..<60 {
            let out = tr.update([obs(Point2(200, 200), gap: nil), obs(Point2(260, 200), gap: nil, finger: .thumb)], t: Double(i) * dt)
            XCTAssertLessThanOrEqual(out.count, 1, "dwell tracks the pointer finger only")
            states.append(contentsOf: out.map(\.state))
        }
        XCTAssertEqual(states.filter { $0 == .down }.count, 1)
        XCTAssertEqual(states.filter { $0 == .up }.count, 3)
        XCTAssertEqual(states.first, .hover)
    }

    func testSetModeReleasesTouches() {
        var tr = TouchTracker()
        for i in 0..<3 { _ = tr.update([obs(Point2(100, 100), gap: 1)], t: Double(i) * dt) }
        tr.setMode(.dwell)
        let out = tr.update([obs(Point2(100, 100), gap: 1)], t: 3 * dt)
        XCTAssertEqual(out.map(\.state), [.up])
    }
}
