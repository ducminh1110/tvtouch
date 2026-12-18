import Foundation
import TVTouchProtocol

/// What the app must do in reaction to a drift / environment observation
/// (docs/AUTOFRAME.md "Tự động hiệu chỉnh trong lúc chạy", spec §4.2).
public enum DriftAction: Sendable, Equatable {
    case none
    /// Keep the current calibration.
    case accept
    /// Release all points, run the 4-QR quick calibration (< 2 s).
    case quickRecalibrate(reason: String)
    /// Re-run auto-framing (zoom out if needed) and a full calibration.
    case reframeAndFullCalibrate(reason: String)
    /// Full calibration keeping lens/zoom/focus (e.g. Host display changed).
    case fullCalibrate(reason: String)
    /// Re-meter exposure only; geometry unchanged, homography kept.
    case remeterExposure
    /// Auto-recalibration is disabled: stop sending touches and ask the user.
    case askUser(reason: String)
}

/// Observations fed to the monitor.
public enum DriftObservation: Sendable, Equatable {
    /// Result of the quick check right after restoring a saved profile at launch.
    case restoreCheck(shiftPx: Double?)
    /// Periodic border registration (every `driftCheckIntervalSec`): measured shift in camera px.
    case registration(shiftPx: Double, timeS: Double)
    /// Outcome of a quick (4-QR) recalibration.
    case quickResult(success: Bool, shiftPx: Double?, coverage: Double?, touchesFrameEdge: Bool)
    /// Mean luma of the border region (sampled continuously).
    case borderBrightness(mean: Double, timeS: Double)
    /// Any touch/hover activity at `timeS`.
    case touchActivity(timeS: Double)
    /// Periodic tick (lets pending exposure re-metering fire once the user stops touching).
    case tick(timeS: Double)
    /// Host `display_changed`.
    case displayChanged(needsRecalibration: Bool)
}

/// Pure decision logic for automatic re-calibration.
public struct DriftMonitor: Sendable {
    public var thresholdPx: Double
    public var autoRecalibrate: Bool
    /// Reference coverage of the screen quad at calibration time.
    public var referenceCoverage: Double
    /// Reference border brightness at calibration time.
    public var referenceBorderMean: Double

    public var coverageDropFraction = 0.20
    public var lightChangeFraction = 0.35
    public var lightChangeHoldS = 5.0
    public var noTouchBeforeRemeterS = 3.0

    private var lightChangedSince: Double?
    private var lastTouchS: Double = -.infinity
    private var remeterPending = false

    public init(thresholdPx: Double = 4, autoRecalibrate: Bool = true, referenceCoverage: Double, referenceBorderMean: Double) {
        self.thresholdPx = thresholdPx
        self.autoRecalibrate = autoRecalibrate
        self.referenceCoverage = referenceCoverage
        self.referenceBorderMean = referenceBorderMean
    }

    public init(config: TouchConfig, referenceCoverage: Double, referenceBorderMean: Double) {
        self.init(thresholdPx: config.driftThresholdPx, autoRecalibrate: config.autoRecalibrateEnabled,
                  referenceCoverage: referenceCoverage, referenceBorderMean: referenceBorderMean)
    }

    /// `true` while an exposure re-metering is waiting for 3 s without touches.
    public var isRemeterPending: Bool { remeterPending }

    public mutating func observe(_ o: DriftObservation) -> DriftAction {
        switch o {
        case .restoreCheck(let shift):
            guard let shift else { return gate(.reframeAndFullCalibrate(reason: "restore_failed")) }
            return shift > thresholdPx ? gate(.reframeAndFullCalibrate(reason: "restore_shift")) : .accept

        case .registration(let shift, _):
            return shift > thresholdPx ? gate(.quickRecalibrate(reason: "drift")) : .none

        case .quickResult(let success, let shift, let coverage, let edge):
            guard success else { return gate(.reframeAndFullCalibrate(reason: "quick_failed")) }
            if edge { return gate(.reframeAndFullCalibrate(reason: "screen_at_edge")) }
            if let coverage, referenceCoverage > 0, coverage < referenceCoverage * (1 - coverageDropFraction) {
                return gate(.reframeAndFullCalibrate(reason: "coverage_dropped"))
            }
            if let shift, shift > thresholdPx {
                // The quick homography replaces the old one; dots refine it.
                return gate(.fullCalibrate(reason: "quick_shift"))
            }
            return .accept

        case .borderBrightness(let mean, let t):
            let ref = max(referenceBorderMean, 1)
            if abs(mean - ref) / ref > lightChangeFraction {
                if lightChangedSince == nil { lightChangedSince = t }
                if let s = lightChangedSince, t - s >= lightChangeHoldS { remeterPending = true }
            } else {
                lightChangedSince = nil
            }
            return fireRemeterIfQuiet(now: t)

        case .touchActivity(let t):
            lastTouchS = t
            return .none

        case .tick(let t):
            return fireRemeterIfQuiet(now: t)

        case .displayChanged(let needs):
            return needs ? gate(.fullCalibrate(reason: "display_changed")) : .none
        }
    }

