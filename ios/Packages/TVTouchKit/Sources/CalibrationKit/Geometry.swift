import Foundation

/// A 2-D point (pixels or normalized units depending on context).
public struct Point2: Sendable, Hashable, Codable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    @inline(__always) public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }

    @inline(__always) public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = Point2(0, 0)

    @inline(__always) public static func + (a: Point2, b: Point2) -> Point2 { Point2(a.x + b.x, a.y + b.y) }
    @inline(__always) public static func - (a: Point2, b: Point2) -> Point2 { Point2(a.x - b.x, a.y - b.y) }
    @inline(__always) public static func * (a: Point2, s: Double) -> Point2 { Point2(a.x * s, a.y * s) }
    @inline(__always) public static func / (a: Point2, s: Double) -> Point2 { Point2(a.x / s, a.y / s) }

    @inline(__always) public var length: Double { (x * x + y * y).squareRoot() }
    @inline(__always) public func distance(to o: Point2) -> Double { (self - o).length }
    @inline(__always) public func dot(_ o: Point2) -> Double { x * o.x + y * o.y }
    @inline(__always) public func cross(_ o: Point2) -> Double { x * o.y - y * o.x }

    public var description: String { String(format: "(%.3f, %.3f)", x, y) }
}

/// An axis-aligned rectangle.
public struct Rect2: Sendable, Hashable, Codable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }

    public func intersection(_ o: Rect2) -> Rect2? {
        let r = Rect2(minX: max(minX, o.minX), minY: max(minY, o.minY), maxX: min(maxX, o.maxX), maxY: min(maxY, o.maxY))
        return r.width > 0 && r.height > 0 ? r : nil
    }

    public func contains(_ p: Point2) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }
}

/// A convex quadrilateral (e.g. the TV screen seen by the camera), corners in screen order
/// top-left, top-right, bottom-right, bottom-left.
public struct Quad: Sendable, Hashable, Codable {
    public var topLeft: Point2
    public var topRight: Point2
    public var bottomRight: Point2
    public var bottomLeft: Point2

    public init(topLeft: Point2, topRight: Point2, bottomRight: Point2, bottomLeft: Point2) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    public init(_ pts: [Point2]) {
        precondition(pts.count == 4)
        self.init(topLeft: pts[0], topRight: pts[1], bottomRight: pts[2], bottomLeft: pts[3])
    }

    public var corners: [Point2] { [topLeft, topRight, bottomRight, bottomLeft] }

    /// Signed shoelace area (positive for clockwise order in y-down image coordinates).
    public var signedArea: Double {
        let c = corners
        var a = 0.0
        for i in 0..<4 { a += c[i].cross(c[(i + 1) % 4]) }
        return a / 2
    }

    public var area: Double { abs(signedArea) }

    /// Area centroid of the polygon (falls back to the vertex mean for degenerate quads).
    public var centroid: Point2 {
        let c = corners
        let a = signedArea
        guard abs(a) > 1e-12 else { return c.reduce(.zero, +) / 4 }
        var cx = 0.0, cy = 0.0
        for i in 0..<4 {
            let p = c[i], q = c[(i + 1) % 4]
            let k = p.cross(q)
            cx += (p.x + q.x) * k
            cy += (p.y + q.y) * k
        }
        return Point2(cx / (6 * a), cy / (6 * a))
    }

    /// Scales the quad about its centroid by `1 + fraction` (spec §3: ROI = quad expanded 8%).
    public func expanded(by fraction: Double) -> Quad {
        let c = centroid
        let s = 1 + fraction
        return Quad(corners.map { c + ($0 - c) * s })
    }

    /// `true` when `p` is inside (or on the border of) the convex quad.
    public func contains(_ p: Point2) -> Bool {
        let c = corners
        var sign = 0.0
        for i in 0..<4 {
            let e = c[(i + 1) % 4] - c[i]
            let v = p - c[i]
            let cr = e.cross(v)
            if abs(cr) < 1e-12 { continue }
            if sign == 0 { sign = cr } else if (cr > 0) != (sign > 0) { return false }
        }
        return true
    }

    public var boundingBox: Rect2 {
        let c = corners
        return Rect2(minX: c.map(\.x).min()!, minY: c.map(\.y).min()!, maxX: c.map(\.x).max()!, maxY: c.map(\.y).max()!)
    }

    /// Maps every corner.
    public func map(_ f: (Point2) -> Point2) -> Quad { Quad(corners.map(f)) }
}
