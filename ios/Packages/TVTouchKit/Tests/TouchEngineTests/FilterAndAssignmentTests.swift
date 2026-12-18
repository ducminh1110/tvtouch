import Foundation
import XCTest
import TVTouchProtocol
import TVTouchTestSupport
import CalibrationKit
@testable import TouchEngine

final class OneEuroTests: XCTestCase {
    struct Sample: Decodable { var t: Double; var x: Double }
    struct Params: Decodable { var minCutoff: Double; var beta: Double; var dCutoff: Double }
    struct File: Decodable { var params: Params; var input: [Sample]; var output: [Double] }

    func testMatchesSharedVector() throws {
        let f = try TestVectors.decode(File.self, from: "one_euro.json")
        XCTAssertEqual(f.input.count, f.output.count)
        var filter = OneEuroFilter(minCutoff: f.params.minCutoff, beta: f.params.beta, dCutoff: f.params.dCutoff)
        for (s, expected) in zip(f.input, f.output) {
            XCTAssertEqual(filter.filter(s.x, t: s.t), expected, accuracy: 1e-9, "t=\(s.t)")
        }
    }

    func testDefaultsComeFromConfig() {
        let c = TouchConfig()
        XCTAssertEqual(c.oneEuroMinCutoff, 1.0)
        XCTAssertEqual(c.oneEuroBeta, 0.007)
        XCTAssertEqual(c.oneEuroDCutoff, 1.0)
    }

    func testResetStartsFromValueWithoutSmoothing() {
        var f = OneEuroFilter2D(minCutoff: 1, beta: 0.007, dCutoff: 1)
        _ = f.filter(Point2(0, 0), t: 0)
        _ = f.filter(Point2(10, 0), t: 0.016)
        f.reset(to: Point2(50, 50), t: 0.032)
        XCTAssertEqual(f.velocity, .zero)
        let p = f.filter(Point2(50, 50), t: 0.048)
        XCTAssertEqual(p.x, 50, accuracy: 1e-12)
    }

    func testPredictorLooksAheadAndClamps() {
        let p = VelocityPredictor(enabled: true, lookaheadMs: 8)
        XCTAssertEqual(p.predict(position: Point2(100, 100), velocity: Point2(500, 0)).x, 104, accuracy: 1e-9)
        let q = VelocityPredictor(enabled: true, lookaheadMs: 40)   // clamped to 16 ms
        XCTAssertEqual(q.predict(position: .zero, velocity: Point2(1000, 0)).x, 16, accuracy: 1e-9)
        let off = VelocityPredictor(enabled: false, lookaheadMs: 8)
        XCTAssertEqual(off.predict(position: Point2(1, 2), velocity: Point2(500, 500)), Point2(1, 2))
    }

    func testMillimeterSpace() {
        let s = MillimeterSpace(diagonalInch: 55, aspect: 16.0 / 9.0)
        XCTAssertEqual(s.widthMm, 1217.59, accuracy: 0.01)
        XCTAssertEqual(s.heightMm, 684.89, accuracy: 0.01)
        let p = s.toNormalized(s.toMm(Point2(0.25, 0.75)))
        XCTAssertEqual(p.x, 0.25, accuracy: 1e-12)
        XCTAssertEqual(p.y, 0.75, accuracy: 1e-12)
        XCTAssertEqual(MillimeterSpace(diagonalInch: nil, aspect: 16.0 / 9.0), s, "55\" default")
    }
}

final class HungarianTests: XCTestCase {
    struct Case: Decodable { var cost: [[Double]]; var minCost: Double; var assignment: [Int] }
    struct File: Decodable { var cases: [Case] }

    func testSharedVectors() throws {
        let f = try TestVectors.decode(File.self, from: "hungarian.json")
        XCTAssertFalse(f.cases.isEmpty)
        for (i, c) in f.cases.enumerated() {
            let a = Hungarian.solve(c.cost)
            XCTAssertEqual(a.count, c.cost.count)
            XCTAssertEqual(Hungarian.totalCost(c.cost, a), c.minCost, accuracy: 1e-9, "case \(i)")
            let assigned = a.filter { $0 >= 0 }
            XCTAssertEqual(assigned.count, min(c.cost.count, c.cost[0].count), "case \(i)")
            XCTAssertEqual(Set(assigned).count, assigned.count, "columns unique, case \(i)")
        }
    }

    func testForbiddenCellsAreNotAssigned() {
        let inf = Double.infinity
        let a = Hungarian.solve([[1, inf], [inf, inf]])
        XCTAssertEqual(a, [0, -1])
    }

    func testRandomAgainstBruteForce() {
        var rng = SeededGenerator(seed: 7)
        for _ in 0..<60 {
            let rows = Int.random(in: 1...5, using: &rng), cols = Int.random(in: 1...5, using: &rng)
            let cost = (0..<rows).map { _ in (0..<cols).map { _ in Double(Int.random(in: 0...20, using: &rng)) } }
            XCTAssertEqual(Hungarian.totalCost(cost, Hungarian.solve(cost)), bruteForce(cost), accuracy: 1e-9)
        }
    }

    private func bruteForce(_ cost: [[Double]]) -> Double {
        let rows = cost.count, cols = cost[0].count
        let k = min(rows, cols)
        var best = Double.infinity
        func rec(_ r: Int, _ used: Set<Int>, _ acc: Double, _ assigned: Int) {
            if r == rows { if assigned == k { best = min(best, acc) }; return }
            if rows - r + assigned > k { rec(r + 1, used, acc, assigned) }
            for c in 0..<cols where !used.contains(c) { rec(r + 1, used.union([c]), acc + cost[r][c], assigned + 1) }
        }
        rec(0, [], 0, 0)
        return best
    }
}
