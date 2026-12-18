import Foundation

/// How touches are detected (`TouchConfig.detectMode`).
///
/// protocol.md only fixes the default `"auto"`; the value set is decided in
/// ios/DECISIONS-ios.md (I5):
/// - `auto`: detectors (reflection A, laser B, …); falls back to dwell automatically when the
///   reflection detector finds no reflection in its first 10 s and no other detector is on.
/// - `touch`: detectors only, never falls back ("chạm thật").
/// - `dwell`: hold-still-to-click only (mode E, "giữ yên để bấm").
/// Unknown strings decode as `.auto` so a newer Host cannot break an older Sensor.
public enum DetectMode: String, Sendable, Codable, CaseIterable {
    case auto
    case touch
    case dwell

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DetectMode(rawValue: raw) ?? .auto
    }
}

/// Every tunable parameter of the Sensor/Host touch system (spec §10.3.4, protocol.md §6).
///
/// Defaults are byte-for-byte the values of `protocol/test-vectors/touch_config_defaults.json`
/// (checked by `TouchConfigTests`). JSON keys are the camelCase property names. Decoding is
/// lenient: missing keys take their default and unknown keys are ignored.
public struct TouchConfig: Sendable, Hashable, Codable {
    // Sensitivity & mode
    public var sensitivity: Double = 0.5
    public var detectMode: DetectMode = .auto
    public var laserEnabled: Bool = false
    public var lidarEnabled: Bool = false
    public var fastMode: Bool = false
    // Classifier (spec §4.4)
    public var touchDownScore: Double = 0.6
    public var touchUpScore: Double = 0.4
    public var confirmFrames: Int = 2
    public var weightReflection: Double = 0.7
    public var weightLaser: Double = 1.0
    public var weightStereo: Double = 1.0
    // Detector A (reflection)
    public var reflectionTouchGapPx: Double = 4.0
    public var reflectionReleaseGapPx: Double = 8.0
    public var reflectionAutoDisableSec: Double = 10.0
    // Detector B (laser)
    public var laserSaturationLevel: Int = 240
    // Detector E (dwell)
    public var dwellRadiusMm: Double = 8.0
    public var dwellClickMs: Int = 600
    public var dwellDragMs: Int = 600
    // Hand tracking
    public var fingertipMinConfidence: Double = 0.3
    public var roiExpandFrac: Double = 0.08
    // Tracker (spec §4.5)
    public var lostTrackExtrapolateMs: Int = 100
    public var matchGateMm: Double = 80.0
    public var matchGateRefDtMs: Double = 16.7
    public var touchSlopMm: Double = 4.0
    public var palmMaxFingertips: Int = 3
    public var outsideMarginFrac: Double = 0.02
    // Filter & prediction (spec §4.6)
    public var oneEuroMinCutoff: Double = 1.0
    public var oneEuroBeta: Double = 0.007
    public var oneEuroDCutoff: Double = 1.0
    public var predictionEnabled: Bool = true
    public var predictionMs: Double = 8.0
    // LiDAR (detector D)
    public var lidarMaxDistanceMm: Double = 250.0
    // Transport
    public var upRepeatPackets: Int = 3
    public var heartbeatHz: Double = 10.0
    // Host-side keys (kept so the Sensor can round-trip the whole object)
    public var hostReleaseTimeoutMs: Int = 250
    public var hostReupdateMs: Int = 16
    public var hoverMovesCursor: Bool = false
    public var macRightClickHoldMs: Int = 600
    public var macPinchThreshold: Double = 0.15
    // Auto-framing / auto-recalibration (docs/AUTOFRAME.md)
    public var autoframeEnabled: Bool = true
    public var autoframeMaxZoom: Double = 2.0
    public var autoframeSafeMargin: Double = 0.03
    public var autoframeMinCoverage: Double = 0.25
    public var autoframeMinSharpness: Double = 40.0
    public var autoRecalibrateEnabled: Bool = true
    public var driftThresholdPx: Double = 4.0
    public var driftCheckIntervalSec: Double = 2.0
    // Calibration acceptance (spec §4.1)
    public var calibMaxRmsPx: Double = 2.0
    public var calibMinDots: Int = 20
    public var calibRansacThresholdPx: Double = 3.0

    public init() {}

