import Foundation

/// Bilinear interpolation on a rectilinear grid of 2-D vectors.
struct VectorGrid: Sendable, Hashable, Codable {
    var xs: [Double]
    var ys: [Double]
    /// Row-major (`ys.count` rows × `xs.count` columns).
    var values: [Point2]

    func interpolate(_ p: Point2) -> Point2 {
        let (i, fx) = Self.locate(p.x, in: xs)
        let (j, fy) = Self.locate(p.y, in: ys)
        let nx = xs.count
        let a = values[j * nx + i], b = values[j * nx + i + 1]
        let c = values[(j + 1) * nx + i], d = values[(j + 1) * nx + i + 1]
        return (a * (1 - fx) + b * fx) * (1 - fy) + (c * (1 - fx) + d * fx) * fy
    }

    /// Cell index and fraction, clamped to the grid (constant extrapolation outside).
    static func locate(_ v: Double, in axis: [Double]) -> (Int, Double) {
        let n = axis.count
        if v <= axis[0] { return (0, 0) }
        if v >= axis[n - 1] { return (n - 2, 1) }
        var i = 0
        while i < n - 2 && v > axis[i + 1] { i += 1 }
        let f = (v - axis[i]) / (axis[i + 1] - axis[i])
        return (i, f)
    }
}

/// 6×4 bilinear residual grid layered on top of the homography (spec §4.1 step 7) to absorb
/// systematic (lens-distortion) residuals. Nodes sit at the 24 calibration dots; values are
/// screen-normalized corrections `true − H⁻¹(observed)`.
public struct CorrectionGrid: Sendable, Hashable, Codable {
    var grid: VectorGrid

    public var columns: Int { grid.xs.count }
    public var rows: Int { grid.ys.count }

    /// - Parameters:
    ///   - xs, ys: node coordinates (normalized screen), increasing.
    ///   - residuals: row-major corrections; `nil` entries (dots not found) are filled from neighbours.
    public init?(xs: [Double], ys: [Double], residuals: [Point2?]) {
        guard xs.count >= 2, ys.count >= 2, residuals.count == xs.count * ys.count else { return nil }
        var vals = residuals
        let nx = xs.count, ny = ys.count
        for _ in 0..<(nx + ny) where vals.contains(where: { $0 == nil }) {
            var next = vals
            for j in 0..<ny {
                for i in 0..<nx where vals[j * nx + i] == nil {
                    var acc = Point2.zero, k = 0.0
                    for (di, dj) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                        let ii = i + di, jj = j + dj
                        if ii >= 0, ii < nx, jj >= 0, jj < ny, let v = vals[jj * nx + ii] { acc = acc + v; k += 1 }
                    }
                    if k > 0 { next[j * nx + i] = acc / k }
                }
            }
            vals = next
        }
        grid = VectorGrid(xs: xs, ys: ys, values: vals.map { $0 ?? .zero })
    }

    /// Correction to add at normalized screen point `p`.
    public func correction(at p: Point2) -> Point2 { grid.interpolate(p) }

    /// Applies the correction.
    public func apply(_ p: Point2) -> Point2 { p + grid.interpolate(p) }

    /// Decides whether residuals (camera px, row-major, `nil` = missing) are *systematic*, i.e.
    /// spatially smooth rather than noise, which is when a grid helps (spec §4.1 step 7).
    ///
    /// Criterion (DECISIONS-ios I8): RMS ≥ `minRmsPx` and each node is predicted by the mean of
    /// its 4-neighbours with residual RMS < `maxUnexplainedRatio` × RMS.
    public static func residualsAreSystematic(_ residuals: [Point2?], columns: Int, rows: Int,
                                              minRmsPx: Double = 0.35, maxUnexplainedRatio: Double = 0.7) -> Bool {
        let present = residuals.compactMap { $0 }
        guard present.count >= 8 else { return false }
        let rms = (present.reduce(0) { $0 + $1.dot($1) } / Double(present.count)).squareRoot()
        guard rms >= minRmsPx else { return false }
        var unexplained = 0.0, k = 0.0
        for j in 0..<rows {
            for i in 0..<columns {
                guard let r = residuals[j * columns + i] else { continue }
                var acc = Point2.zero, m = 0.0
                for (di, dj) in [(-1, 0), (1, 0), (0, -1), (0, 1)] {
                    let ii = i + di, jj = j + dj
                    if ii >= 0, ii < columns, jj >= 0, jj < rows, let v = residuals[jj * columns + ii] { acc = acc + v; m += 1 }
                }
                guard m > 0 else { continue }
                let d = r - acc / m
                unexplained += d.dot(d)
                k += 1
            }
        }
        guard k > 0 else { return false }
        return (unexplained / k).squareRoot() < maxUnexplainedRatio * rms
    }
}

/// 3×3 bilinear touch-offset table built from the five test crosses (spec §4.1 step 8).
/// Values are normalized-screen offsets `true − measured` added to the mapped fingertip.
public struct TouchOffsetTable: Sendable, Hashable, Codable {
    var grid: VectorGrid

    /// Node coordinates on each axis (the cross positions).
    public static let axis: [Double] = [0.1, 0.5, 0.9]

    /// Cross positions in the order the Host shows them: TL, TR, BR, BL, centre.
    public static let crossPoints: [Point2] = [Point2(0.1, 0.1), Point2(0.9, 0.1), Point2(0.9, 0.9),
                                               Point2(0.1, 0.9), Point2(0.5, 0.5)]

    public init(values: [Point2]) {
        precondition(values.count == 9)
        grid = VectorGrid(xs: Self.axis, ys: Self.axis, values: values)
    }

    /// The zero table.
    public static let zero = TouchOffsetTable(values: [Point2](repeating: .zero, count: 9))

    /// Builds the table from the five cross taps: `measured[i]` is where the fingertip mapped,
    /// `nil` if that tap was skipped. Edge midpoints average their two corners; the centre is
    /// measured (or the mean of the corners).
    public init(crossTargets targets: [Point2] = TouchOffsetTable.crossPoints, measured: [Point2?]) {
        precondition(targets.count == 5 && measured.count == 5)
        let off: [Point2?] = zip(targets, measured).map { t, m in m.map { t - $0 } }
        let known = off.compactMap { $0 }
        let mean = known.isEmpty ? Point2.zero : known.reduce(.zero, +) / Double(known.count)
        let tl = off[0] ?? mean, tr = off[1] ?? mean, br = off[2] ?? mean, bl = off[3] ?? mean
        let center = off[4] ?? (tl + tr + br + bl) / 4
        let values = [tl, (tl + tr) / 2, tr,
                      (tl + bl) / 2, center, (tr + br) / 2,
                      bl, (bl + br) / 2, br]
        self.init(values: values)
    }

    public func offset(at p: Point2) -> Point2 { grid.interpolate(p) }

    public func apply(_ p: Point2) -> Point2 { p + grid.interpolate(p) }
}
