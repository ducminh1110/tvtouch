import Foundation
import CalibrationKit
import TVTouchProtocol

/// How touches are decided.
public enum InputMode: String, Sendable, Codable {
    /// Detector scores (A/B/C) decide down/up.
    case touch
    /// Dwell clicking (detector E).
    case dwell
}

/// One fingertip after mapping to the screen, ready for tracking.
public struct TrackObservation: Sendable, Hashable {
    public var handId: Int
    public var finger: FingerKind
    /// Position on the TV in millimetres (origin top-left).
    public var positionMm: Point2
    public var confidence: Double
    public var reflection: ReflectionMeasurement
    public var laserScore: Double?
    public var stereoScore: Double?
    /// LiDAR distance to the screen plane, if known.
    public var depthMm: Double?

    public init(handId: Int, finger: FingerKind, positionMm: Point2, confidence: Double,
                reflection: ReflectionMeasurement = .unmeasurable, laserScore: Double? = nil,
                stereoScore: Double? = nil, depthMm: Double? = nil) {
        self.handId = handId
        self.finger = finger
        self.positionMm = positionMm
        self.confidence = confidence
        self.reflection = reflection
        self.laserScore = laserScore
        self.stereoScore = stereoScore
        self.depthMm = depthMm
    }
}

/// A point to put in the next `TouchPacket` (position still in mm).
public struct TrackedPoint: Sendable, Hashable {
    public var id: UInt8
    public var state: TouchPointState
    public var positionMm: Point2
    public var confidence: Double
    public var hoverMm: UInt8
    /// Internal track key (debug overlay / replay).
    public var trackKey: Int
    public var finger: FingerKind
}

/// Per-track debug snapshot for the overlay.
public struct TrackDebugInfo: Sendable, Hashable {
    public var trackKey: Int
    public var wireId: UInt8?
    public var finger: FingerKind
    public var positionMm: Point2
    public var score: Double?
    public var reflectionGapPx: Double?
    public var touching: Bool
    public var lost: Bool
}

/// Touch state machine, stable IDs and smoothing (spec §4.5, §4.6). Value type; owned by the
/// pipeline actor. All distances in mm on the screen, times in seconds.
public struct TouchTracker: Sendable {
    enum Phase: Sendable, Hashable {
        /// Not touching (hovering or idle finger).
        case idle
        /// Touching: `downMm` is where the press landed; `slopExceeded` once moved > slop.
        case touching(downMm: Point2, slopExceeded: Bool)
        /// Sending `up` at `atMm`, `remaining` more packets.
        case releasing(atMm: Point2, remaining: Int)
    }

    struct Track: Sendable {
        let key: Int
        var wireId: UInt8?
        var handId: Int
        var finger: FingerKind
        var rawMm: Point2
        var outputMm: Point2
        var lastSeenT: Double
        var filter: OneEuroFilter2D
        var reflection = ReflectionHysteresis()
        var classifier = TouchClassifier()
        var dwell: DwellClicker
        var phase: Phase = .idle
        var confidence: Double
        var hoverMm: UInt8 = TouchPointRecord.hoverUnknown
        var lost = false
        /// Remove once `releasing` finishes (track lost).
        var dying = false
        var lastScore: Double?
        var lastGap: Double?
        /// The `down` of the current press has been put in a packet.
        var downSent = false

        var isTouching: Bool { if case .touching = phase { return true } else { return false } }
        var isReleasing: Bool { if case .releasing = phase { return true } else { return false } }
    }

    public private(set) var config: TouchConfig
    public private(set) var mode: InputMode
    public var enabledDetectors: EnabledDetectors
    private var tracks: [Track] = []
    private var nextKey = 0
    private var lastFrameT: Double?
    private var combiner: ScoreCombiner
    private var predictor: VelocityPredictor

    public init(config: TouchConfig = TouchConfig(), mode: InputMode = .touch,
                enabledDetectors: EnabledDetectors = EnabledDetectors(reflection: true, laser: false)) {
        self.config = config
        self.mode = mode
        self.enabledDetectors = enabledDetectors
        combiner = ScoreCombiner(config: config)
        predictor = VelocityPredictor(enabled: config.predictionEnabled, lookaheadMs: config.predictionMs)
    }

