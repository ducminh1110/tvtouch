import Foundation
import CalibrationKit

// MARK: - Fingertip input

/// Which finger a fingertip belongs to (from the hand-pose joint name).
public enum FingerKind: String, Sendable, Codable, CaseIterable {
    case thumb, index, middle, ring, little

    /// The finger used as pointer for hover and dwell mode.
    public var isPointer: Bool { self == .index }
}

/// One fingertip seen in a camera frame (output of HandTracking, input of `TouchPipeline`).
public struct FingertipCandidate: Sendable, Hashable, Codable {
    /// Hand index within the frame (0 or 1). Not stable across frames.
    public var handId: Int
    public var finger: FingerKind
    /// Fingertip in camera pixels (top-left origin, landscape buffer orientation).
    public var tipPx: Point2
    /// Distal joint (DIP, or IP for the thumb) in camera pixels, if detected; gives the
    /// finger direction and its apparent size.
    public var dipPx: Point2?
    /// Joint confidence 0...1.
    public var confidence: Double

    public init(handId: Int, finger: FingerKind, tipPx: Point2, dipPx: Point2? = nil, confidence: Double) {
        self.handId = handId
        self.finger = finger
        self.tipPx = tipPx
        self.dipPx = dipPx
        self.confidence = confidence
    }

    /// Apparent length of the distal phalanx in pixels (nil without a DIP joint).
    public var phalanxLengthPx: Double? { dipPx.map { $0.distance(to: tipPx) } }
}

/// Estimates where the finger pad touches the screen, in camera pixels. HandTracking
/// provides `ContactPointEstimator` (shift along DIP→TIP); the default is the tip itself.
public protocol ContactPointEstimating: Sendable {
    func contactPoint(for candidate: FingertipCandidate) -> Point2
}

/// Uses the fingertip joint as contact point.
public struct TipContactEstimator: ContactPointEstimating {
    public init() {}
    public func contactPoint(for candidate: FingertipCandidate) -> Point2 { candidate.tipPx }
}

// MARK: - Detector A: reflection

/// Result of the reflection search for one fingertip.
public enum ReflectionMeasurement: Sendable, Hashable {
    /// Patch outside the image or without texture: no information.
    case unmeasurable
    /// Textured fingertip but no mirror image found within the search range.
    case notFound
    /// Mirror image found `gapPx` below the tip (image-vertical), with its NCC score.
    case found(gapPx: Double, ncc: Double)

    public var gapPx: Double? { if case .found(let g, _) = self { return g } else { return nil } }
    public var isFound: Bool { gapPx != nil }
}

/// Detector A (spec §4.4): on a glossy screen the finger's mirror image appears right below
/// it in the camera view; the gap `g` between the tip and the mirrored tip is proportional to
/// the finger's height above the glass. The patch *above* the tip is flipped vertically and
/// searched for *below* the tip with normalized cross-correlation.
///
/// The detector keeps scratch buffers, so a single instance must not be shared across threads
/// (it is a value type; each pipeline owns one).
public struct ReflectionDetector: Sendable {
    /// Default patch half width / height in px when the phalanx length is unknown.
    public var defaultHalfWidth = 7
    public var defaultHeight = 14
    /// Maximum gap searched (px below the tip).
    public var maxGapPx = 48
    /// Allowed negative offset (tip localization error) and horizontal slack in px.
    public var negativeSlackPx = 2
    public var horizontalSlackPx = 2
    /// Minimum NCC to accept a mirror image.
    public var minNCC = 0.6
    /// Minimum standard deviation of the template (gray levels) to be measurable.
    public var minTemplateStd = 5.0

    private var template: [Double] = []

    public init() {}

    /// Patch geometry for a candidate: scales with the apparent finger size.
    func patchSize(for c: FingertipCandidate) -> (halfWidth: Int, height: Int) {
        guard let l = c.phalanxLengthPx, l > 1 else { return (defaultHalfWidth, defaultHeight) }
        let hw = Int((0.45 * l).rounded()).clamped(3, 20)
        let h = Int((1.0 * l).rounded()).clamped(6, 28)
        return (hw, h)
    }

