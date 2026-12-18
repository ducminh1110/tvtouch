import Foundation
import CalibrationKit
import TouchEngine
import TVTouchProtocol
import HandTracking

/// One line of `hands.jsonl`.
public struct HandsLine: Codable, Sendable {
    public var frame: Int
    public var timestampUs: UInt64
    public var candidates: [FingertipCandidate]
}

/// One line of `labels.jsonl`: ground truth touch state per frame (normalized position when touching).
public struct LabelLine: Codable, Sendable {
    public var frame: Int
    public var touching: [Point2]
}

/// Replay metrics (spec §9.1).
public struct ReplayMetrics: Codable, Sendable, Equatable {
    public var frames: Int
    public var touchesTruth: Int
    public var touchesDetected: Int
    public var precision: Double
    public var recall: Double
    public var ghostTouches: Int
    public var positionErrorMeanMm: Double
    public var positionErrorP95Mm: Double

    /// True when worse than `baseline` by more than `tolerance` (relative, 2 %).
    public func isWorse(than b: ReplayMetrics, tolerance: Double = 0.02) -> Bool {
        precision < b.precision * (1 - tolerance) || recall < b.recall * (1 - tolerance)
            || ghostTouches > b.ghostTouches
            || positionErrorMeanMm > b.positionErrorMeanMm * (1 + tolerance) + 0.05
            || positionErrorP95Mm > b.positionErrorP95Mm * (1 + tolerance) + 0.05
    }
}

public enum ReplayError: Error, CustomStringConvertible {
    case missing(String), badCalibration
    public var description: String {
        switch self {
        case .missing(let f): return "missing \(f)"
        case .badCalibration: return "calibration.json is not a valid profile"
        }
    }
}

