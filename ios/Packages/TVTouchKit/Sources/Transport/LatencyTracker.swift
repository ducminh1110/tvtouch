/// Rolling latency statistics (capture → send on the Sensor, and RTT/2 of pings), shown on the
/// Running screen and reported in `stats`. Fixed-capacity ring buffer, no allocation per sample.
public struct LatencyTracker: Sendable {
    private var ring: [Double]
    private var next = 0
    private var filled = 0

    /// - Parameter capacity: number of most recent samples kept (default ≈ 2 s at 60 Hz).
    public init(capacity: Int = 120) {
        ring = Array(repeating: 0, count: max(1, capacity))
    }

    public var count: Int { filled }

    /// Records one latency sample in milliseconds.
    public mutating func record(ms: Double) {
        guard ms.isFinite, ms >= 0 else { return }
        ring[next] = ms
        next = (next + 1) % ring.count
        filled = min(filled + 1, ring.count)
    }

    /// Records a capture → now latency from two µs timestamps on the same clock.
    public mutating func record(captureUs: UInt64, nowUs: UInt64) {
        guard nowUs >= captureUs else { return }
        record(ms: Double(nowUs - captureUs) / 1000)
    }

    public var mean: Double? {
        guard filled > 0 else { return nil }
        return ring[0..<filled].reduce(0, +) / Double(filled)
    }

    /// Percentile `p` in 0...100 (nearest-rank).
    public func percentile(_ p: Double) -> Double? {
        guard filled > 0 else { return nil }
        let sorted = ring[0..<filled].sorted()
        let rank = Int((min(max(p, 0), 100) / 100 * Double(filled - 1)).rounded())
        return sorted[rank]
    }

    public var p50: Double? { percentile(50) }
    public var p95: Double? { percentile(95) }

    public mutating func reset() {
        next = 0
        filled = 0
    }
}
