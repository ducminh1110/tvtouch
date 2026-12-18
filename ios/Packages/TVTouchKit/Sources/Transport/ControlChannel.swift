import Foundation
import TVTouchProtocol

/// Events published by `ControlChannel`.
public enum ControlEvent: Sendable {
    /// A session is established (first connect or after a reconnect).
    case connected(SessionInfo)
    /// A pairing completed; the caller must persist `secret` for `hostId` (Keychain).
    case paired(hostId: String, hostName: String, secret: [UInt8])
    /// The Host is waiting for the user to press "Allow" (code pairing).
    case pairPending(message: String?)
    /// A control message from the Host (ping/pong/calib_shown are handled internally but
    /// still forwarded for logging).
    case message(ControlMessage)
    /// The connection dropped; `willRetry` tells whether auto-reconnect is running.
    case disconnected(reason: String, willRetry: Bool)
    /// A reconnect attempt is about to start.
    case reconnecting(attempt: Int)
    /// New clock estimate (Host − Sensor offset, RTT) after a pong.
    case clock(offsetUs: Double, rttUs: Int64)
}

/// The encrypted TCP control channel to one Host: handshake (protocol.md §3.2), message stream,
/// ping/pong with `ClockSync`, `calib_show` → `calib_shown` request/response, and automatic
/// reconnection (with backoff, without re-pairing) after Wi-Fi loss (spec §7.2).
///
/// Platform-neutral: the TCP connection comes from a `ByteStreamConnector` (`NWStreamConnector`
/// on Apple platforms, in-memory pipes in tests).
public actor ControlChannel {
    public struct Options: Sendable {
        public var connectTimeout: Duration = .seconds(3)
        public var pingInterval: Duration = .seconds(2)
        /// The Host pings every 2 s; no frame for this long ⇒ the link is considered dead.
        public var idleTimeout: Duration = .seconds(6)
        public var reconnect = ReconnectPolicy()
        public var autoReconnect = true
        /// Upper bound for the whole handshake (a silent Host must not hang the app).
        public var handshakeTimeout: Duration = .seconds(10)
        /// Longer bound for code/QR pairing, where the user must press "Allow" on the Host.
        public var pairingTimeout: Duration = .seconds(120)
        public init() {}
    }

    public nonisolated let events: AsyncStream<ControlEvent>
    private let eventContinuation: AsyncStream<ControlEvent>.Continuation

    private let connector: any ByteStreamConnector
    private let identity: DeviceIdentity
    private let clock: any MonotonicClock
    private let options: Options
    private let makeHello: @Sendable () -> Hello

    private var endpoint: HostEndpoint?
    private var credential: PairingCredential?
    private var connection: FramedConnection?
    private var encoder: ControlMessageEncoder
    private var session: SessionInfo?
    private var clockSync = ClockSync()
    private var pendingShown: [Int: CheckedContinuation<CalibShown, Error>] = [:]
    private var lastReceiveUs: UInt64 = 0
    private var generation = 0
    private var userClosed = false
    private var loopTasks: [Task<Void, Never>] = []
    private var reconnectEpoch = 0

    public init(connector: any ByteStreamConnector, identity: DeviceIdentity,
                clock: any MonotonicClock = SystemMonotonicClock(), options: Options = Options(),
                hello: @escaping @Sendable () -> Hello) {
        self.connector = connector
        self.identity = identity
        self.clock = clock
        self.options = options
        self.makeHello = hello
        self.encoder = ControlMessageEncoder(clock: clock)
        (events, eventContinuation) = AsyncStream.makeStream(of: ControlEvent.self, bufferingPolicy: .bufferingNewest(256))
    }

    // MARK: Public API

    /// Connects and runs the handshake. On success the channel keeps the session alive and
    /// reconnects automatically (with `pairing: known`) until `close()` is called.
    @discardableResult
    public func connect(to endpoint: HostEndpoint, credential: PairingCredential) async throws -> SessionInfo {
        userClosed = false
        self.endpoint = endpoint
        self.credential = credential
        return try await establish()
    }

    /// The current session, if connected.
    public var currentSession: SessionInfo? { session }

    /// Host − Sensor clock offset in µs (best of the last 8 pings).
    public var clockOffsetUs: Double? { clockSync.bestOffsetUs }

    /// Sends a message (id/ts assigned). Returns the id used.
    @discardableResult
    public func send<M: ControlMessageBody>(_ message: M) async throws -> Int {
        guard let connection else { throw TransportError.closed }
        let (data, id) = try encoder.encode(message)
        try await connection.send(data)
        return id
    }

    /// Sends `calib_show` and waits for the matching `calib_shown`.
    public func show(_ request: CalibShow, timeout: Duration = .seconds(3)) async throws -> CalibShown {
        guard let connection else { throw TransportError.closed }
        let (data, id) = try encoder.encode(request)
        let gen = generation
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.failPending(id: id, error: TransportError.timeout, generation: gen)
        }
        defer { timeoutTask.cancel() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<CalibShown, Error>) in
            pendingShown[id] = cont
            Task { [weak self] in
                do { try await connection.send(data) } catch {
                    await self?.failPending(id: id, error: error, generation: gen)
                }
            }
        }
    }

    /// Sends `bye` and closes without reconnecting.
    public func close(reason: String = "user") async {
        userClosed = true
        reconnectEpoch += 1
        if connection != nil { _ = try? await send(Bye(reason: reason)) }
        await tearDown(reason: reason, retry: false)
    }

    // MARK: Session lifecycle

    private func establish() async throws -> SessionInfo {
        guard let endpoint, let credential else { throw TransportError.closed }
        generation += 1
        let gen = generation
        let stream = try await connector.connect(to: endpoint, timeout: options.connectTimeout)
        let conn = FramedConnection(stream: stream)
        var enc = ControlMessageEncoder(clock: clock)
        let cont = eventContinuation
        let info: SessionInfo
        let limit = credential.mode == .known ? options.handshakeTimeout : options.pairingTimeout
        let watchdog = Task {
            try await Task.sleep(for: limit)
            await conn.close()
        }
        defer { watchdog.cancel() }
        do {
            info = try await Handshake.perform(
                on: conn, identity: identity, credential: credential, hello: makeHello(), encoder: &enc,
                onPairPending: { msg in cont.yield(.pairPending(message: msg)) })
        } catch {
            await conn.close()
            throw error
        }
        guard gen == generation, !userClosed else {
            await conn.close()
            throw TransportError.closed
        }
        encoder = enc
        connection = conn
        session = info
        self.credential = info.nextCredential
        if let s = info.newPairingSecret {
            eventContinuation.yield(.paired(hostId: info.hostId, hostName: info.hostName, secret: s))
        }
        lastReceiveUs = clock.nowUs()
        eventContinuation.yield(.connected(info))
        for m in info.earlyMessages { await handle(m, generation: gen) }
        startLoops(connection: conn, generation: gen)
        return info
    }

    private func startLoops(connection conn: FramedConnection, generation gen: Int) {
        loopTasks.forEach { $0.cancel() }
        let receive = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let data = try await conn.receive()
                    guard let self else { return }
                    await self.received(data, generation: gen)
                }
            } catch {
                await self?.connectionFailed(reason: "\(error)", generation: gen)
            }
        }
        let ping = Task { [weak self, options] in
            while !Task.isCancelled {
                try? await Task.sleep(for: options.pingInterval)
                guard !Task.isCancelled, let self else { return }
                await self.pingTick(generation: gen)
            }
        }
        loopTasks = [receive, ping]
    }

    private func received(_ data: Data, generation gen: Int) async {
        guard gen == generation else { return }
        lastReceiveUs = clock.nowUs()
        let message: ControlMessage
        do { message = try ControlMessage.decode(data) } catch {
            eventContinuation.yield(.message(.unknown(type: "malformed")))
            return
        }
        await handle(message, generation: gen)
    }

    private func handle(_ message: ControlMessage, generation gen: Int) async {
        switch message {
        case .ping(let p):
            let t2 = Int64(clamping: lastReceiveUs)
            var pong = Pong(t1: p.t1, t2: t2, t3: 0)
            pong.t3 = Int64(clamping: clock.nowUs())
            _ = try? await send(pong)
        case .pong(let p):
            let t4 = Int64(clamping: clock.nowUs())
            clockSync.add(ClockSample(t1: p.t1, t2: p.t2, t3: p.t3, t4: t4))
            if let o = clockSync.bestOffsetUs, let r = clockSync.bestRttUs {
                eventContinuation.yield(.clock(offsetUs: o, rttUs: r))
            }
        case .calibShown(let s):
            if let cont = pendingShown.removeValue(forKey: s.requestId) { cont.resume(returning: s) }
        case .bye(let b):
            eventContinuation.yield(.message(message))
            await tearDown(reason: "bye: \(b.reason ?? "")", retry: options.autoReconnect && b.reason != "revoked")
            return
        default:
            break
        }
        eventContinuation.yield(.message(message))
    }

    private func pingTick(generation gen: Int) async {
        guard gen == generation, connection != nil else { return }
        let now = clock.nowUs()
        if now > lastReceiveUs, now - lastReceiveUs > options.idleTimeout.microseconds {
            await connectionFailed(reason: "idle timeout", generation: gen)
            return
        }
        _ = try? await send(Ping(t1: Int64(clamping: now)))
    }

    private func failPending(id: Int, error: Error, generation gen: Int) {
        if let cont = pendingShown.removeValue(forKey: id) { cont.resume(throwing: error) }
    }

    private func connectionFailed(reason: String, generation gen: Int) async {
        guard gen == generation else { return }
        await tearDown(reason: reason, retry: options.autoReconnect && !userClosed)
    }

    private func tearDown(reason: String, retry: Bool) async {
        generation += 1
        loopTasks.forEach { $0.cancel() }
        loopTasks = []
        let pending = pendingShown
        pendingShown = [:]
        pending.values.forEach { $0.resume(throwing: TransportError.closed) }
        let old = connection
        connection = nil
        session = nil
        clockSync.reset()
        await old?.close()
        eventContinuation.yield(.disconnected(reason: reason, willRetry: retry))
        if retry { startReconnect() }
    }

    private func startReconnect() {
        reconnectEpoch += 1
        let gen = reconnectEpoch
        let task = Task { [weak self, options] in
            var attempt = 1
            while !Task.isCancelled {
                guard let self, await self.shouldKeepReconnecting(generation: gen) else { return }
                try? await Task.sleep(for: .milliseconds(Int(options.reconnect.delay(forAttempt: attempt) * 1000)))
                guard await self.shouldKeepReconnecting(generation: gen) else { return }
                await self.yieldReconnecting(attempt)
                do {
                    _ = try await self.establish()
                    return
                } catch let e as HandshakeError {
                    // Authentication problems will not fix themselves: stop and report.
                    await self.giveUp(reason: "handshake: \(e)")
                    return
                } catch {
                    attempt += 1
                }
            }
        }
        loopTasks = [task]
    }

    private func shouldKeepReconnecting(generation epoch: Int) -> Bool {
        !userClosed && connection == nil && reconnectEpoch == epoch
    }

    private func yieldReconnecting(_ attempt: Int) {
        eventContinuation.yield(.reconnecting(attempt: attempt))
    }

    private func giveUp(reason: String) {
        eventContinuation.yield(.disconnected(reason: reason, willRetry: false))
    }
}

extension Duration {
    /// Whole microseconds of a non-negative duration.
    var microseconds: UInt64 {
        let c = components
        return UInt64(max(0, c.seconds)) * 1_000_000 + UInt64(max(0, c.attoseconds) / 1_000_000_000_000)
    }
}