    /// Applies new parameters (filters of existing tracks are kept).
    public mutating func setConfig(_ c: TouchConfig) {
        config = c
        combiner = ScoreCombiner(config: c)
        predictor = VelocityPredictor(enabled: c.predictionEnabled, lookaheadMs: c.predictionMs)
        for i in tracks.indices {
            tracks[i].filter.x.minCutoff = c.oneEuroMinCutoff
            tracks[i].filter.y.minCutoff = c.oneEuroMinCutoff
            tracks[i].filter.x.beta = c.oneEuroBeta
            tracks[i].filter.y.beta = c.oneEuroBeta
            tracks[i].filter.x.dCutoff = c.oneEuroDCutoff
            tracks[i].filter.y.dCutoff = c.oneEuroDCutoff
            tracks[i].dwell.radiusMm = c.dwellRadiusMm
            tracks[i].dwell.clickSec = Double(c.dwellClickMs) / 1000
            tracks[i].dwell.dragSec = Double(c.dwellDragMs) / 1000
        }
    }

    /// Switches between touch and dwell; touching points are released.
    public mutating func setMode(_ m: InputMode) {
        guard m != mode else { return }
        mode = m
        for i in tracks.indices {
            var tr = tracks[i]
            if case .touching = tr.phase { release(&tr) }
            tr.classifier.reset()
            tr.reflection.reset()
            tr.dwell.reset()
            tracks[i] = tr
        }
    }

    /// Releases every touch (pause, recalibration).
    public mutating func releaseAll() {
        for i in tracks.indices {
            var tr = tracks[i]
            if case .touching = tr.phase { release(&tr); tracks[i] = tr }
        }
    }

    /// Drops all state without sending ups (after a pause packet the Host has released all).
    public mutating func reset() {
        tracks.removeAll()
        lastFrameT = nil
    }

    /// Number of live tracks (tests / debug).
    public var trackCount: Int { tracks.count }

    public var debugInfo: [TrackDebugInfo] {
        tracks.map { TrackDebugInfo(trackKey: $0.key, wireId: $0.wireId, finger: $0.finger, positionMm: $0.outputMm,
                                    score: $0.lastScore, reflectionGapPx: $0.lastGap, touching: $0.isTouching, lost: $0.lost) }
    }

    private func makeFilter() -> OneEuroFilter2D {
        OneEuroFilter2D(minCutoff: config.oneEuroMinCutoff, beta: config.oneEuroBeta, dCutoff: config.oneEuroDCutoff)
    }

    private func release(_ tr: inout Track) {
        tr.phase = .releasing(atMm: tr.outputMm, remaining: max(1, config.upRepeatPackets))
        tr.classifier.reset()
        tr.reflection.reset()
    }

    // MARK: Palm rejection

    /// Removes whole hands with more than `palmMaxFingertips` tips close to the screen, and
    /// tips with no hand context are kept. "Close" = reflection gap below the release gap,
    /// laser score ≥ 0.5 or LiDAR distance ≤ 15 mm.
    public static func rejectPalms(_ obs: [TrackObservation], config: TouchConfig) -> [TrackObservation] {
        var near: [Int: Int] = [:]
        for o in obs {
            var isNear = false
            if let g = o.reflection.gapPx, g < config.reflectionReleaseGapPx { isNear = true }
            if let l = o.laserScore, l >= 0.5 { isNear = true }
            if let d = o.depthMm, d <= 15 { isNear = true }
            if isNear { near[o.handId, default: 0] += 1 }
        }
        let rejected = Set(near.filter { $0.value > config.palmMaxFingertips }.map(\.key))
        return rejected.isEmpty ? obs : obs.filter { !rejected.contains($0.handId) }
    }

    // MARK: Frame update