    public enum CodingKeys: String, CodingKey, CaseIterable {
        case sensitivity, detectMode, laserEnabled, lidarEnabled, fastMode
        case touchDownScore, touchUpScore, confirmFrames, weightReflection, weightLaser, weightStereo
        case reflectionTouchGapPx, reflectionReleaseGapPx, reflectionAutoDisableSec
        case laserSaturationLevel
        case dwellRadiusMm, dwellClickMs, dwellDragMs
        case fingertipMinConfidence, roiExpandFrac
        case lostTrackExtrapolateMs, matchGateMm, matchGateRefDtMs, touchSlopMm, palmMaxFingertips, outsideMarginFrac
        case oneEuroMinCutoff, oneEuroBeta, oneEuroDCutoff, predictionEnabled, predictionMs
        case lidarMaxDistanceMm
        case upRepeatPackets, heartbeatHz
        case hostReleaseTimeoutMs, hostReupdateMs, hoverMovesCursor, macRightClickHoldMs, macPinchThreshold
        case autoframeEnabled, autoframeMaxZoom, autoframeSafeMargin, autoframeMinCoverage, autoframeMinSharpness
        case autoRecalibrateEnabled, driftThresholdPx, driftCheckIntervalSec
        case calibMaxRmsPx, calibMinDots, calibRansacThresholdPx
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TouchConfig()
        func dbl(_ k: CodingKeys, _ def: Double) throws -> Double {
            if let v = try? c.decodeIfPresent(Double.self, forKey: k) { return v }
            return def
        }
        func int(_ k: CodingKeys, _ def: Int) throws -> Int {
            if let v = try? c.decodeIfPresent(Int.self, forKey: k) { return v }
            if let v = try? c.decodeIfPresent(Double.self, forKey: k), v.isFinite { return Int(v.rounded()) }
            return def
        }
        func bool(_ k: CodingKeys, _ def: Bool) throws -> Bool {
            if let v = try? c.decodeIfPresent(Bool.self, forKey: k) { return v }
            return def
        }
        sensitivity = try dbl(.sensitivity, d.sensitivity)
        detectMode = (try? c.decodeIfPresent(DetectMode.self, forKey: .detectMode)) ?? d.detectMode
        laserEnabled = try bool(.laserEnabled, d.laserEnabled)
        lidarEnabled = try bool(.lidarEnabled, d.lidarEnabled)
        fastMode = try bool(.fastMode, d.fastMode)
        touchDownScore = try dbl(.touchDownScore, d.touchDownScore)
        touchUpScore = try dbl(.touchUpScore, d.touchUpScore)
        confirmFrames = try int(.confirmFrames, d.confirmFrames)
        weightReflection = try dbl(.weightReflection, d.weightReflection)
        weightLaser = try dbl(.weightLaser, d.weightLaser)
        weightStereo = try dbl(.weightStereo, d.weightStereo)
        reflectionTouchGapPx = try dbl(.reflectionTouchGapPx, d.reflectionTouchGapPx)
        reflectionReleaseGapPx = try dbl(.reflectionReleaseGapPx, d.reflectionReleaseGapPx)
        reflectionAutoDisableSec = try dbl(.reflectionAutoDisableSec, d.reflectionAutoDisableSec)
        laserSaturationLevel = try int(.laserSaturationLevel, d.laserSaturationLevel)
        dwellRadiusMm = try dbl(.dwellRadiusMm, d.dwellRadiusMm)
        dwellClickMs = try int(.dwellClickMs, d.dwellClickMs)
        dwellDragMs = try int(.dwellDragMs, d.dwellDragMs)
        fingertipMinConfidence = try dbl(.fingertipMinConfidence, d.fingertipMinConfidence)
        roiExpandFrac = try dbl(.roiExpandFrac, d.roiExpandFrac)
        lostTrackExtrapolateMs = try int(.lostTrackExtrapolateMs, d.lostTrackExtrapolateMs)
        matchGateMm = try dbl(.matchGateMm, d.matchGateMm)
        matchGateRefDtMs = try dbl(.matchGateRefDtMs, d.matchGateRefDtMs)
        touchSlopMm = try dbl(.touchSlopMm, d.touchSlopMm)
        palmMaxFingertips = try int(.palmMaxFingertips, d.palmMaxFingertips)
        outsideMarginFrac = try dbl(.outsideMarginFrac, d.outsideMarginFrac)
        oneEuroMinCutoff = try dbl(.oneEuroMinCutoff, d.oneEuroMinCutoff)
        oneEuroBeta = try dbl(.oneEuroBeta, d.oneEuroBeta)
        oneEuroDCutoff = try dbl(.oneEuroDCutoff, d.oneEuroDCutoff)
        predictionEnabled = try bool(.predictionEnabled, d.predictionEnabled)
        predictionMs = try dbl(.predictionMs, d.predictionMs)
        lidarMaxDistanceMm = try dbl(.lidarMaxDistanceMm, d.lidarMaxDistanceMm)
        upRepeatPackets = try int(.upRepeatPackets, d.upRepeatPackets)
        heartbeatHz = try dbl(.heartbeatHz, d.heartbeatHz)
        hostReleaseTimeoutMs = try int(.hostReleaseTimeoutMs, d.hostReleaseTimeoutMs)
        hostReupdateMs = try int(.hostReupdateMs, d.hostReupdateMs)
        hoverMovesCursor = try bool(.hoverMovesCursor, d.hoverMovesCursor)
        macRightClickHoldMs = try int(.macRightClickHoldMs, d.macRightClickHoldMs)
        macPinchThreshold = try dbl(.macPinchThreshold, d.macPinchThreshold)
        autoframeEnabled = try bool(.autoframeEnabled, d.autoframeEnabled)
        autoframeMaxZoom = try dbl(.autoframeMaxZoom, d.autoframeMaxZoom)
        autoframeSafeMargin = try dbl(.autoframeSafeMargin, d.autoframeSafeMargin)
        autoframeMinCoverage = try dbl(.autoframeMinCoverage, d.autoframeMinCoverage)
        autoframeMinSharpness = try dbl(.autoframeMinSharpness, d.autoframeMinSharpness)
        autoRecalibrateEnabled = try bool(.autoRecalibrateEnabled, d.autoRecalibrateEnabled)
        driftThresholdPx = try dbl(.driftThresholdPx, d.driftThresholdPx)
        driftCheckIntervalSec = try dbl(.driftCheckIntervalSec, d.driftCheckIntervalSec)
        calibMaxRmsPx = try dbl(.calibMaxRmsPx, d.calibMaxRmsPx)
        calibMinDots = try int(.calibMinDots, d.calibMinDots)
        calibRansacThresholdPx = try dbl(.calibRansacThresholdPx, d.calibRansacThresholdPx)
    }

