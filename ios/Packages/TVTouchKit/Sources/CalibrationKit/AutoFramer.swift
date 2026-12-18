import Foundation
import TVTouchProtocol

/// Green / yellow / red indicator used on the Alignment screen.
public enum TrafficLight: String, Sendable, Codable, Comparable {
    case red, yellow, green

    private var rank: Int { self == .red ? 0 : (self == .yellow ? 1 : 2) }
    public static func < (a: TrafficLight, b: TrafficLight) -> Bool { a.rank < b.rank }
}

/// Which way to turn the iPhone so the TV gets closer to the image centre (digital zoom crops
/// around the centre, docs/AUTOFRAME.md constraint 1).
public enum CenteringHint: String, Sendable, Codable {
    case turnLeft, turnRight, tiltUp, tiltDown
}

/// Zoom limits of one physical lens.
public struct LensCapability: Sendable, Hashable {
    public var lens: CameraLens
    /// `activeFormat.videoZoomFactorUpscaleThreshold`.
    public var upscaleThreshold: Double
    /// `activeFormat.videoMaxZoomFactor`.
    public var maxZoomFactor: Double
    /// `isFocusModeSupported(.autoFocus)`.
    public var supportsAutoFocus: Bool
    /// `isLockingFocusWithCustomLensPositionSupported`.
    public var supportsCustomLensPosition: Bool

    public init(lens: CameraLens, upscaleThreshold: Double, maxZoomFactor: Double, supportsAutoFocus: Bool,
                supportsCustomLensPosition: Bool) {
        self.lens = lens
        self.upscaleThreshold = upscaleThreshold
        self.maxZoomFactor = maxZoomFactor
        self.supportsAutoFocus = supportsAutoFocus
        self.supportsCustomLensPosition = supportsCustomLensPosition
    }
}

/// The auto-framer's decision for one iteration.
public struct AutoFrameDecision: Sendable, Equatable {
    public var lens: CameraLens
    public var zoomFactor: Double
    public var switchedLens: Bool
    /// The TV does not fit even on the ultra-wide at 1× ⇒ "Đặt iPhone xa hơn".
    public var tooClose: Bool
    public var centeringHint: CenteringHint?
    /// Centroid offset from the image centre (1× coordinates of the decided lens).
    public var centerOffset: Point2
    /// Area of the screen quad at the decided lens/zoom over the frame area.
    public var coverage: Double
    public var coverageLight: TrafficLight
    /// Screen quad predicted at the decided lens/zoom (normalized frame coordinates).
    public var predictedQuad: Quad
    /// Max zoom that keeps the expanded quad in frame (1× coordinates of the decided lens).
    public var zFit: Double
}

/// docs/AUTOFRAME.md "Thuật toán AutoFramer", implemented literally.
public struct AutoFramer: Sendable {
    public var roiExpandFrac: Double
    public var safeMargin: Double
    public var maxZoom: Double
    public var minCoverage: Double
    /// Wide vs ultra-wide focal ratio (from `videoFieldOfView`; default 2.0).
    public var fovRatio: Double
    public var greenCoverage = 0.45
    public var offCenterThreshold = 0.12

    public init(roiExpandFrac: Double = 0.08, safeMargin: Double = 0.03, maxZoom: Double = 2.0,
                minCoverage: Double = 0.25, fovRatio: Double = 2.0) {
        self.roiExpandFrac = roiExpandFrac
        self.safeMargin = safeMargin
        self.maxZoom = maxZoom
        self.minCoverage = minCoverage
        self.fovRatio = fovRatio
    }

    public init(config: TouchConfig, fovRatio: Double = 2.0) {
        self.init(roiExpandFrac: config.roiExpandFrac, safeMargin: config.autoframeSafeMargin,
                  maxZoom: config.autoframeMaxZoom, minCoverage: config.autoframeMinCoverage, fovRatio: fovRatio)
    }

    static let center = Point2(0.5, 0.5)

