import Foundation
import CalibrationKit

/// One Euro filter (Casiez et al., CHI 2012), exactly as `one_euro.json` describes:
/// the first sample passes through; `alpha = 1/(1 + tau/dt)`, `tau = 1/(2π·fc)`;
/// `dx = (x − x_prev)/dt` with `x_prev` the *filtered* previous value;
/// `dx̂ = dx̂_prev + alpha(dCutoff)·(dx − dx̂_prev)`; `fc = minCutoff + beta·|dx̂|`;
/// `x̂ = x_prev + alpha(fc)·(x − x_prev)`.
public struct OneEuroFilter: Sendable, Equatable {
    public var minCutoff: Double
    public var beta: Double
    public var dCutoff: Double
    public private(set) var xPrev: Double?
    /// Filtered derivative (units per second).
    public private(set) var dxPrev: Double = 0
    public private(set) var tPrev: Double?

    public init(minCutoff: Double = 1.0, beta: Double = 0.007, dCutoff: Double = 1.0) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.dCutoff = dCutoff
    }

    @inline(__always)
    static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1.0 / (2 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    /// Filters sample `x` at time `t` (seconds).
    public mutating func filter(_ x: Double, t: Double) -> Double {
        guard let xp = xPrev, let tp = tPrev, t > tp else {
            if xPrev == nil || tPrev == nil { xPrev = x; dxPrev = 0; tPrev = t }
            return xPrev!
        }
        let dt = t - tp
        let dx = (x - xp) / dt
        let dxHat = dxPrev + Self.alpha(cutoff: dCutoff, dt: dt) * (dx - dxPrev)
        let cutoff = minCutoff + beta * abs(dxHat)
        let xHat = xp + Self.alpha(cutoff: cutoff, dt: dt) * (x - xp)
        xPrev = xHat
        dxPrev = dxHat
        tPrev = t
        return xHat
    }

    /// Restarts the filter at `x` (used on a touch-down frame: no smoothing of the down point).
    public mutating func reset(to x: Double, t: Double) {
        xPrev = x
        dxPrev = 0
        tPrev = t
    }

    /// Filtered velocity (units/s).
    public var velocity: Double { dxPrev }
}

/// A 2-D One Euro filter (one filter per axis, in millimetres).
public struct OneEuroFilter2D: Sendable, Equatable {
    public var x: OneEuroFilter
    public var y: OneEuroFilter

    public init(minCutoff: Double, beta: Double, dCutoff: Double) {
        x = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
        y = OneEuroFilter(minCutoff: minCutoff, beta: beta, dCutoff: dCutoff)
    }

    public mutating func filter(_ p: Point2, t: Double) -> Point2 { Point2(x.filter(p.x, t: t), y.filter(p.y, t: t)) }
    public mutating func reset(to p: Point2, t: Double) { x.reset(to: p.x, t: t); y.reset(to: p.y, t: t) }
    public var velocity: Point2 { Point2(x.velocity, y.velocity) }
}

/// Velocity look-ahead for drags (spec §4.6: 0–16 ms, default 8 ms, can be disabled).
public struct VelocityPredictor: Sendable, Equatable {
    public static let maxLookaheadMs = 16.0
    public var enabled: Bool
    public var lookaheadMs: Double
    /// Velocities above this (mm/s) are clamped to avoid overshooting on tracking glitches.
    public var maxSpeedMmPerS = 4000.0

    public init(enabled: Bool = true, lookaheadMs: Double = 8) {
        self.enabled = enabled
        self.lookaheadMs = lookaheadMs
    }

    public func predict(position p: Point2, velocity v: Point2) -> Point2 {
        guard enabled else { return p }
        let dt = min(max(lookaheadMs, 0), Self.maxLookaheadMs) / 1000
        let speed = v.length
        let vv = speed > maxSpeedMmPerS ? v * (maxSpeedMmPerS / speed) : v
        return p + vv * dt
    }
}

/// Converts normalized display coordinates to millimetres on the TV (spec §4.3) so every
/// distance threshold is size-independent.
public struct MillimeterSpace: Sendable, Equatable {
    public let widthMm: Double
    public let heightMm: Double

    /// - Parameters:
    ///   - diagonalInch: TV diagonal (EDID or user input); 55" when unknown.
    ///   - aspect: display width/height in pixels (square pixels assumed).
    public init(diagonalInch: Double?, aspect: Double) {
        let d = (diagonalInch ?? 55) * 25.4
        let a = max(aspect, 0.1)
        let k = (1 + a * a).squareRoot()
        widthMm = d * a / k
        heightMm = d / k
    }

    public init(widthMm: Double, heightMm: Double) {
        self.widthMm = widthMm
        self.heightMm = heightMm
    }

    @inline(__always) public func toMm(_ n: Point2) -> Point2 { Point2(n.x * widthMm, n.y * heightMm) }
    @inline(__always) public func toNormalized(_ mm: Point2) -> Point2 { Point2(mm.x / widthMm, mm.y / heightMm) }
}