    // MARK: Derived values

    /// DECISIONS P11: `touchDownScore − (sensitivity − 0.5) × 0.2`.
    public var effectiveTouchDownScore: Double { touchDownScore - (clampedSensitivity - 0.5) * 0.2 }

    /// DECISIONS P11: `touchUpScore − (sensitivity − 0.5) × 0.2`.
    public var effectiveTouchUpScore: Double { touchUpScore - (clampedSensitivity - 0.5) * 0.2 }

    private var clampedSensitivity: Double { min(max(sensitivity, 0), 1) }

    // MARK: Partial updates (`config` message)

    /// Returns a copy with the members of `patch` applied; keys absent from `patch` keep their
    /// current value, unknown keys are ignored (protocol.md §4 `config`).
    public func merged(with patch: [String: JSONValue]) -> TouchConfig {
        guard !patch.isEmpty,
              case .object(var current)? = try? JSONValue.decodeFrom(JSONEncoder().encode(self)) else { return self }
        for (k, v) in patch where CodingKeys(stringValue: k) != nil { current[k] = v }
        guard let data = try? JSONEncoder().encode(JSONValue.object(current)),
              let merged = try? JSONDecoder().decode(TouchConfig.self, from: data) else { return self }
        return merged
    }

    /// The whole configuration as a JSON object (used to send a full `config`).
    public func jsonObject() -> [String: JSONValue] {
        (try? JSONValue.decodeFrom(JSONEncoder().encode(self)))?.objectValue ?? [:]
    }
}

extension JSONValue {
    /// Decodes a JSON document into a `JSONValue`.
    public static func decodeFrom(_ data: Data) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: data)
    }
}