    /// Measures the reflection gap for one fingertip.
    public mutating func measure(_ plane: any LumaPlane, candidate c: FingertipCandidate) -> ReflectionMeasurement {
        let (hw, h) = patchSize(for: c)
        let tx = Int(c.tipPx.x.rounded()), ty = Int(c.tipPx.y.rounded())
        let w = 2 * hw + 1
        let n = w * h
        let width = plane.width, height = plane.height, bpr = plane.bytesPerRow
        // Template rows [ty - h, ty), columns [tx - hw, tx + hw].
        guard tx - hw - horizontalSlackPx >= 0, tx + hw + horizontalSlackPx < width,
              ty - h >= 0, ty - negativeSlackPx >= 0 else { return .unmeasurable }
        let maxGap = min(maxGapPx, height - h - ty)
        guard maxGap >= 0 else { return .unmeasurable }
        if template.count < n { template = [Double](repeating: 0, count: n) }
        let minNCC = self.minNCC, minStd = self.minTemplateStd
        let negSlack = negativeSlackPx, hSlack = horizontalSlackPx

        return template.withUnsafeMutableBufferPointer { tpl -> ReflectionMeasurement in
            plane.withLumaBytes { px -> ReflectionMeasurement in
                // Flipped template: row r of the template = image row (ty - 1 - r), i.e. the row
                // nearest the tip comes first, as in a mirror image hanging below the tip.
                var sum = 0.0
                for r in 0..<h {
                    let row = (ty - 1 - r) * bpr
                    for k in 0..<w {
                        let v = Double(px[row + tx - hw + k])
                        tpl[r * w + k] = v
                        sum += v
                    }
                }
                let mean = sum / Double(n)
                var ss = 0.0
                for i in 0..<n { tpl[i] -= mean; ss += tpl[i] * tpl[i] }
                guard (ss / Double(n)).squareRoot() >= minStd else { return .unmeasurable }

                var scores = [Double](repeating: -1, count: maxGap + negSlack + 1)
                for o in -negSlack...maxGap {
                    var best = -1.0
                    for dx in -hSlack...hSlack {
                        var sc = 0.0, sc2 = 0.0, stc = 0.0
                        for r in 0..<h {
                            let row = (ty + o + r) * bpr + tx - hw + dx
                            let tr = r * w
                            for k in 0..<w {
                                let v = Double(px[row + k])
                                sc += v
                                sc2 += v * v
                                stc += tpl[tr + k] * v
                            }
                        }
                        let varC = sc2 - sc * sc / Double(n)
                        guard varC > 1e-6 else { continue }
                        let ncc = stc / (ss * varC).squareRoot()
                        if ncc > best { best = ncc }
                    }
                    scores[o + negSlack] = best
                }
                // Best offset with sub-pixel parabolic refinement.
                var bi = 0
                for i in 1..<scores.count where scores[i] > scores[bi] { bi = i }
                let bestScore = scores[bi]
                guard bestScore >= minNCC else { return .notFound }
                var offset = Double(bi - negSlack)
                if bi > 0, bi < scores.count - 1 {
                    let a = scores[bi - 1], b = scores[bi], cc = scores[bi + 1]
                    let den = a - 2 * b + cc
                    if den < 0 { offset += max(-0.5, min(0.5, 0.5 * (a - cc) / den)) }
                }
                return .found(gapPx: max(0, offset), ncc: bestScore)
            }
        }
    }
}

/// Per-track hysteresis turning reflection gaps into the binary score s_A
/// (touch when g ≤ `touchGapPx`, release when g ≥ `releaseGapPx`).
public struct ReflectionHysteresis: Sendable, Equatable {
    public private(set) var touching = false
    private var missing = 0
    /// Frames of `notFound` tolerated while touching before reporting 0.
    public static let maxMissingWhileTouching = 3

    public init() {}

    /// Returns s_A ∈ {0, 1}, or nil when this frame carries no information.
    public mutating func score(_ m: ReflectionMeasurement, touchGapPx: Double, releaseGapPx: Double) -> Double? {
        switch m {
        case .unmeasurable:
            return nil
        case .notFound:
            if touching {
                missing += 1
                if missing <= Self.maxMissingWhileTouching { return nil }
                touching = false
            }
            return 0
        case .found(let g, _):
            missing = 0
            if g <= touchGapPx { touching = true } else if g >= releaseGapPx { touching = false }
            return touching ? 1 : 0
        }
    }

    public mutating func reset() { touching = false; missing = 0 }
}

/// Auto-disable of detector A (spec §4.4 / §10.1): if no reflection has been found during
/// the first `autoDisableSec` seconds *with fingertips in view*, the screen is considered matte.
public struct ReflectionAvailability: Sendable, Equatable {
    public private(set) var disabled = false
    public private(set) var everFound = false
    public private(set) var searchTimeSec = 0.0

