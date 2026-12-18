import Foundation
import CalibrationKit
import TouchEngine

/// Source of fingertip candidates for one frame (Vision on device, recorded data in replay).
public protocol HandPoseProvider: Sendable {
    /// - Parameters:
    ///   - roi: region of interest in camera px (expanded screen quad bounding box), nil = full frame.
    func fingertips(in frame: any LumaPlane, roi: Rect2?) async throws -> [FingertipCandidate]
}

/// Image registration for drift detection: translation (px) of `current` relative to `reference`.
public protocol ImageRegistrar: Sendable {
    func translation(reference: GrayImage, current: GrayImage) async throws -> Point2?
}

/// Fingertip → contact point (spec §4): the pad touching the glass lies slightly *behind* the
/// Vision tip joint along the finger, so the tip is shifted along DIP→TIP by `fraction` of the
/// distal phalanx length (negative = back towards the DIP). Default −0.15.
public struct ContactPointEstimator: ContactPointEstimating {
    public var fraction: Double

    public init(fraction: Double = -0.15) { self.fraction = fraction }

    public func contactPoint(for c: FingertipCandidate) -> Point2 {
        guard let dip = c.dipPx else { return c.tipPx }
        return c.tipPx + (c.tipPx - dip) * fraction
    }

    /// Full mapping to normalized screen coordinates including the touch-offset table.
    public func screenPoint(for c: FingertipCandidate, mapper: ScreenMapper, offset: TouchOffsetTable?) -> Point2? {
        guard let n = mapper.toScreen(contactPoint(for: c)) else { return nil }
        return offset?.apply(n) ?? n
    }

    /// Vision returns normalized coordinates with a lower-left origin; converts to top-left px.
    public static func visionToImage(x: Double, y: Double, width: Int, height: Int) -> Point2 {
        Point2(x * Double(width), (1 - y) * Double(height))
    }

    /// Vision `regionOfInterest` (normalized, lower-left origin) for a px rect (top-left origin).
    public static func visionROI(_ r: Rect2, width: Int, height: Int) -> Rect2 {
        let w = Double(width), h = Double(height)
        let minX = max(0, r.minX / w), maxX = min(1, r.maxX / w)
        let minY = max(0, 1 - r.maxY / h), maxY = min(1, 1 - r.minY / h)
        return Rect2(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
    }
}