    /// Processes one frame of observations at time `t` (seconds) and returns the points to send.
    public mutating func update(_ input: [TrackObservation], t: Double) -> [TrackedPoint] {
        let frameDt = lastFrameT.map { max(0, t - $0) } ?? (config.matchGateRefDtMs / 1000)
        lastFrameT = t
        var obs = Self.rejectPalms(input, config: config)
        if mode == .dwell { obs = obs.filter { $0.finger.isPointer } }

        // 1. Association (Hungarian, gated).
        let candidates = tracks.indices.filter { !tracks[$0].dying }
        var matchedObs = [Int?](repeating: nil, count: tracks.count)
        var obsUsed = [Bool](repeating: false, count: obs.count)
        if !candidates.isEmpty, !obs.isEmpty {
            let lostSec = Double(config.lostTrackExtrapolateMs) / 1000
            var cost = [[Double]](repeating: [Double](repeating: .infinity, count: obs.count), count: candidates.count)
            for (r, ti) in candidates.enumerated() {
                let tr = tracks[ti]
                let dt = min(max(t - tr.lastSeenT, 1e-3), lostSec + frameDt)
                let predicted = tr.rawMm + tr.filter.velocity * dt
                let gate = config.matchGateMm * max(dt * 1000 / config.matchGateRefDtMs, 1)
                for (c, o) in obs.enumerated() {
                    let d = predicted.distance(to: o.positionMm)
                    guard d <= gate else { continue }
                    cost[r][c] = d + (o.finger == tr.finger ? 0 : 15)
                }
            }
            let assignment = Hungarian.solve(cost)
            for (r, c) in assignment.enumerated() where c >= 0 {
                matchedObs[candidates[r]] = c
                obsUsed[c] = true
            }
        }

        // 2. Update matched tracks, handle lost ones.
        var keep = [Bool](repeating: true, count: tracks.count)
        for i in tracks.indices {
            var tr = tracks[i]
            if let c = matchedObs[i] {
                updateMatched(&tr, with: obs[c], t: t)
            } else if !updateLost(&tr, t: t) {
                keep[i] = false
            }
            tracks[i] = tr
        }
        // 3. New tracks.
        for (c, o) in obs.enumerated() where !obsUsed[c] {
            var tr = Track(key: nextKey, handId: o.handId, finger: o.finger, rawMm: o.positionMm, outputMm: o.positionMm,
                           lastSeenT: t, filter: makeFilter(), dwell: DwellClicker(config: config), confidence: o.confidence)
            nextKey += 1
            tr.filter.reset(to: o.positionMm, t: t)
            updateMatched(&tr, with: o, t: t, isNew: true)
            tracks.append(tr)
            keep.append(true)
        }
        var compact: [Track] = []
        compact.reserveCapacity(tracks.count)
        for (i, tr) in tracks.enumerated() where keep[i] { compact.append(tr) }
        tracks = compact

        return emit()
    }

    private func updateMatched(_ tr: inout Track, with o: TrackObservation, t: Double, isNew: Bool = false) {
        tr.lost = false
        tr.handId = o.handId
        tr.confidence = o.confidence
        tr.rawMm = o.positionMm
        tr.hoverMm = LidarGate.hoverByte(distanceMm: o.depthMm)
        let wasT = tr.lastSeenT
        tr.lastSeenT = t
        tr.lastGap = o.reflection.gapPx

        switch mode {
        case .touch:
            var scores = DetectorScores(laser: o.laserScore, stereo: o.stereoScore)
            scores.reflection = tr.reflection.score(o.reflection, touchGapPx: config.reflectionTouchGapPx,
                                                    releaseGapPx: config.reflectionReleaseGapPx)
            let s = combiner.combine(scores, enabled: enabledDetectors)
            tr.lastScore = s
            let wants = tr.classifier.update(score: s, downThreshold: config.effectiveTouchDownScore,
                                             upThreshold: config.effectiveTouchUpScore, confirmFrames: config.confirmFrames)
            applyTouchDecision(&tr, wantsTouch: wants, downAt: o.positionMm, t: t, isNew: isNew, prevT: wasT)
        case .dwell:
            tr.lastScore = nil
            let ev = tr.dwell.update(position: o.positionMm, t: t)
            switch ev {
            case .hover:
                applyTouchDecision(&tr, wantsTouch: false, downAt: o.positionMm, t: t, isNew: isNew, prevT: wasT)
            case .down(let at):
                applyTouchDecision(&tr, wantsTouch: true, downAt: at, t: t, isNew: isNew, prevT: wasT)
            case .hold:
                applyTouchDecision(&tr, wantsTouch: true, downAt: o.positionMm, t: t, isNew: isNew, prevT: wasT)
            case .up:
                applyTouchDecision(&tr, wantsTouch: false, downAt: o.positionMm, t: t, isNew: isNew, prevT: wasT)
            }
        }
    }

