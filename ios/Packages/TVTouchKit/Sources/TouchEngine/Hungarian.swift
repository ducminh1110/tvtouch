/// Minimum-cost assignment for rectangular cost matrices (Kuhn–Munkres with potentials,
/// O(n²·m)). Used to match fingertips between frames (spec §4.5).
public enum Hungarian {
    /// - Parameter cost: `rows × cols` costs; `.infinity` marks a forbidden pair.
    /// - Returns: `assignment[i]` = column assigned to row `i`, or `-1`. Exactly
    ///   `min(rows, cols)` pairs are assigned when all costs are finite; pairs that could only
    ///   be made through a forbidden cell are returned as `-1`.
    public static func solve(_ cost: [[Double]]) -> [Int] {
        let rows = cost.count
        guard rows > 0, let cols = cost.first?.count, cols > 0 else { return [Int](repeating: -1, count: rows) }
        // Replace forbidden cells by a large finite value, remembered to undo the assignment.
        var maxFinite = 0.0
        for r in cost { for v in r where v.isFinite { maxFinite = max(maxFinite, abs(v)) } }
        let big = (maxFinite + 1) * Double(max(rows, cols) + 1) * 4
        let transpose = rows > cols
        let n = transpose ? cols : rows   // n ≤ m
        let m = transpose ? rows : cols
        @inline(__always) func a(_ i: Int, _ j: Int) -> Double {
            let v = transpose ? cost[j][i] : cost[i][j]
            return v.isFinite ? v : big
        }
        // e-maxx formulation, 1-based with a virtual column 0.
        var u = [Double](repeating: 0, count: n + 1)
        var v = [Double](repeating: 0, count: m + 1)
        var p = [Int](repeating: 0, count: m + 1)
        var way = [Int](repeating: 0, count: m + 1)
        var minv = [Double](repeating: 0, count: m + 1)
        var used = [Bool](repeating: false, count: m + 1)
        for i in 1...n {
            p[0] = i
            var j0 = 0
            for j in 0...m { minv[j] = .infinity; used[j] = false }
            repeat {
                used[j0] = true
                let i0 = p[j0]
                var delta = Double.infinity
                var j1 = 0
                for j in 1...m where !used[j] {
                    let cur = a(i0 - 1, j - 1) - u[i0] - v[j]
                    if cur < minv[j] { minv[j] = cur; way[j] = j0 }
                    if minv[j] < delta { delta = minv[j]; j1 = j }
                }
                for j in 0...m {
                    if used[j] { u[p[j]] += delta; v[j] -= delta } else { minv[j] -= delta }
                }
                j0 = j1
            } while p[j0] != 0
            repeat {
                let j1 = way[j0]
                p[j0] = p[j1]
                j0 = j1
            } while j0 != 0
        }
        var result = [Int](repeating: -1, count: rows)
        for j in 1...m where p[j] != 0 {
            let i = p[j] - 1, c = j - 1
            let (r, col) = transpose ? (c, i) : (i, c)
            if cost[r][col].isFinite { result[r] = col }
        }
        return result
    }

    /// Total cost of an assignment (ignoring unassigned rows).
    public static func totalCost(_ cost: [[Double]], _ assignment: [Int]) -> Double {
        assignment.enumerated().reduce(0) { $1.element >= 0 ? $0 + cost[$1.offset][$1.element] : $0 }
    }
}
