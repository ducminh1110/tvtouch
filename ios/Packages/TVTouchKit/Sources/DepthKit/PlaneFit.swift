import Foundation
import CalibrationKit
import TouchEngine

/// A 3-D point in camera space (mm).
public struct Point3: Sendable, Hashable, Codable {
    public var x: Double, y: Double, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
}

/// Plane `n·p = d` with unit normal `n` (camera space, mm).
public struct Plane3: Sendable, Hashable, Codable {
    public var normal: Point3
    public var d: Double

    /// Unsigned distance (mm).
    public func distance(to p: Point3) -> Double { abs(normal.x * p.x + normal.y * p.y + normal.z * p.z - d) }

    /// Serialised as `[nx, ny, nz, d]` in `CalibrationProfile.lidarPlane`.
    public var array: [Double] { [normal.x, normal.y, normal.z, d] }
    public init(normal: Point3, d: Double) { self.normal = normal; self.d = d }
    public init?(array a: [Double]) {
        guard a.count == 4 else { return nil }
        self.init(normal: Point3(a[0], a[1], a[2]), d: a[3])
    }

    /// Total-least-squares fit (smallest eigenvector of the covariance). Needs ≥ 3 points.
    public static func fit(_ pts: [Point3]) -> Plane3? {
        guard pts.count >= 3 else { return nil }
        let n = Double(pts.count)
        let c = Point3(pts.reduce(0) { $0 + $1.x } / n, pts.reduce(0) { $0 + $1.y } / n, pts.reduce(0) { $0 + $1.z } / n)
        var m = [Double](repeating: 0, count: 9)
        for p in pts {
            let v = [p.x - c.x, p.y - c.y, p.z - c.z]
            for i in 0..<3 { for j in 0..<3 { m[i * 3 + j] += v[i] * v[j] } }
        }
        let (vals, vecs) = LinearAlgebra.symmetricEigen(m, n: 3)
        let k = vals.indices.min { vals[$0] < vals[$1] }!
        var nrm = Point3(vecs[0 * 3 + k], vecs[1 * 3 + k], vecs[2 * 3 + k])
        let len = (nrm.x * nrm.x + nrm.y * nrm.y + nrm.z * nrm.z).squareRoot()
        guard len > 1e-12 else { return nil }
        nrm = Point3(nrm.x / len, nrm.y / len, nrm.z / len)
        return Plane3(normal: nrm, d: nrm.x * c.x + nrm.y * c.y + nrm.z * c.z)
    }
}

/// Pinhole intrinsics of the depth map (scaled from `AVCameraCalibrationData.intrinsicMatrix`).
public struct DepthIntrinsics: Sendable, Hashable, Codable {
    public var fx: Double, fy: Double, cx: Double, cy: Double
    public init(fx: Double, fy: Double, cx: Double, cy: Double) { self.fx = fx; self.fy = fy; self.cx = cx; self.cy = cy }

    /// Back-projects depth-map pixel `(u, v)` with depth `z` (mm).
    public func unproject(u: Double, v: Double, depthMm z: Double) -> Point3 {
        Point3((u - cx) / fx * z, (v - cy) / fy * z, z)
    }
}

/// A depth snapshot (mm, row-major, NaN/0 = invalid) plus the video→depth scale; samples the
/// distance from a fingertip to the calibrated screen plane (detector D).
public struct DepthMapSampler: DepthSampler {
    public var width: Int
    public var height: Int
    public var depthMm: [Float]
    public var intrinsics: DepthIntrinsics
    /// Video px → depth px scale (depth width / video width).
    public var scale: Double
    public var plane: Plane3

    public init(width: Int, height: Int, depthMm: [Float], intrinsics: DepthIntrinsics, scale: Double, plane: Plane3) {
        self.width = width; self.height = height; self.depthMm = depthMm
        self.intrinsics = intrinsics; self.scale = scale; self.plane = plane
    }

    /// Median of valid depths in a 3×3 window.
    public func depth(atDepthPx u: Int, _ v: Int) -> Double? {
        var vals: [Float] = []
        for y in max(0, v - 1)...min(height - 1, v + 1) {
            for x in max(0, u - 1)...min(width - 1, u + 1) {
                let d = depthMm[y * width + x]
                if d.isFinite, d > 0 { vals.append(d) }
            }
        }
        guard !vals.isEmpty else { return nil }
        vals.sort()
        return Double(vals[vals.count / 2])
    }

    public func distanceToScreenMm(atCamera p: Point2) -> Double? {
        let u = p.x * scale, v = p.y * scale
        let ui = Int(u.rounded()), vi = Int(v.rounded())
        guard ui >= 0, vi >= 0, ui < width, vi < height, let z = depth(atDepthPx: ui, vi) else { return nil }
        return plane.distance(to: intrinsics.unproject(u: u, v: v, depthMm: z))
    }
}

/// Drift hint from LiDAR: mean plane-distance change of screen samples since calibration.
public enum DepthDrift {
    public static func meanOffsetMm(plane: Plane3, samples: [Point3]) -> Double? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0) { $0 + plane.distance(to: $1) } / Double(samples.count)
    }
}
