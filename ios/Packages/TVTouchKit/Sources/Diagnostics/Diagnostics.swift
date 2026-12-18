import Foundation
import TVTouchProtocol
import TouchEngine

/// Structured JSON-lines logger with size rotation (10 MB × 5 files, spec §7.4). Never log
/// images or secrets: values under keys that look secret are redacted.
public final class JSONLogger: @unchecked Sendable {
    public let directory: URL
    public let maxBytes: Int
    public let maxFiles: Int
    private let lock = NSLock()
    private let clock: any MonotonicClock

    public static let redactedKeys: Set<String> = ["secret", "key", "token", "code", "password", "nonce", "psk"]

    public init(directory: URL, maxBytes: Int = 10 * 1024 * 1024, maxFiles: Int = 5, clock: any MonotonicClock = SystemMonotonicClock()) {
        self.directory = directory
        self.maxBytes = maxBytes
        self.maxFiles = maxFiles
        self.clock = clock
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    public var currentFile: URL { directory.appendingPathComponent("tvtouch.0.jsonl") }

    /// All log files, newest first (for the ShareLink export).
    public var files: [URL] {
        (0..<maxFiles).map { directory.appendingPathComponent("tvtouch.\($0).jsonl") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    public func log(_ level: String, _ event: String, _ fields: [String: JSONValue] = [:]) {
        var obj: [String: JSONValue] = ["level": .string(level), "event": .string(event),
                                        "tUs": .number(Double(clock.nowUs())), "date": .string(ISO8601DateFormatter().string(from: Date()))]
        for (k, v) in fields { obj[k] = Self.redactedKeys.contains(where: { k.lowercased().contains($0) }) ? .string("<redacted>") : v }
        let enc = JSONEncoder()
        enc.outputFormatting = .sortedKeys
        guard var line = try? enc.encode(JSONValue.object(obj)) else { return }
        line.append(0x0A)
        lock.lock(); defer { lock.unlock() }
        rotateIfNeeded(adding: line.count)
        if let h = try? FileHandle(forWritingTo: currentFile) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            try? line.write(to: currentFile)
        }
    }

    private func rotateIfNeeded(adding n: Int) {
        let fm = FileManager.default
        let size = (try? fm.attributesOfItem(atPath: currentFile.path)[.size] as? Int) ?? 0
        guard size + n > maxBytes else { return }
        let url = { (i: Int) in self.directory.appendingPathComponent("tvtouch.\(i).jsonl") }
        try? fm.removeItem(at: url(maxFiles - 1))
        for i in stride(from: maxFiles - 2, through: 0, by: -1) where fm.fileExists(atPath: url(i).path) {
            try? fm.moveItem(at: url(i), to: url(i + 1))
        }
    }
}

/// Rolling performance numbers for the Running screen and `stats` messages.
public struct PerformanceMonitor: Sendable {
    private var frameTimes: [Double] = []
    private var procMs: [Double] = []
    public init() {}

    public mutating func record(frameTimeSec t: Double, processingMs: Double) {
        frameTimes.append(t); procMs.append(processingMs)
        if frameTimes.count > 120 { frameTimes.removeFirst(frameTimes.count - 120) }
        if procMs.count > 120 { procMs.removeFirst(procMs.count - 120) }
    }

    public var fps: Double {
        guard frameTimes.count >= 2, let a = frameTimes.first, let b = frameTimes.last, b > a else { return 0 }
        return Double(frameTimes.count - 1) / (b - a)
    }

    public var meanProcessingMs: Double { procMs.isEmpty ? 0 : procMs.reduce(0, +) / Double(procMs.count) }

    /// `ProcessInfo.ThermalState.rawValue` (0 nominal … 3 critical) → protocol level.
    public static func thermalLevel(rawValue: Int) -> ThermalLevel {
        switch rawValue {
        case 0: return .nominal
        case 1: return .fair
        case 2: return .serious
        default: return .critical
        }
    }

    /// Battery warning rule (spec §3): < 20 % and not charging.
    public static func batteryWarning(level: Float, charging: Bool) -> Bool { level >= 0 && level < 0.2 && !charging }
}

/// Data for the debug overlay (fingertips, track states, screen quad).
public struct DebugOverlayModel: Sendable {
    public var tracks: [TrackDebugInfo]
    public var fps: Double
    public var processingMs: Double
    public var mode: InputMode
    public init(tracks: [TrackDebugInfo], fps: Double, processingMs: Double, mode: InputMode) {
        self.tracks = tracks; self.fps = fps; self.processingMs = processingMs; self.mode = mode
    }
}
