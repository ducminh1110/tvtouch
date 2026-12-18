/// One NTP-style exchange (protocol.md §4 "Đồng hồ", spec §5.4).
public struct ClockSample: Sendable, Equatable {
    public var t1: Int64
    public var t2: Int64
    public var t3: Int64
    public var t4: Int64

    public init(t1: Int64, t2: Int64, t3: Int64, t4: Int64) {
        self.t1 = t1
        self.t2 = t2
        self.t3 = t3
        self.t4 = t4
    }

    /// `offset(B−A) = ((t2−t1) + (t3−t4)) / 2` in µs.
    public var offsetUs: Double { (Double(t2 - t1) + Double(t3 - t4)) / 2 }
    /// `rtt = (t4−t1) − (t3−t2)` in µs.
    public var rttUs: Int64 { (t4 - t1) - (t3 - t2) }
}

/// Keeps the last 8 samples and reports the offset of the one with the smallest RTT.
public struct ClockSync: Sendable {
    public static let windowSize = 8
    private var samples: [ClockSample] = []

    public init() {}

    public var sampleCount: Int { samples.count }

    /// Adds a sample (samples with negative RTT are discarded as bogus).
    public mutating func add(_ s: ClockSample) {
        guard s.rttUs >= 0 else { return }
        samples.append(s)
        if samples.count > Self.windowSize { samples.removeFirst(samples.count - Self.windowSize) }
    }

    /// Offset (peer − local) of the minimum-RTT sample among the last 8, or `nil` if none.
    public var bestOffsetUs: Double? { bestSample?.offsetUs }

    /// RTT of the best sample.
    public var bestRttUs: Int64? { bestSample?.rttUs }

    private var bestSample: ClockSample? { samples.min(by: { $0.rttUs < $1.rttUs }) }

    public mutating func reset() { samples.removeAll() }
}