/// Session directory layout: `frames/NNNNNN.pgm`, `hands.jsonl`, `calibration.json`, optional `labels.jsonl`.
public enum ReplaySession {
    static func lines<T: Decodable>(_ url: URL, as: T.Type) throws -> [T] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw ReplayError.missing(url.lastPathComponent) }
        return try text.split(separator: "\n").map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) }
    }

    static func writeLines<T: Encodable>(_ items: [T], to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        let text = try items.map { String(decoding: try enc.encode($0), as: UTF8.self) }.joined(separator: "\n") + "\n"
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Runs the session through `TouchPipeline` and scores touch-downs against labels.
    public static func run(directory dir: URL, config: TouchConfig = TouchConfig()) throws -> ReplayMetrics {
        guard let calData = try? Data(contentsOf: dir.appendingPathComponent("calibration.json")) else { throw ReplayError.missing("calibration.json") }
        guard let profile = CalibrationStore.decode(calData), let cal = PipelineCalibration(profile: profile) else { throw ReplayError.badCalibration }
        let hands = try lines(dir.appendingPathComponent("hands.jsonl"), as: HandsLine.self)
        let labels = (try? lines(dir.appendingPathComponent("labels.jsonl"), as: LabelLine.self)) ?? []
        let labelByFrame = Dictionary(labels.map { ($0.frame, $0.touching) }, uniquingKeysWith: { a, _ in a })
        var pipe = TouchPipeline(config: config, calibration: cal, contactEstimator: ContactPointEstimator(fraction: 0))

        var detectedDowns: [(frame: Int, pos: Point2)] = []
        for h in hands {
            let url = dir.appendingPathComponent(String(format: "frames/%06d.pgm", h.frame))
            let img = (try? Data(contentsOf: url)).flatMap { try? GrayImage(pgm: $0) }
            let out = pipe.process(timestampUs: h.timestampUs, candidates: h.candidates, luma: img)
            for p in out.points where p.state == .down {
                detectedDowns.append((h.frame, Point2(Coordinates.fromU16(p.x), Coordinates.fromU16(p.y))))
            }
        }
        // Ground-truth touch episodes: maximal runs of frames with a touching label.
        var episodes: [(start: Int, end: Int, pos: Point2)] = []
        let frames = hands.map(\.frame).sorted()
        var current: (Int, Int, Point2)?
        for f in frames {
            if let p = labelByFrame[f]?.first {
                if let c = current { current = (c.0, f, c.2) } else { current = (f, f, p) }
            } else if let c = current { episodes.append(c); current = nil }
        }
        if let c = current { episodes.append(c) }

        var matched = Set<Int>()
        var errors: [Double] = []
        var ghosts = 0
        for d in detectedDowns {
            if let i = episodes.indices.first(where: { !matched.contains($0) && d.frame >= episodes[$0].start - 3 && d.frame <= episodes[$0].end + 3 }) {
                matched.insert(i)
                errors.append(cal.space.toMm(d.pos).distance(to: cal.space.toMm(episodes[i].pos)))
            } else {
                ghosts += 1
            }
        }
        errors.sort()
        let tp = Double(matched.count)
        return ReplayMetrics(frames: hands.count, touchesTruth: episodes.count, touchesDetected: detectedDowns.count,
                             precision: detectedDowns.isEmpty ? 1 : tp / Double(detectedDowns.count),
                             recall: episodes.isEmpty ? 1 : tp / Double(episodes.count), ghostTouches: ghosts,
                             positionErrorMeanMm: errors.isEmpty ? 0 : errors.reduce(0, +) / Double(errors.count),
                             positionErrorP95Mm: errors.isEmpty ? 0 : errors[min(errors.count - 1, Int(Double(errors.count) * 0.95))])
    }

    /// Writes a synthetic glossy-screen session with `taps` taps (approach, touch, lift) and labels.
    public static func synthesize(to dir: URL, taps: Int = 8, seed: UInt64 = 1) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir.appendingPathComponent("frames"), withIntermediateDirectories: true)
        let quad = Quad(topLeft: Point2(60, 40), topRight: Point2(590, 30), bottomRight: Point2(610, 330), bottomLeft: Point2(40, 320))
        let screen = [Point2(0, 0), Point2(1920, 0), Point2(1920, 1080), Point2(0, 1080)]
        guard let h = Homography.dlt(from: screen, to: quad.corners), let mapper = ScreenMapper(screenToCamera: h, displayWidthPx: 1920, displayHeightPx: 1080) else { throw ReplayError.badCalibration }
        let scene = SyntheticCameraScene(screenQuad: quad)
        let profile = CalibrationProfile(hostId: "synthetic", displayId: "synthetic", displayWidthPx: 1920, displayHeightPx: 1080,
                                         diagonalInch: 55, cameraWidth: 640, cameraHeight: 360, orientation: "landscapeRight",
                                         videoRotationAngle: 0, optics: OpticsSnapshot(lens: .ultraWide, zoomFactor: 1),
                                         screenToCamera: h, correctionGrid: nil, touchOffset: nil, screenQuad: quad, rmsPx: 0,
                                         dotsFound: 24, dotsTotal: 24, referenceThumbnail: GrayImage(width: 8, height: 8),
                                         referenceThumbnailScale: 8, referenceBorderMean: 0)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(profile).write(to: dir.appendingPathComponent("calibration.json"))

        var rng = SeededGenerator(seed: seed)
        let gaps: [Double] = [26, 22, 18, 14, 10, 7, 4, 2, 0, 0, 0, 0, 0, 0, 0, 0, 3, 7, 11, 15, 19, 23, 26, 26, 26, 26]
        var hands: [HandsLine] = []
        var labels: [LabelLine] = []
        var frame = 0
        for _ in 0..<taps {
            let target = Point2(Double.random(in: 0.15...0.85, using: &rng), Double.random(in: 0.2...0.85, using: &rng))
            guard let tip = mapper.toCamera(target) else { continue }
            for g in gaps {
                let jitter = Point2(Double.random(in: -0.4...0.4, using: &rng), Double.random(in: -0.4...0.4, using: &rng))
                let f = SyntheticFinger(tip: tip, reflectionGapPx: g)
                try scene.render(fingers: [f], seed: UInt64(frame)).pgmData()
                    .write(to: dir.appendingPathComponent(String(format: "frames/%06d.pgm", frame)))
                hands.append(HandsLine(frame: frame, timestampUs: UInt64(frame) * 16_667,
                                       candidates: [FingertipCandidate(handId: 0, finger: .index, tipPx: tip + jitter, dipPx: f.dip, confidence: 0.85)]))
                labels.append(LabelLine(frame: frame, touching: g <= 0.5 ? [target] : []))
                frame += 1
            }
            // Hand leaves the view between taps.
            for _ in 0..<10 {
                hands.append(HandsLine(frame: frame, timestampUs: UInt64(frame) * 16_667, candidates: []))
                labels.append(LabelLine(frame: frame, touching: []))
                frame += 1
            }
        }
        try writeLines(hands, to: dir.appendingPathComponent("hands.jsonl"))
        try writeLines(labels, to: dir.appendingPathComponent("labels.jsonl"))
    }
}
