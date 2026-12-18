import Foundation

/// A planar homography `dst ~ H · src` (row-major, normalized so `h33 = 1`).
public struct Homography: Sendable, Hashable, Codable {
    public var matrix: Matrix3

    public init(_ matrix: Matrix3) { self.matrix = matrix.normalized }

    public init(_ m: [Double]) { self.init(Matrix3(m)) }

    public static let identity = Homography(Matrix3.identity)

    /// Applies H to a point; `nil` if the point maps to infinity.
    @inline(__always)
    public func apply(_ p: Point2) -> Point2? {
        let m = matrix.m
        let w = m[6] * p.x + m[7] * p.y + m[8]
        guard abs(w) > 1e-12 else { return nil }
        return Point2((m[0] * p.x + m[1] * p.y + m[2]) / w, (m[3] * p.x + m[4] * p.y + m[5]) / w)
    }

    /// The inverse mapping.
    public var inverse: Homography? { matrix.inverse.map(Homography.init) }

    /// `self ∘ other` (apply `other` first).
    public func composed(after other: Homography) -> Homography { Homography(matrix * other.matrix) }

    /// Direct Linear Transform with Hartley normalization (spec §4.1 step 3).
    /// Needs ≥ 4 correspondences in general position; returns `nil` when degenerate.
    public static func dlt(from src: [Point2], to dst: [Point2]) -> Homography? {
        let n = src.count
        guard n >= 4, dst.count == n else { return nil }
        guard let (ts, sp) = hartley(src), let (td, dp) = hartley(dst) else { return nil }
        // Accumulate AᵀA (9×9) directly: avoids allocating the 2N×9 matrix.
        var ata = [Double](repeating: 0, count: 81)
        var r1 = [Double](repeating: 0, count: 9), r2 = [Double](repeating: 0, count: 9)
        for i in 0..<n {
            let x = sp[i].x, y = sp[i].y, u = dp[i].x, v = dp[i].y
            r1[0] = -x; r1[1] = -y; r1[2] = -1; r1[3] = 0; r1[4] = 0; r1[5] = 0; r1[6] = u * x; r1[7] = u * y; r1[8] = u
            r2[0] = 0; r2[1] = 0; r2[2] = 0; r2[3] = -x; r2[4] = -y; r2[5] = -1; r2[6] = v * x; r2[7] = v * y; r2[8] = v
            for a in 0..<9 {
                let r1a = r1[a], r2a = r2[a]
                for b in a..<9 { ata[a * 9 + b] += r1a * r1[b] + r2a * r2[b] }
            }
        }
        for a in 0..<9 { for b in 0..<a { ata[a * 9 + b] = ata[b * 9 + a] } }
        let (vals, vecs) = LinearAlgebra.symmetricEigen(ata, n: 9)
        var k = 0
        for i in 1..<9 where vals[i] < vals[k] { k = i }
        let h = (0..<9).map { vecs[$0 * 9 + k] }
        let hn = Matrix3(h)
        // Denormalize: H = Td⁻¹ · Hn · Ts
        guard let tdInv = td.inverse else { return nil }
        let H = tdInv * hn * ts
        guard abs(H.m[8]) > 1e-15, H.m.allSatisfy(\.isFinite) else { return nil }
        return Homography(H)
    }

    /// Hartley normalization: translate to the centroid, scale to mean distance √2.
    static func hartley(_ pts: [Point2]) -> (Matrix3, [Point2])? {
        let n = Double(pts.count)
        var cx = 0.0, cy = 0.0
        for p in pts { cx += p.x; cy += p.y }
        cx /= n; cy /= n
        var md = 0.0
        for p in pts { md += ((p.x - cx) * (p.x - cx) + (p.y - cy) * (p.y - cy)).squareRoot() }
        md /= n
        guard md > 1e-12 else { return nil }
        let s = 2.0.squareRoot() / md
        let T = Matrix3([s, 0, -s * cx, 0, s, -s * cy, 0, 0, 1])
        return (T, pts.map { Point2(($0.x - cx) * s, ($0.y - cy) * s) })
    }

