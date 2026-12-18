import Foundation
import CalibrationKit
import TVTouchProtocol

/// Everything the pipeline needs from the calibration.
public struct PipelineCalibration: Sendable {
    public var mapper: ScreenMapper
    public var touchOffset: TouchOffsetTable?
    public var space: MillimeterSpace

    public init(mapper: ScreenMapper, touchOffset: TouchOffsetTable? = nil, space: MillimeterSpace) {
        self.mapper = mapper
        self.touchOffset = touchOffset
        self.space = space
    }

    /// Builds from a stored profile; `diagonalInch` overrides the profile's TV size.
    public init?(profile: CalibrationProfile, diagonalInch: Double? = nil) {
        guard let m = profile.mapper else { return nil }
        let aspect = Double(profile.displayWidthPx) / Double(max(1, profile.displayHeightPx))
        self.init(mapper: m, touchOffset: profile.touchOffset,
                  space: MillimeterSpace(diagonalInch: diagonalInch ?? profile.diagonalInch, aspect: aspect))
    }
}

/// Result of one frame.
public struct PipelineOutput: Sendable {
    /// Points for the `TouchPacket` (≤ 10, unique ids).
    public var points: [TouchPointRecord]
    /// Touch decision mode actually used this frame.
    public var mode: InputMode
    /// Detector A was switched off because no reflection was ever found (matte screen).
    public var reflectionAutoDisabled: Bool
    /// Fingertips that survived gating (after confidence, outside and LiDAR filters).
    public var fingertipCount: Int
    public var debug: [TrackDebugInfo]
}

/// Per-frame touch pipeline (spec §3 "Xử lý mỗi khung hình" steps 4–5): fingertip candidates →
/// contact point → screen mapping (homography + grid + touch offset) → filters (confidence,
/// outside margin, LiDAR gate) → detector scores → tracker/classifier/filter/prediction →
/// `TouchPointRecord`s. Pure value type: the app runs it inside an actor; the replay tool and
/// tests run it directly.
public struct TouchPipeline: Sendable {
    public private(set) var config: TouchConfig
    public private(set) var calibration: PipelineCalibration?
    public var contactEstimator: any ContactPointEstimating
    public var stereo: any StereoDetector
    /// Whether a laser line is physically present (Settings "Có laser"); also needs `laserEnabled`.
    private var reflection = ReflectionDetector()
    private var availability = ReflectionAvailability()
    private var tracker: TouchTracker
    private var lastT: Double?

    public init(config: TouchConfig = TouchConfig(), calibration: PipelineCalibration? = nil,
                contactEstimator: any ContactPointEstimating = TipContactEstimator(),
                stereo: any StereoDetector = NoStereoDetector()) {
        self.config = config
        self.calibration = calibration
        self.contactEstimator = contactEstimator
        self.stereo = stereo
        tracker = TouchTracker(config: config, mode: .touch, enabledDetectors: EnabledDetectors(reflection: true, laser: config.laserEnabled))
        tracker.setMode(Self.resolveMode(config: config, availability: availability))
        tracker.enabledDetectors = enabledDetectors
    }

    /// Mode resolution (DECISIONS-ios I5): `dwell` → dwell; `touch` → detector scores, A never
    /// auto-disabled; `auto` → detector scores while some detector is usable, dwell otherwise.
    static func resolveMode(config: TouchConfig, availability: ReflectionAvailability) -> InputMode {
        switch config.detectMode {
        case .dwell: return .dwell
        case .touch: return .touch
        case .auto: return (!availability.disabled || config.laserEnabled) ? .touch : .dwell
        }
    }

    private var reflectionActive: Bool {
        switch config.detectMode {
        case .dwell: return false
        case .touch: return true
        case .auto: return !availability.disabled
        }
    }

    private var enabledDetectors: EnabledDetectors {
        EnabledDetectors(reflection: reflectionActive, laser: config.laserEnabled, stereo: false)
    }

    public var mode: InputMode { tracker.mode }
    public var reflectionAutoDisabled: Bool { config.detectMode == .auto && availability.disabled }

    /// Applies a new configuration (from Settings or a Host `config` message).
    public mutating func setConfig(_ c: TouchConfig) {
        let reArm = c.detectMode != config.detectMode
        config = c
        if reArm { availability.reset() }
        tracker.setConfig(c)
        tracker.enabledDetectors = enabledDetectors
        tracker.setMode(Self.resolveMode(config: c, availability: availability))
    }

    /// Installs a new calibration; touches in progress are released and detector A re-armed.
    public mutating func setCalibration(_ cal: PipelineCalibration?) {
        calibration = cal
        availability.reset()
        tracker.releaseAll()
        tracker.enabledDetectors = enabledDetectors
        tracker.setMode(Self.resolveMode(config: config, availability: availability))
    }