    public init() {}

    public mutating func update(dt: Double, fingertipsMeasured: Bool, anyFound: Bool, autoDisableSec: Double) {
        guard !disabled, !everFound else { return }
        if anyFound { everFound = true; return }
        if fingertipsMeasured { searchTimeSec += max(0, min(dt, 0.25)) }
        if searchTimeSec >= autoDisableSec { disabled = true }
    }

    public mutating func reset() { self = ReflectionAvailability() }
}

// MARK: - Detector B: laser line

/// Detector B: a line laser 3–5 mm above the glass lights up a touching fingertip as a
/// near-saturated spot. Score = saturated fraction of a disc at the contact point minus that of
/// the surrounding annulus (ambient highlights), scaled so a 35 % excess gives 1.
public enum LaserDetector {
    public static func score(_ plane: any LumaPlane, at p: Point2, radiusPx: Double, saturationLevel: Int) -> Double? {
        let r = max(2.0, radiusPx)
        let r2 = 2 * r
        let cx = p.x, cy = p.y
        let x0 = Int((cx - r2).rounded(.down)), x1 = Int((cx + r2).rounded(.up))
        let y0 = Int((cy - r2).rounded(.down)), y1 = Int((cy + r2).rounded(.up))
        guard x0 >= 0, y0 >= 0, x1 < plane.width, y1 < plane.height else { return nil }
        let level = UInt8(clamping: saturationLevel)
        let bpr = plane.bytesPerRow
        return plane.withLumaBytes { px -> Double? in
            var inN = 0, inSat = 0, outN = 0, outSat = 0
            for y in y0...y1 {
                let dy = Double(y) - cy
                for x in x0...x1 {
                    let dx = Double(x) - cx
                    let d2 = dx * dx + dy * dy
                    let sat = px[y * bpr + x] >= level
                    if d2 <= r * r { inN += 1; if sat { inSat += 1 } } else if d2 <= r2 * r2 { outN += 1; if sat { outSat += 1 } }
                }
            }
            guard inN > 0, outN > 0 else { return nil }
            let excess = Double(inSat) / Double(inN) - Double(outSat) / Double(outN)
            return min(1, max(0, excess / 0.35))
        }
    }
}

// MARK: - Detector C: stereo (v1.2)

/// Detector C: two iPhones triangulating the finger height (spec §4.4, planned for v1.2).
/// v1.0 ships no implementation; `NoStereoDetector` always returns nil so the combiner ignores
/// the stereo term.
public protocol StereoDetector: Sendable {
    /// Touch score 0...1 for a fingertip at a normalized screen position, or nil if unknown.
    func score(normalized: Point2, timestampUs: UInt64) -> Double?
}

public struct NoStereoDetector: StereoDetector {
    public init() {}
    public func score(normalized: Point2, timestampUs: UInt64) -> Double? { nil }
}

// MARK: - Detector D: LiDAR gate

/// Distance from a camera pixel's 3-D point to the calibrated screen plane (DepthKit).
public protocol DepthSampler: Sendable {
    /// Distance in mm from the scene point seen at `cameraPx` to the screen plane, or nil when
    /// the depth is invalid there.
    func distanceToScreenMm(atCamera cameraPx: Point2) -> Double?
}

/// Detector D (spec §3 "LiDAR"): only a gate and a hover estimate, never a touch decision.
public struct LidarGate: Sendable, Equatable {
    public var maxDistanceMm: Double

    public init(maxDistanceMm: Double = 250) { self.maxDistanceMm = maxDistanceMm }

    /// False when the fingertip is farther than `maxDistanceMm` from the screen plane
    /// (someone walking behind). Unknown depth passes.
    public func accepts(distanceMm: Double?) -> Bool {
        guard let d = distanceMm else { return true }
        return d <= maxDistanceMm
    }

    /// Hover distance for the packet's `hoverMm` field (0...254; 255 = unknown).
    public static func hoverByte(distanceMm: Double?) -> UInt8 {
        guard let d = distanceMm, d.isFinite else { return 255 }
        return UInt8(min(254, max(0, d.rounded())))
    }
}

extension Int {
    @inline(__always) func clamped(_ lo: Int, _ hi: Int) -> Int { Swift.min(Swift.max(self, lo), hi) }
}