    /// Reprojection residuals `|H(src_i) − dst_i|`.
    public func residuals(from src: [Point2], to dst: [Point2]) -> [Double] {
        zip(src, dst).map { s, d in apply(s).map { $0.distance(to: d) } ?? .infinity }
    }

    /// Relative Frobenius difference to another homography (both normalized `h33 = 1`).
    public func relativeError(to other: Homography) -> Double {
        var num = 0.0, den = 0.0
        for i in 0..<9 {
            let d = matrix.m[i] - other.matrix.m[i]
            num += d * d
            den += other.matrix.m[i] * other.matrix.m[i]
        }
        return (num / max(den, 1e-300)).squareRoot()
    }

    /// Local scale (camera px per unit of source) around a point: mean of |∂H/∂x| and |∂H/∂y|.
    public func localScale(at p: Point2, step: Double = 1) -> Double? {
        guard let a = apply(p), let bx = apply(Point2(p.x + step, p.y)), let by = apply(Point2(p.x, p.y + step)) else { return nil }
        return (a.distance(to: bx) + a.distance(to: by)) / (2 * step)
    }
}

/// Deterministic, seedable PRNG (SplitMix64) so RANSAC is reproducible in tests.
public struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// RANSAC homography estimation (spec §4.1 step 5, threshold 3 px).
public enum HomographyRANSAC {
    public struct Result: Sendable {
        public var homography: Homography
        public var inliers: [Int]
    }

    /// - Parameters:
    ///   - threshold: inlier distance in destination units (camera px).
    ///   - iterations: maximum number of 4-point hypotheses (adaptive early exit).
    public static func estimate<G: RandomNumberGenerator>(
        from src: [Point2], to dst: [Point2], threshold: Double = 3,
        iterations: Int = 500, confidence: Double = 0.999, using rng: inout G
    ) -> Result? {
        let n = src.count
        guard n >= 4, dst.count == n else { return nil }
        var bestInliers: [Int] = []
        var bestErr = Double.infinity
        var maxIter = iterations
        var it = 0
        var sample = [Int](repeating: 0, count: 4)
        while it < maxIter {
            it += 1
            // Draw 4 distinct indices.
            var k = 0
            while k < 4 {
                let c = Int(rng.next() % UInt64(n))
                if !sample[0..<k].contains(c) { sample[k] = c; k += 1 }
            }
            guard let h = Homography.dlt(from: sample.map { src[$0] }, to: sample.map { dst[$0] }) else { continue }
            var inl: [Int] = []
            var err = 0.0
            for i in 0..<n {
                guard let p = h.apply(src[i]) else { continue }
                let d = p.distance(to: dst[i])
                if d <= threshold { inl.append(i); err += d }
            }
            if inl.count > bestInliers.count || (inl.count == bestInliers.count && err < bestErr) {
                bestInliers = inl
                bestErr = err
                let w = Double(inl.count) / Double(n)
                let p4 = pow(w, 4)
                if p4 >= 1 { break }
                if p4 > 0 {
                    let needed = Int(ceil(log(1 - confidence) / log(1 - p4)))
                    maxIter = min(iterations, max(needed, 10))
                }
            }
        }
        guard bestInliers.count >= 4,
              let refit = Homography.dlt(from: bestInliers.map { src[$0] }, to: bestInliers.map { dst[$0] }) else { return nil }
        // Re-evaluate inliers with the refit model.
        let finalInliers = (0..<n).filter { i in refit.apply(src[i]).map { $0.distance(to: dst[i]) <= threshold } ?? false }
        if finalInliers.count >= bestInliers.count,
           let refit2 = Homography.dlt(from: finalInliers.map { src[$0] }, to: finalInliers.map { dst[$0] }) {
            return Result(homography: refit2, inliers: finalInliers)
        }
        return Result(homography: refit, inliers: bestInliers)
    }
}