    /// - Parameters:
    ///   - quad: screen quad in normalized coordinates (top-left origin) of the current output frame.
    ///   - zoom: current zoom factor `z0`.
    ///   - lens: current lens.
    ///   - lenses: available physical lenses and their limits.
    public func decide(quad: Quad, zoom z0: Double, lens: CameraLens, lenses: [LensCapability]) -> AutoFrameDecision {
        let c = Self.center
        // 1. Back to 1× coordinates of the current lens.
        let q1 = quad.map { c + ($0 - c) / max(z0, 1e-6) }
        // 2-3. Largest zoom keeping the expanded quad inside the frame with a safety margin.
        var zFit = Self.fitZoom(q1.expanded(by: roiExpandFrac), margin: safeMargin)

        // 4. Lens choice.
        var target = lens
        var q = q1
        let has = { (l: CameraLens) in lenses.contains { $0.lens == l } }
        var tooClose = false
        switch lens {
        case .ultraWide:
            if zFit >= fovRatio * 1.05, has(.wide) {
                target = .wide
                zFit /= fovRatio
                q = q1.map { c + ($0 - c) * fovRatio }
            } else if zFit < 1 {
                tooClose = true
            }
        case .wide:
            if zFit < 1, has(.ultraWide) {
                target = .ultraWide
                zFit *= fovRatio
                q = q1.map { c + ($0 - c) / fovRatio }
                tooClose = zFit < 1
            } else if zFit < 1 {
                tooClose = true
            }
        case .lidarWide:
            // LiDAR needs the wide camera: the only remedy is moving the phone back.
            tooClose = zFit < 1
        }

        // 5. Clamp.
        let cap = lenses.first { $0.lens == target }
        let upper = max(1, min(cap?.upscaleThreshold ?? maxZoom, maxZoom, cap?.maxZoomFactor ?? maxZoom))
        let z = min(max(zFit * 0.98, 1), upper)

        // 6. Off-centre hint.
        let offset = q.centroid - c
        var hint: CenteringHint?
        if offset.length > offCenterThreshold {
            if abs(offset.x) >= abs(offset.y) {
                hint = offset.x > 0 ? .turnRight : .turnLeft
            } else {
                hint = offset.y > 0 ? .tiltDown : .tiltUp
            }
        }

        // 7. Coverage at the chosen zoom.
        let qz = q.map { c + ($0 - c) * z }
        let coverage = qz.area
        let light: TrafficLight = coverage >= greenCoverage ? .green : (coverage >= minCoverage ? .yellow : .red)

        return AutoFrameDecision(lens: target, zoomFactor: z, switchedLens: target != lens, tooClose: tooClose,
                                 centeringHint: hint, centerOffset: offset, coverage: coverage, coverageLight: light,
                                 predictedQuad: qz, zFit: zFit)
    }

    /// `zFit = min over p of min((0.5 − m)/|p.x − 0.5|, (0.5 − m)/|p.y − 0.5|)`.
    public static func fitZoom(_ q: Quad, margin m: Double) -> Double {
        var z = Double.infinity
        for p in q.corners {
            let dx = abs(p.x - 0.5), dy = abs(p.y - 0.5)
            if dx > 1e-9 { z = min(z, (0.5 - m) / dx) }
            if dy > 1e-9 { z = min(z, (0.5 - m) / dy) }
        }
        return z
    }
}

/// Camera operations needed by the auto-framing loop (implemented by CaptureKit's
/// `AutoFrameController` on device and by a simulated camera in tests).
public protocol AutoFrameCamera: Sendable {
    func currentLens() async -> CameraLens
    func currentZoom() async -> Double
    func availableLenses() async -> [LensCapability]
    /// Switches lens if needed and ramps zoom (`ramp(toVideoZoomFactor:withRate: 4)`), returning
    /// when the ramp has finished.
    func apply(lens: CameraLens, zoom: Double) async throws
    /// Detects the screen quad (normalized, top-left origin) in a fresh frame; `nil` if not found.
    func detectScreenQuad() async throws -> Quad?
}

/// Iterates detection → decision → apply up to 3 times or until |Δz| < 2 % (docs/AUTOFRAME.md step 8).
public struct AutoFrameLoop: Sendable {
    public var framer: AutoFramer
    public var maxIterations = 3
    public var convergence = 0.02

    public init(framer: AutoFramer) { self.framer = framer }

    public enum Outcome: Sendable, Equatable {
        case framed(AutoFrameDecision)
        case tooClose(AutoFrameDecision)
        case screenNotFound
    }

    public func run(camera: some AutoFrameCamera) async throws -> Outcome {
        var last: AutoFrameDecision?
        var triedWidest = false
        for _ in 0..<maxIterations {
            let lens = await camera.currentLens()
            let zoom = await camera.currentZoom()
            guard let quad = try await camera.detectScreenQuad() else {
                // Zoomed/cropped too far: go to the widest view once and retry.
                let lenses = await camera.availableLenses()
                let widest: CameraLens = lenses.contains { $0.lens == .ultraWide } && lens != .lidarWide ? .ultraWide : lens
                if !triedWidest && (lens != widest || zoom > 1.0001) {
                    triedWidest = true
                    try await camera.apply(lens: widest, zoom: 1)
                    continue
                }
                return last.map { .framed($0) } ?? .screenNotFound
            }
            let d = framer.decide(quad: quad, zoom: zoom, lens: lens, lenses: await camera.availableLenses())
            last = d
            if d.tooClose {
                try await camera.apply(lens: d.lens, zoom: 1)
                return .tooClose(d)
            }
            let converged = !d.switchedLens && abs(d.zoomFactor - zoom) / max(zoom, 1e-6) < convergence
            if converged { return .framed(d) }
            try await camera.apply(lens: d.lens, zoom: d.zoomFactor)
        }
        return last.map { .framed($0) } ?? .screenNotFound
    }
}

/// Focus sweep (docs/AUTOFRAME.md "Tự lấy nét"): fine sweep ±0.06 around the AF position in
/// steps of 0.02 (7 samples) and a 3-point parabolic peak.
public enum FocusSweeper {
    public static func sweepPositions(around af: Double, span: Double = 0.06, step: Double = 0.02) -> [Double] {
        let n = Int((span / step).rounded())
        var out: [Double] = []
        for i in -n...n {
            let p = min(max(af + Double(i) * step, 0), 1)
            if out.last.map({ abs($0 - p) > 1e-9 }) ?? true { out.append(p) }
        }
        return out
    }

