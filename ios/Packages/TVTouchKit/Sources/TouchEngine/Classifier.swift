import Foundation
import CalibrationKit
import TVTouchProtocol

/// Per-detector touch scores for one fingertip in one frame (nil = no information).
public struct DetectorScores: Sendable, Hashable {
    public var reflection: Double?
    public var laser: Double?
    public var stereo: Double?

    public init(reflection: Double? = nil, laser: Double? = nil, stereo: Double? = nil) {
        self.reflection = reflection
        self.laser = laser
        self.stereo = stereo
    }
}

/// Which detectors take part in the weighted sum.
public struct EnabledDetectors: Sendable, Hashable {
    public var reflection: Bool
    public var laser: Bool
    public var stereo: Bool

    public init(reflection: Bool, laser: Bool, stereo: Bool = false) {
        self.reflection = reflection
        self.laser = laser
        self.stereo = stereo
    }

    public var any: Bool { reflection || laser || stereo }
}

/// `score = Σ wᵢ·sᵢ` over the enabled detectors that reported a value (spec §4.4). LiDAR is
/// not part of the sum; it is only a gate.
public struct ScoreCombiner: Sendable, Hashable {
    public var weightReflection: Double
    public var weightLaser: Double
    public var weightStereo: Double

    public init(weightReflection: Double = 0.7, weightLaser: Double = 1.0, weightStereo: Double = 1.0) {
        self.weightReflection = weightReflection
        self.weightLaser = weightLaser
        self.weightStereo = weightStereo
    }

    public init(config: TouchConfig) {
        self.init(weightReflection: config.weightReflection, weightLaser: config.weightLaser, weightStereo: config.weightStereo)
    }

    /// Combined score, or nil when no enabled detector reported anything.
    public func combine(_ s: DetectorScores, enabled: EnabledDetectors) -> Double? {
        var total = 0.0
        var any = false
        if enabled.reflection, let v = s.reflection { total += weightReflection * v; any = true }
        if enabled.laser, let v = s.laser { total += weightLaser * v; any = true }
        if enabled.stereo, let v = s.stereo { total += weightStereo * v; any = true }
        return any ? total : nil
    }
}

/// Per-track touch decision with confirmation frames (spec §4.4): down when the score is
/// ≥ the effective down threshold for `confirmFrames` consecutive frames, up when it is ≤ the
/// effective up threshold for `confirmFrames` consecutive frames. Frames without information
/// keep the current state and do not break a streak.
public struct TouchClassifier: Sendable, Hashable {
    public private(set) var isTouching = false
    private var downStreak = 0
    private var upStreak = 0

    public init() {}

    /// Feeds one frame; returns the (possibly new) touching state.
    @discardableResult
    public mutating func update(score: Double?, downThreshold: Double, upThreshold: Double, confirmFrames: Int) -> Bool {
        guard let s = score else { return isTouching }
        let need = max(1, confirmFrames)
        if isTouching {
            upStreak = s <= upThreshold ? upStreak + 1 : 0
            if upStreak >= need { isTouching = false; upStreak = 0; downStreak = 0 }
        } else {
            downStreak = s >= downThreshold ? downStreak + 1 : 0
            if downStreak >= need { isTouching = true; downStreak = 0; upStreak = 0 }
        }
        return isTouching
    }

    public mutating func reset() { self = TouchClassifier() }
}

// MARK: - Detector E: dwell

/// What the dwell clicker wants the track to do this frame.
public enum DwellEvent: Sendable, Hashable {
    /// Pointer only.
    case hover
    /// Press at the given position (mm): click or drag start.
    case down(Point2)
    /// Keep pressing (drag in progress).
    case hold
    /// Release.
    case up
}

/// Detector E (spec §4.4): no touch detection; the fingertip is a pointer. Holding still within
/// `radiusMm` for `clickMs` clicks (down, then up on the next frame); staying still for another
/// `dragMs` presses again and holds (drag). The drag ends when the finger, after having moved,
/// dwells still for `clickMs` again (drop) — or when the track is lost (handled by the tracker).
public struct DwellClicker: Sendable, Hashable {
    public enum Phase: Sendable, Hashable {
        case pointing
        case clickPressed
        case afterClick
        case dragging(movedOut: Bool)
    }

    public var radiusMm: Double
    public var clickSec: Double
    public var dragSec: Double
    public private(set) var phase: Phase = .pointing

    private var anchor: Point2?
    private var anchorT = 0.0
    private var sum = Point2.zero
    private var samples = 0
    /// After a drop the finger must leave the radius before a new dwell can start.
    private var needsMoveOut = false

    public init(radiusMm: Double = 8, clickMs: Int = 600, dragMs: Int = 600) {
        self.radiusMm = radiusMm
        self.clickSec = Double(clickMs) / 1000
        self.dragSec = Double(dragMs) / 1000
    }

    public init(config: TouchConfig) {
        self.init(radiusMm: config.dwellRadiusMm, clickMs: config.dwellClickMs, dragMs: config.dwellDragMs)
    }

    private mutating func reanchor(_ p: Point2, _ t: Double) {
        anchor = p
        anchorT = t
        sum = p
        samples = 1
    }

    /// Mean position over the current still window (where the click lands).
    private var stillMean: Point2 { samples > 0 ? sum / Double(samples) : (anchor ?? .zero) }

    /// Feeds the pointer position (mm) at time `t` (s).
    public mutating func update(position p: Point2, t: Double) -> DwellEvent {
        guard let a = anchor else { reanchor(p, t); return phase.isPressed ? .hold : .hover }
        let still = p.distance(to: a) <= radiusMm
        if still { sum = sum + p; samples += 1 } else { reanchor(p, t); needsMoveOut = false }
        let elapsed = t - anchorT

        switch phase {
        case .pointing:
            if still, !needsMoveOut, elapsed >= clickSec {
                phase = .clickPressed
                return .down(stillMean)
            }
            return .hover
        case .clickPressed:
            phase = .afterClick
            return .up
        case .afterClick:
            if !still { phase = .pointing; return .hover }
            if elapsed >= clickSec + dragSec {
                phase = .dragging(movedOut: false)
                let m = stillMean
                reanchor(p, t)
                return .down(m)
            }
            return .hover
        case .dragging(let movedOut):
            if !still {
                phase = .dragging(movedOut: true)
                return .hold
            }
            if movedOut, elapsed >= clickSec {
                phase = .pointing
                needsMoveOut = true
                return .up
            }
            return .hold
        }
    }

    public mutating func reset() {
        phase = .pointing
        anchor = nil
        samples = 0
        needsMoveOut = false
    }
}

extension DwellClicker.Phase {
    var isPressed: Bool {
        switch self {
        case .clickPressed, .dragging: return true
        default: return false
        }
    }
}