/// Levenberg–Marquardt refinement of the 8 free homography parameters minimizing the sum of
/// squared reprojection errors in the destination image (spec §4.1 step 5).
public enum LevenbergMarquardt {
    public static func refine(_ h0: Homography, from src: [Point2], to dst: [Point2],
                              maxIterations: Int = 50, tolerance: Double = 1e-12) -> Homography {
        let n = src.count
        guard n >= 4 else { return h0 }
        var p = Array(h0.matrix.m[0..<8])
        func cost(_ q: [Double]) -> Double {
            var c = 0.0
            for i in 0..<n {
                let s = src[i]
                let w = q[6] * s.x + q[7] * s.y + 1
                let u = (q[0] * s.x + q[1] * s.y + q[2]) / w - dst[i].x
                let v = (q[3] * s.x + q[4] * s.y + q[5]) / w - dst[i].y
                c += u * u + v * v
            }
            return c
        }
        var lambda = 1e-3
        var current = cost(p)
        var jtj = [Double](repeating: 0, count: 64)
        var jtr = [Double](repeating: 0, count: 8)
        var ju = [Double](repeating: 0, count: 8), jv = [Double](repeating: 0, count: 8)
        for _ in 0..<maxIterations {
            for i in 0..<64 { jtj[i] = 0 }
            for i in 0..<8 { jtr[i] = 0 }
            for i in 0..<n {
                let s = src[i]
                let w = p[6] * s.x + p[7] * s.y + 1
                let nu = p[0] * s.x + p[1] * s.y + p[2]
                let nv = p[3] * s.x + p[4] * s.y + p[5]
                let u = nu / w, v = nv / w
                let ru = u - dst[i].x, rv = v - dst[i].y
                ju[0] = s.x / w; ju[1] = s.y / w; ju[2] = 1 / w; ju[3] = 0; ju[4] = 0; ju[5] = 0
                ju[6] = -u * s.x / w; ju[7] = -u * s.y / w
                jv[0] = 0; jv[1] = 0; jv[2] = 0; jv[3] = s.x / w; jv[4] = s.y / w; jv[5] = 1 / w
                jv[6] = -v * s.x / w; jv[7] = -v * s.y / w
                for a in 0..<8 {
                    jtr[a] += ju[a] * ru + jv[a] * rv
                    for b in a..<8 { jtj[a * 8 + b] += ju[a] * ju[b] + jv[a] * jv[b] }
                }
            }
            for a in 0..<8 { for b in 0..<a { jtj[a * 8 + b] = jtj[b * 8 + a] } }
            var improved = false
            for _ in 0..<10 {
                var A = jtj
                for d in 0..<8 { A[d * 8 + d] *= 1 + lambda }
                guard let delta = LinearAlgebra.solve(A, jtr.map { -$0 }, n: 8) else { lambda *= 10; continue }
                let q = zip(p, delta).map { $0 + $1 }
                let c = cost(q)
                if c < current {
                    let rel = (current - c) / max(current, 1e-300)
                    p = q
                    current = c
                    lambda = max(lambda / 10, 1e-12)
                    improved = true
                    if rel < tolerance { return Homography(p + [1]) }
                    break
                } else {
                    lambda *= 10
                }
            }
            if !improved { break }
        }
        return Homography(p + [1])
    }
}

/// Reprojection error statistics.
public struct ReprojectionStats: Sendable, Equatable, Codable {
    public var rms: Double
    public var mean: Double
    public var max: Double
    public var count: Int

    public init(residuals: [Double]) {
        count = residuals.count
        guard !residuals.isEmpty else {
            rms = .infinity; mean = .infinity; max = .infinity
            return
        }
        rms = (residuals.reduce(0) { $0 + $1 * $1 } / Double(residuals.count)).squareRoot()
        mean = residuals.reduce(0, +) / Double(residuals.count)
        max = residuals.max()!
    }

    public init(homography: Homography, src: [Point2], dst: [Point2]) {
        self.init(residuals: homography.residuals(from: src, to: dst))
    }
}