    /// Best lens position from `(position, sharpness)` samples with parabolic interpolation
    /// around the maximum (falls back to the maximum sample at the sweep edges).
    public static func bestPosition(_ samples: [(position: Double, sharpness: Double)]) -> (position: Double, sharpness: Double)? {
        let s = samples.sorted { $0.position < $1.position }
        guard let iMax = s.indices.max(by: { s[$0].sharpness < s[$1].sharpness }) else { return nil }
        guard iMax > 0, iMax < s.count - 1 else { return s[iMax] }
        let (x0, f0) = s[iMax - 1], (x1, f1) = s[iMax], (x2, f2) = s[iMax + 1]
        let num = (x1 - x0) * (x1 - x0) * (f1 - f2) - (x1 - x2) * (x1 - x2) * (f1 - f0)
        let den = (x1 - x0) * (f1 - f2) - (x1 - x2) * (f1 - f0)
        guard abs(den) > 1e-12 else { return s[iMax] }
        let x = min(max(x1 - 0.5 * num / den, x0), x2)
        // Peak value of the fitted parabola through the three samples (Lagrange form).
        let l0 = (x - x1) * (x - x2) / ((x0 - x1) * (x0 - x2))
        let l1 = (x - x0) * (x - x2) / ((x1 - x0) * (x1 - x2))
        let l2 = (x - x0) * (x - x1) / ((x2 - x0) * (x2 - x1))
        return (x, f0 * l0 + f1 * l1 + f2 * l2)
    }
}

/// Focus operations (CaptureKit on device, simulated optics in tests).
public protocol FocusCamera: Sendable {
    func focusCapability() async -> (autoFocus: Bool, customLensPosition: Bool)
    /// Sets `focusPointOfInterest` (normalized, top-left origin of the output frame), runs
    /// `.autoFocus`, waits for `isAdjustingFocus == false` (≤ 1.5 s) and returns `lensPosition`.
    func autoFocus(at point: Point2) async throws -> Double
    /// `setFocusModeLocked(lensPosition:)`; waits until applied.
    func lockFocus(at lensPosition: Double) async throws
    /// Locks at `AVCaptureDevice.currentLensPosition`; returns the locked position if known.
    func lockFocusAtCurrent() async throws -> Double?
    /// Sharpness (variance of Laplacian) of the screen quad in a fresh frame.
    func measureSharpness() async throws -> Double
}

/// The whole focus procedure of docs/AUTOFRAME.md steps 2–6.
public struct FocusProcedure: Sendable {
    public var minSharpness: Double
    public init(minSharpness: Double = 40) { self.minSharpness = minSharpness }

    public struct Outcome: Sendable, Equatable {
        /// Locked lens position (`nil` for fixed-focus lenses).
        public var lensPosition: Double?
        public var sharpness: Double
        /// Sharpness below `autoframeMinSharpness` ⇒ calibration reason `blurry`.
        public var blurry: Bool
        public var swept: Bool
    }

    public func run(camera: some FocusCamera, focusPoint: Point2) async throws -> Outcome {
        let cap = await camera.focusCapability()
        guard cap.autoFocus else {
            // Fixed-focus ultra-wide (iPhone 12/13): only measure and warn (DECISIONS A4).
            let s = try await camera.measureSharpness()
            return Outcome(lensPosition: nil, sharpness: s, blurry: s < minSharpness, swept: false)
        }
        let af = try await camera.autoFocus(at: focusPoint)
        guard cap.customLensPosition else {
            let pos = try await camera.lockFocusAtCurrent()
            let s = try await camera.measureSharpness()
            return Outcome(lensPosition: pos ?? af, sharpness: s, blurry: s < minSharpness, swept: false)
        }
        var samples: [(position: Double, sharpness: Double)] = []
        for p in FocusSweeper.sweepPositions(around: af) {
            try await camera.lockFocus(at: p)
            samples.append((p, try await camera.measureSharpness()))
        }
        let best = FocusSweeper.bestPosition(samples) ?? (af, 0)
        try await camera.lockFocus(at: best.position)
        let s = try await camera.measureSharpness()
        return Outcome(lensPosition: best.position, sharpness: s, blurry: s < minSharpness, swept: true)
    }
}

/// Custom exposure lock (docs/AUTOFRAME.md "Tự phơi sáng"):
/// `duration = min(current, 1/120 s)`, `ISO = clamp(ISO × current/duration, minISO, maxISO)`.
public enum ExposurePlanner {
    public static let maxDurationS = 1.0 / 120

    public static func plan(currentDurationS: Double, currentISO: Double, minISO: Double, maxISO: Double,
                            minDurationS: Double = 0, maxDurationS formatMax: Double = .infinity) -> (durationS: Double, iso: Double) {
        let d = min(max(min(currentDurationS, maxDurationS), minDurationS), formatMax)
        let iso = min(max(currentISO * currentDurationS / max(d, 1e-9), minISO), maxISO)
        return (d, iso)
    }
}