    /// After re-metering, the new brightness becomes the reference.
    public mutating func exposureRemetered(newBorderMean: Double) {
        referenceBorderMean = newBorderMean
        lightChangedSince = nil
        remeterPending = false
    }

    /// After a successful (re)calibration.
    public mutating func recalibrated(coverage: Double, borderMean: Double) {
        referenceCoverage = coverage
        referenceBorderMean = borderMean
        lightChangedSince = nil
        remeterPending = false
    }

    private mutating func fireRemeterIfQuiet(now: Double) -> DriftAction {
        guard remeterPending, now - lastTouchS >= noTouchBeforeRemeterS else { return .none }
        remeterPending = false
        lightChangedSince = nil
        return .remeterExposure
    }

    private func gate(_ a: DriftAction) -> DriftAction {
        if autoRecalibrate { return a }
        switch a {
        case .quickRecalibrate(let r), .reframeAndFullCalibrate(let r), .fullCalibrate(let r): return .askUser(reason: r)
        default: return a
        }
    }
}

/// Image preparation and a pure translation registrar for drift detection on the *border*
/// region (everything outside the screen, spec §4.2). On device the Vision
/// `VNHomographicImageRegistrationRequest` is used on the same masked thumbnails; this
/// implementation is the Linux-testable fallback.
public enum BorderRegistration {
    /// Thumbnail of a frame with the (expanded) screen quad filled with mid-gray, so that screen
    /// content cannot influence registration.
    public static func maskedThumbnail<L: LumaPlane>(_ frame: L, screenQuad: Quad, scale: Int, expand: Double = 0.04) -> GrayImage {
        var t = GrayImage.downscale(frame, factor: scale)
        let q = screenQuad.map { $0 / Double(scale) }.expanded(by: expand)
        let bb = q.boundingBox
        let y0 = max(0, Int(bb.minY)), y1 = min(t.height - 1, Int(bb.maxY.rounded(.up)))
        let x0 = max(0, Int(bb.minX)), x1 = min(t.width - 1, Int(bb.maxX.rounded(.up)))
        if y1 >= y0 && x1 >= x0 {
            for y in y0...y1 { for x in x0...x1 where q.contains(Point2(Double(x), Double(y))) { t[x, y] = 128 } }
        }
        return t
    }

    /// Mean luma outside the (expanded) quad.
    public static func borderMean(_ thumb: GrayImage, screenQuadInThumb q: Quad) -> Double {
        var s = 0.0, n = 0.0
        for y in stride(from: 0, to: thumb.height, by: 2) {
            for x in stride(from: 0, to: thumb.width, by: 2) where !q.contains(Point2(Double(x), Double(y))) {
                s += Double(thumb[x, y]); n += 1
            }
        }
        return n > 0 ? s / n : 0
    }

    /// Integer SAD search ±`radius` px plus parabolic sub-pixel refinement. Pixels equal to the
    /// mask value 128 in either image are ignored. Returns the shift of `current` relative to
    /// `reference` in thumbnail pixels.
    public static func translation(reference: GrayImage, current: GrayImage, radius: Int = 6) -> Point2? {
        guard reference.width == current.width, reference.height == current.height else { return nil }
        let w = reference.width, h = reference.height
        func sad(_ dx: Int, _ dy: Int) -> Double? {
            var s = 0, n = 0
            var y = radius
            while y < h - radius {
                var x = radius
                while x < w - radius {
                    let a = reference[x, y], b = current[x + dx, y + dy]
                    if a != 128 && b != 128 {
                        s += abs(Int(a) - Int(b)); n += 1
                    }
                    x += 1
                }
                y += 1
            }
            return n > 50 ? Double(s) / Double(n) : nil
        }
        var best = Double.infinity, bx = 0, by = 0
        var table = [[Double]](repeating: [Double](repeating: .infinity, count: 2 * radius + 1), count: 2 * radius + 1)
        for dy in -radius...radius {
            for dx in -radius...radius {
                guard let v = sad(dx, dy) else { continue }
                table[dy + radius][dx + radius] = v
                if v < best { best = v; bx = dx; by = dy }
            }
        }
        guard best.isFinite else { return nil }
        func refine(_ m: Double, _ c: Double, _ p: Double) -> Double {
            guard m.isFinite, p.isFinite else { return 0 }
            let d = m - 2 * c + p
            return abs(d) > 1e-9 ? 0.5 * (m - p) / d : 0
        }
        let cx = bx + radius, cy = by + radius
        let sx = cx > 0 && cx < 2 * radius ? refine(table[cy][cx - 1], best, table[cy][cx + 1]) : 0
        let sy = cy > 0 && cy < 2 * radius ? refine(table[cy - 1][cx], best, table[cy + 1][cx]) : 0
        return Point2(Double(bx) + sx, Double(by) + sy)
    }
}