    private func applyTouchDecision(_ tr: inout Track, wantsTouch: Bool, downAt: Point2, t: Double,
                                             isNew: Bool, prevT: Double) {
        switch tr.phase {
        case .idle:
            if wantsTouch {
                // Down frame: no smoothing (spec §4.6).
                tr.filter.reset(to: downAt, t: t)
                tr.outputMm = downAt
                tr.phase = .touching(downMm: downAt, slopExceeded: false)
            } else {
                tr.outputMm = isNew ? tr.rawMm : tr.filter.filter(tr.rawMm, t: t)
            }
        case .touching(let downMm, var slop):
            if !wantsTouch {
                release(&tr)
                return
            }
            let filtered = tr.filter.filter(tr.rawMm, t: t)
            if !slop, filtered.distance(to: downMm) > config.touchSlopMm { slop = true }
            tr.outputMm = slop ? predictor.predict(position: filtered, velocity: tr.filter.velocity) : downMm
            tr.phase = .touching(downMm: downMm, slopExceeded: slop)
        case .releasing:
            // Keep following the finger, but no new press until all ups are out.
            _ = tr.filter.filter(tr.rawMm, t: t)
        }
    }

    /// Returns false when the track must be removed now.
    private func updateLost(_ tr: inout Track, t: Double) -> Bool {
        tr.lost = true
        let lostSec = Double(config.lostTrackExtrapolateMs) / 1000
        let since = t - tr.lastSeenT
        switch tr.phase {
        case .touching(let downMm, let slop):
            if since <= lostSec {
                // Extrapolate by velocity (spec §4.5).
                if slop {
                    let v = tr.filter.velocity
                    let speed = v.length
                    let vv = speed > 4000 ? v * (4000 / speed) : v
                    tr.outputMm = (tr.filter.x.xPrev.map { Point2($0, tr.filter.y.xPrev ?? 0) } ?? tr.outputMm) + vv * since
                } else {
                    tr.outputMm = downMm
                }
                return true
            }
            // Up at the last position before extrapolation would be ideal; the last output is
            // what the Host currently holds, so release there.
            release(&tr)
            tr.dying = true
            return true
        case .releasing:
            tr.dying = true
            return true
        case .idle:
            return since <= lostSec
        }
    }

    // MARK: Output

    private mutating func emit() -> [TrackedPoint] {
        // Decide each track's output state.
        var states = [TouchPointState?](repeating: nil, count: tracks.count)
        for (i, tr) in tracks.enumerated() {
            switch tr.phase {
            case .touching:
                states[i] = tr.downSent && tr.wireId != nil ? .move : .down
            case .releasing:
                states[i] = .up
            case .idle:
                if !tr.lost, tr.finger.isPointer { states[i] = .hover }
            }
        }
        // Release wire IDs of tracks with nothing to send.
        for i in tracks.indices where states[i] == nil { tracks[i].wireId = nil }
        // Assign lowest free IDs, touching/up first, then hover.
        var used = Set(tracks.compactMap(\.wireId))
        let order = tracks.indices.sorted { a, b in
            let pa = priority(states[a]), pb = priority(states[b])
            return pa != pb ? pa < pb : tracks[a].key < tracks[b].key
        }
        for i in order where states[i] != nil && tracks[i].wireId == nil {
            guard let free = (0..<10).first(where: { !used.contains(UInt8($0)) }) else {
                states[i] = nil
                continue
            }
            tracks[i].wireId = UInt8(free)
            used.insert(UInt8(free))
            if states[i] == .move { states[i] = .down }
        }
        var out: [TrackedPoint] = []
        out.reserveCapacity(10)
        for i in order {
            guard let st = states[i], let id = tracks[i].wireId else { continue }
            let tr = tracks[i]
            out.append(TrackedPoint(id: id, state: st, positionMm: tr.outputMm, confidence: tr.confidence,
                                    hoverMm: st == .hover ? tr.hoverMm : 0, trackKey: tr.key, finger: tr.finger))
            if st == .down || st == .move { tracks[i].downSent = true }
            if out.count == 10 { break }
        }
        // Advance release counters; finish dying tracks.
        var keep = [Bool](repeating: true, count: tracks.count)
        for i in tracks.indices {
            if !tracks[i].isTouching { tracks[i].downSent = false }
            if case .releasing(let at, let remaining) = tracks[i].phase {
                if remaining <= 1 {
                    tracks[i].phase = .idle
                    if tracks[i].dying { keep[i] = false }
                } else {
                    tracks[i].phase = .releasing(atMm: at, remaining: remaining - 1)
                }
            }
        }
        if keep.contains(false) {
            tracks = tracks.enumerated().filter { keep[$0.offset] }.map(\.element)
        }
        return out
    }

    private func priority(_ s: TouchPointState?) -> Int {
        switch s {
        case .down?, .move?: return 0
        case .up?: return 1
        case .hover?: return 2
        case nil: return 3
        }
    }
}