    /// Releases everything (pause / calibration overlay shown).
    public mutating func releaseAll() { tracker.releaseAll() }

    /// Forgets all tracks without ups (after a `paused` packet the Host already released all).
    public mutating func reset() { tracker.reset(); lastT = nil }

    /// Maps a candidate to normalized screen coordinates (contact point, homography, grid,
    /// touch-offset table). Nil without calibration.
    public func normalizedPosition(of c: FingertipCandidate) -> Point2? {
        guard let cal = calibration, let n = cal.mapper.toScreen(contactEstimator.contactPoint(for: c)) else { return nil }
        return cal.touchOffset?.apply(n) ?? n
    }

    /// Processes one frame.
    /// - Parameters:
    ///   - timestampUs: capture time on the protocol clock (µs).
    ///   - candidates: fingertips from hand tracking (camera px).
    ///   - luma: the frame's Y plane (needed by detectors A and B).
    ///   - depth: LiDAR sampler, only when LiDAR is enabled and calibrated.
    public mutating func process(timestampUs: UInt64, candidates: [FingertipCandidate],
                                 luma: (any LumaPlane)?, depth: (any DepthSampler)? = nil) -> PipelineOutput {
        let t = Double(timestampUs) / 1_000_000
        let dt = lastT.map { t - $0 } ?? 0
        lastT = t
        guard let cal = calibration else {
            return PipelineOutput(points: [], mode: tracker.mode, reflectionAutoDisabled: reflectionAutoDisabled,
                                  fingertipCount: 0, debug: [])
        }
        let margin = config.outsideMarginFrac
        let gate = LidarGate(maxDistanceMm: config.lidarMaxDistanceMm)
        let useReflection = reflectionActive && tracker.mode == .touch && luma != nil
        let useLaser = config.laserEnabled && tracker.mode == .touch && luma != nil
        var observations: [TrackObservation] = []
        observations.reserveCapacity(candidates.count)
        var measured = false, found = false

        for c in candidates where c.confidence >= config.fingertipMinConfidence {
            let contact = contactEstimator.contactPoint(for: c)
            guard var n = cal.mapper.toScreen(contact) else { continue }
            if let off = cal.touchOffset { n = off.apply(n) }
            // Drop points more than 2 % outside the screen (spec §4.5), clamp the rest.
            guard n.x >= -margin, n.x <= 1 + margin, n.y >= -margin, n.y <= 1 + margin else { continue }
            n = Point2(min(max(n.x, 0), 1), min(max(n.y, 0), 1))
            let depthMm = config.lidarEnabled ? depth?.distanceToScreenMm(atCamera: contact) : nil
            guard gate.accepts(distanceMm: depthMm) else { continue }

            var refl = ReflectionMeasurement.unmeasurable
            if useReflection, let plane = luma {
                refl = reflection.measure(plane, candidate: c)
                if refl != .unmeasurable { measured = true }
                if refl.isFound { found = true }
            }
            var laser: Double?
            if useLaser, let plane = luma {
                let r = max(3, (c.phalanxLengthPx ?? 12) * 0.35)
                laser = LaserDetector.score(plane, at: contact, radiusPx: r, saturationLevel: config.laserSaturationLevel)
            }
            let stereoScore = stereo.score(normalized: n, timestampUs: timestampUs)
            observations.append(TrackObservation(handId: c.handId, finger: c.finger, positionMm: cal.space.toMm(n),
                                                 confidence: c.confidence, reflection: refl, laserScore: laser,
                                                 stereoScore: stereoScore, depthMm: depthMm))
        }

        // Detector A auto-disable (auto mode only) → dwell fallback.
        if config.detectMode == .auto, useReflection {
            let wasDisabled = availability.disabled
            availability.update(dt: dt, fingertipsMeasured: measured, anyFound: found,
                                autoDisableSec: config.reflectionAutoDisableSec)
            if availability.disabled != wasDisabled {
                tracker.enabledDetectors = enabledDetectors
                tracker.setMode(Self.resolveMode(config: config, availability: availability))
            }
        }

        let tracked = tracker.update(observations, t: t)
        let points = tracked.map { p -> TouchPointRecord in
            let n = cal.space.toNormalized(p.positionMm)
            return TouchPointRecord(id: p.id, state: p.state, x: Coordinates.toU16(n.x), y: Coordinates.toU16(n.y),
                                    confidence: UInt8(min(255, max(0, (p.confidence * 255).rounded()))),
                                    hoverMm: p.hoverMm, sizeMm10: Self.defaultContactSizeMm10)
        }
        return PipelineOutput(points: points, mode: tracker.mode, reflectionAutoDisabled: reflectionAutoDisabled,
                              fingertipCount: observations.count, debug: tracker.debugInfo)
    }

    /// Typical adult fingertip contact diameter (12 mm) — the camera cannot measure it.
    public static let defaultContactSizeMm10: UInt16 = 120
}
