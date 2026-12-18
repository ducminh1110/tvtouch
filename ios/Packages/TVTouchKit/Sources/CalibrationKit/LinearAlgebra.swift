import Foundation

/// A 3×3 matrix stored row-major.
public struct Matrix3: Sendable, Hashable, Codable {
    public var m: [Double]

    public init(_ m: [Double]) {
        precondition(m.count == 9)
        self.m = m
    }

    public static let identity = Matrix3([1, 0, 0, 0, 1, 0, 0, 0, 1])

    @inline(__always) public subscript(r: Int, c: Int) -> Double {
        get { m[r * 3 + c] }
        set { m[r * 3 + c] = newValue }
    }

    public static func * (a: Matrix3, b: Matrix3) -> Matrix3 {
        var out = [Double](repeating: 0, count: 9)
        for r in 0..<3 {
            for c in 0..<3 {
                out[r * 3 + c] = a[r, 0] * b[0, c] + a[r, 1] * b[1, c] + a[r, 2] * b[2, c]
            }
        }
        return Matrix3(out)
    }

    public var determinant: Double {
        m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6])
    }

    /// Inverse via the adjugate; `nil` when singular.
    public var inverse: Matrix3? {
        let d = determinant
        guard abs(d) > 1e-300, d.isFinite else { return nil }
        let a = m
        let inv: [Double] = [
            (a[4] * a[8] - a[5] * a[7]), -(a[1] * a[8] - a[2] * a[7]), (a[1] * a[5] - a[2] * a[4]),
            -(a[3] * a[8] - a[5] * a[6]), (a[0] * a[8] - a[2] * a[6]), -(a[0] * a[5] - a[2] * a[3]),
            (a[3] * a[7] - a[4] * a[6]), -(a[0] * a[7] - a[1] * a[6]), (a[0] * a[4] - a[1] * a[3]),
        ]
        return Matrix3(inv.map { $0 / d })
    }

    /// Scales so that `m[8] == 1` (if possible).
    public var normalized: Matrix3 {
        guard abs(m[8]) > 1e-300 else { return self }
        return Matrix3(m.map { $0 / m[8] })
    }
}

/// Small dense linear-algebra helpers (no Accelerate so the code runs on Linux CI).
public enum LinearAlgebra {
    /// Eigen-decomposition of a symmetric n×n matrix (row-major) by cyclic Jacobi rotations.
    /// Returns eigenvalues and eigenvectors (column `k` of `vectors` belongs to `values[k]`).
    public static func symmetricEigen(_ a: [Double], n: Int, maxSweeps: Int = 100) -> (values: [Double], vectors: [Double]) {
        var A = a
        var V = [Double](repeating: 0, count: n * n)
        for i in 0..<n { V[i * n + i] = 1 }
        for _ in 0..<maxSweeps {
            var off = 0.0
            for p in 0..<n { for q in (p + 1)..<n { off += A[p * n + q] * A[p * n + q] } }
            if off < 1e-30 { break }
            for p in 0..<(n - 1) {
                for q in (p + 1)..<n {
                    let apq = A[p * n + q]
                    if abs(apq) < 1e-300 { continue }
                    let app = A[p * n + p], aqq = A[q * n + q]
                    let theta = (aqq - app) / (2 * apq)
                    let t = (theta >= 0 ? 1 : -1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot()
                    let s = t * c
                    for k in 0..<n {
                        let akp = A[k * n + p], akq = A[k * n + q]
                        A[k * n + p] = c * akp - s * akq
                        A[k * n + q] = s * akp + c * akq
                    }
                    for k in 0..<n {
                        let apk = A[p * n + k], aqk = A[q * n + k]
                        A[p * n + k] = c * apk - s * aqk
                        A[q * n + k] = s * apk + c * aqk
                    }
                    for k in 0..<n {
                        let vkp = V[k * n + p], vkq = V[k * n + q]
                        V[k * n + p] = c * vkp - s * vkq
                        V[k * n + q] = s * vkp + c * vkq
                    }
                }
            }
        }
        return ((0..<n).map { A[$0 * n + $0] }, V)
    }

    /// Solves `A x = b` (n×n, row-major) by Gaussian elimination with partial pivoting.
    public static func solve(_ a: [Double], _ b: [Double], n: Int) -> [Double]? {
        var A = a, B = b
        for col in 0..<n {
            var piv = col
            var best = abs(A[col * n + col])
            for r in (col + 1)..<n where abs(A[r * n + col]) > best {
                best = abs(A[r * n + col])
                piv = r
            }
            guard best > 1e-300 else { return nil }
            if piv != col {
                for k in 0..<n { A.swapAt(col * n + k, piv * n + k) }
                B.swapAt(col, piv)
            }
            let d = A[col * n + col]
            for r in (col + 1)..<n {
                let f = A[r * n + col] / d
                if f == 0 { continue }
                for k in col..<n { A[r * n + k] -= f * A[col * n + k] }
                B[r] -= f * B[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = B[r]
            for k in (r + 1)..<n { s -= A[r * n + k] * x[k] }
            x[r] = s / A[r * n + r]
        }
        return x.allSatisfy(\.isFinite) ? x : nil
    }
}
