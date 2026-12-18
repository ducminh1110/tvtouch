import Foundation
import TVTouchProtocol

/// Decides which UDP packets to send (protocol.md §5 sender rules), independent of sockets.
///
/// - `seq` starts at 1 per session and increases by one per packet.
/// - A frame with active points produces a packet immediately (full state of all points).
/// - With no points, a heartbeat packet (`flags.heartbeat`, `count = 0`) is due every
///   `1/heartbeatHz` seconds (10 Hz).
/// - While paused, every packet carries `flags.paused` and no points.
/// (Repeating `up` three times is done by the tracker, which owns point lifetimes.)
public struct TouchPacketScheduler: Sendable {
    public private(set) var nextSeq: UInt32 = 1
    public private(set) var packetsSent = 0
    public var heartbeatIntervalUs: UInt64
    public var paused = false
    public var calibrating = false
    private var lastSendUs: UInt64?

    public init(heartbeatHz: Double = 10) {
        heartbeatIntervalUs = UInt64(1_000_000 / max(1, heartbeatHz))
    }

    /// Packet for a processed camera frame, or `nil` when the frame carries no point
    /// (then the heartbeat timer covers the link).
    public mutating func packet(forFrame points: [TouchPointRecord], captureTimeUs: UInt64, nowUs: UInt64) -> TouchPacket? {
        if paused { return heartbeatIfDue(nowUs: nowUs, captureTimeUs: captureTimeUs) }
        guard !points.isEmpty else { return nil }
        var flags: TouchPacketFlags = []
        if calibrating { flags.insert(.calibrating) }
        return make(flags: flags, captureTimeUs: captureTimeUs, points: Array(points.prefix(TouchPacket.maxPoints)), nowUs: nowUs)
    }

    /// A heartbeat when nothing was sent for one heartbeat interval.
    public mutating func heartbeatIfDue(nowUs: UInt64, captureTimeUs: UInt64? = nil) -> TouchPacket? {
        if let last = lastSendUs, nowUs < last + heartbeatIntervalUs { return nil }
        return heartbeat(nowUs: nowUs, captureTimeUs: captureTimeUs)
    }

    /// An immediate heartbeat (used to signal `paused` right away when the app backgrounds).
    public mutating func heartbeat(nowUs: UInt64, captureTimeUs: UInt64? = nil) -> TouchPacket {
        var flags: TouchPacketFlags = [.heartbeat]
        if paused { flags.insert(.paused) }
        if calibrating { flags.insert(.calibrating) }
        return make(flags: flags, captureTimeUs: captureTimeUs ?? nowUs, points: [], nowUs: nowUs)
    }

    private mutating func make(flags: TouchPacketFlags, captureTimeUs: UInt64, points: [TouchPointRecord], nowUs: UInt64) -> TouchPacket {
        let p = TouchPacket(flags: flags, seq: nextSeq, captureTimeUs: captureTimeUs, points: points)
        nextSeq &+= 1
        if nextSeq == 0 { nextSeq = 1 }
        packetsSent += 1
        lastSendUs = nowUs
        return p
    }
}

/// Something that can send datagrams to the Host (an `NWConnection` UDP flow on Apple platforms).
public protocol DatagramSink: Sendable {
    func send(_ datagram: [UInt8]) async
    func close() async
}

/// Encrypts and sends touch packets for one session, plus the 10 Hz heartbeat.
public actor TouchSender {
    private var scheduler: TouchPacketScheduler
    private let cipher: UDPPacketCipher
    private let sink: any DatagramSink
    private let clock: any MonotonicClock
    private var heartbeatTask: Task<Void, Never>?
    private var latency = LatencyTracker()
    public private(set) var sealFailures = 0

    public init(keys: SessionKeys, sink: any DatagramSink, heartbeatHz: Double = 10,
                clock: any MonotonicClock = SystemMonotonicClock()) {
        self.scheduler = TouchPacketScheduler(heartbeatHz: heartbeatHz)
        self.cipher = UDPPacketCipher(keys: keys)
        self.sink = sink
        self.clock = clock
    }

    /// Starts the heartbeat timer (checks at 4× the heartbeat rate).
    public func start() {
        heartbeatTask?.cancel()
        let interval = scheduler.heartbeatIntervalUs / 4
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .microseconds(Int64(interval)))
                await self?.heartbeatTick()
            }
        }
    }

    /// Sends the touch state of one processed frame.
    public func send(points: [TouchPointRecord], captureTimeUs: UInt64) async {
        let now = clock.nowUs()
        guard let p = scheduler.packet(forFrame: points, captureTimeUs: captureTimeUs, nowUs: now) else { return }
        latency.record(captureUs: captureTimeUs, nowUs: now)
        await transmit(p)
    }

    /// Enters/leaves the paused state; entering sends a `paused` packet immediately so the Host
    /// releases every held point (spec §3 "App vào nền").
    public func setPaused(_ paused: Bool) async {
        scheduler.paused = paused
        if paused { await transmit(scheduler.heartbeat(nowUs: clock.nowUs())) }
    }

    public func setCalibrating(_ on: Bool) { scheduler.calibrating = on }

    public var packetsSent: Int { scheduler.packetsSent }

    /// Capture → send latency statistics (ms).
    public var sendLatency: LatencyTracker { latency }

    public func stop() async {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        await sink.close()
    }

    private func heartbeatTick() async {
        if let p = scheduler.heartbeatIfDue(nowUs: clock.nowUs()) { await transmit(p) }
    }

    private func transmit(_ p: TouchPacket) async {
        do {
            await sink.send(try cipher.seal(p))
        } catch {
            sealFailures += 1
        }
    }
}
