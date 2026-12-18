import Foundation
import XCTest
import TVTouchProtocol
@testable import Transport

// MARK: - In-memory TCP

/// One direction of an in-memory byte pipe.
actor PipeBuffer {
    private var data: [UInt8] = []
    private var waiter: CheckedContinuation<[UInt8], Error>?
    private var closed = false

    func write(_ b: [UInt8]) throws {
        guard !closed else { throw TransportError.closed }
        if let w = waiter { waiter = nil; w.resume(returning: b) } else { data += b }
    }

    func read() async throws -> [UInt8] {
        if !data.isEmpty { defer { data = [] }; return data }
        if closed { throw TransportError.closed }
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }

    func close() {
        closed = true
        waiter?.resume(throwing: TransportError.closed)
        waiter = nil
    }
}

struct PipeStream: ByteStream {
    let inbound: PipeBuffer
    let outbound: PipeBuffer
    func send(_ bytes: [UInt8]) async throws { try await outbound.write(bytes) }
    func receive() async throws -> [UInt8] { try await inbound.read() }
    func remoteHost() async -> String? { "127.0.0.1" }
    func close() async {
        await inbound.close()
        await outbound.close()
    }
}

/// A scripted Host implementing protocol.md §3.2 for tests.
final class FakeHost: ByteStreamConnector, @unchecked Sendable {
    let hostId = "05c87460e907e28f"
    let secret: [UInt8]
    let newSecret = [UInt8](repeating: 0x42, count: 32)
    let lock = SimpleLock()
    var connections = 0
    var refuse = false
    var lastStream: PipeStream?
    var receivedTypes: [String] = []

    init(secret: [UInt8]) { self.secret = secret }

    func connect(to endpoint: HostEndpoint, timeout: Duration) async throws -> any ByteStream {
        if lock.withLock({ refuse }) { throw TransportError.connectFailed("refused") }
        let a = PipeBuffer(), b = PipeBuffer()
        let client = PipeStream(inbound: a, outbound: b)
        let server = PipeStream(inbound: b, outbound: a)
        lock.withLock {
            connections += 1
            lastStream = server
        }
        Task {
            let conn = FramedConnection(stream: server)
            do { try await self.serve(conn) } catch { await conn.close() }
        }
        return client
    }

    /// Kills the current connection (simulates Wi-Fi loss).
    func dropConnection() async { await lock.withLock { lastStream }?.close() }

    private func serve(_ conn: FramedConnection) async throws {
        guard case .sessionInit(let si) = try ControlMessage.decode(await conn.receive()) else { return }
        let nonceH = [UInt8](repeating: 9, count: 16)
        try await conn.send(ControlMessageEncoder.encodeHandshake(
            SessionInitAck(hostId: hostId, hostName: "Fake", nonce: Base64URL.encode(nonceH))))
        let currentSecret = lock.withLock { connections > 1 } && si.pairing == .known ? newSecret : secret
        let nonceS = [UInt8](Base64URL.decode(si.nonce)!)
        let keys = try SessionKeys.derive(pairingSecret: currentSecret, nonceSensor: nonceS, nonceHost: nonceH)
        await conn.enableEncryption(TCPFrameCipher(keys: keys))
        guard case .keyConfirm(let kc) = try ControlMessage.decode(await conn.receive()) else { return }
        let tS = SessionKeys.transcript(role: .sensor, nonceSensor: nonceS, nonceHost: nonceH, hostId: hostId, deviceId: si.deviceId)
        guard keys.verifyConfirmationMAC([UInt8](Base64URL.decode(kc.mac)!), transcript: tS) else {
            await conn.close()
            return
        }
        let tH = SessionKeys.transcript(role: .host, nonceSensor: nonceS, nonceHost: nonceH, hostId: hostId, deviceId: si.deviceId)
        var enc = ControlMessageEncoder(clock: ManualClock(startUs: 5_000_000))
        try await conn.send(enc.encode(KeyConfirm(mac: Base64URL.encode(keys.confirmationMAC(transcript: tH)))).data)
        if si.pairing != .known {
            try await conn.send(enc.encode(PairPending(message: "Allow?")).data)
            try await conn.send(enc.encode(PairComplete(secret: Base64URL.encode(newSecret), hostId: hostId, hostName: "Fake PC")).data)
        }
        guard case .hello(let h) = try ControlMessage.decode(await conn.receive()) else { return }
        XCTAssertEqual(h.protocolVersion, 1)
        let display = DisplayInfo(id: "D1", name: "TV", widthPx: 1920, heightPx: 1080, isPrimary: false)
        try await conn.send(enc.encode(HelloAck(hostVersion: "1.0", os: "windows", osVersion: "11", displays: [display],
                                                features: HostFeatures(multiTouch: true, gestures: true, inputMode: "touch"),
                                                udpPort: 47801, selectedDisplayId: "D1", diagonalInch: 55)).data)
        while true {
            let m = try ControlMessage.decode(await conn.receive())
            lock.withLock { receivedTypes.append(m.typeName) }
            switch m {
            case .ping(let p):
                try await conn.send(enc.encode(Pong(t1: p.t1, t2: 6_000_000, t3: 6_000_100)).data)
            case .calibShow(let s):
                try await conn.send(enc.encode(CalibShown(requestId: s.id!, shownAt: 1, pattern: s.pattern,
                                                          widthPx: 1920, heightPx: 1080)).data)
            default: break
            }
        }
    }
}

final class ControlChannelTests: XCTestCase {
    let identity = DeviceIdentity(deviceId: "5f0c6a2e-8b1d-4c3e-9a77-0123456789ab", deviceName: "Test iPhone")
    let hello: @Sendable () -> Hello = {
        Hello(model: "iPhone14,5", appVersion: "1.0.0 (1)", deviceName: "Test iPhone",
              capabilities: Capabilities(lidar: false, maxFps: 60, maxTouches: 2))
    }

    func testQRPairingHandshakeThenKnownReconnectAfterDrop() async throws {
        let qrSecret = [UInt8](repeating: 0x11, count: 32)
        let host = FakeHost(secret: qrSecret)
        var opts = ControlChannel.Options()
        opts.pingInterval = .milliseconds(50)
        opts.reconnect = ReconnectPolicy(initialDelay: 0.02, multiplier: 2, maxDelay: 0.05)
        let channel = ControlChannel(connector: host, identity: identity, options: opts, hello: hello)
        let uri = PairingURI(host: "127.0.0.1", hostId: host.hostId, secret: qrSecret, name: nil)

        let info = try await channel.connect(to: .hostPort(host: "127.0.0.1", port: 47800), credential: .qr(uri))
        XCTAssertEqual(info.hostId, host.hostId)
        XCTAssertEqual(info.hostName, "Fake PC")
        XCTAssertEqual(info.newPairingSecret, host.newSecret)
        XCTAssertEqual(info.helloAck.udpPort, 47801)
        XCTAssertEqual(info.nextCredential.mode, .known)
        XCTAssertEqual(info.remoteHost, "127.0.0.1")

        // calib_show → calib_shown round trip.
        let shown = try await channel.show(CalibShow(pattern: .qr, nonce: "a1b2c3d4", qrSize: 0.12))
        XCTAssertEqual(shown.pattern, .qr)
        XCTAssertEqual(shown.widthPx, 1920)

        // Ping/pong feeds ClockSync.
        try await waitUntil { await channel.clockOffsetUs != nil }

        // Wi-Fi loss: the channel reconnects with pairing "known" and the new secret.
        await host.dropConnection()
        try await waitUntil { host.lock.withLock { host.connections } >= 2 }
        try await waitUntil { await channel.currentSession != nil }
        let again = try await channel.show(CalibShow(pattern: .black, nonce: "a1b2c3d4"))
        XCTAssertEqual(again.pattern, .black)
        await channel.close()
        let session = await channel.currentSession
        XCTAssertNil(session)
    }

    func testWrongSecretFailsKeyConfirmation() async throws {
        let host = FakeHost(secret: [UInt8](repeating: 1, count: 32))
        let channel = ControlChannel(connector: host, identity: identity, hello: hello)
        let cred = PairingCredential(mode: .known, secret: [UInt8](repeating: 2, count: 32), expectedHostId: host.hostId)
        do {
            try await channel.connect(to: .hostPort(host: "h", port: 1), credential: cred)
            XCTFail("expected failure")
        } catch let e as HandshakeError {
            XCTAssertEqual(e, .keyConfirmationFailed)
        }
    }

    func testHostIdMismatchIsRejected() async throws {
        let secret = [UInt8](repeating: 1, count: 32)
        let host = FakeHost(secret: secret)
        let channel = ControlChannel(connector: host, identity: identity, hello: hello)
        let cred = PairingCredential(mode: .known, secret: secret, expectedHostId: "0000000000000000")
        do {
            try await channel.connect(to: .hostPort(host: "h", port: 1), credential: cred)
            XCTFail("expected failure")
        } catch let e as HandshakeError {
            XCTAssertEqual(e, .hostMismatch(expected: "0000000000000000", actual: host.hostId))
        }
    }

    func testTouchSenderEncryptsAndHeartbeats() async throws {
        actor Sink: DatagramSink {
            var got: [[UInt8]] = []
            func send(_ d: [UInt8]) { got.append(d) }
            func close() {}
            func all() -> [[UInt8]] { got }
        }
        let keys = try SessionKeys.derive(pairingSecret: [UInt8](repeating: 3, count: 32),
                                          nonceSensor: [UInt8](repeating: 1, count: 16), nonceHost: [UInt8](repeating: 2, count: 16))
        let sink = Sink()
        let sender = TouchSender(keys: keys, sink: sink, heartbeatHz: 50)
        await sender.start()
        await sender.send(points: [TouchPointRecord(id: 0, state: .down, x: 10, y: 20, confidence: 255)], captureTimeUs: 1)
        try await Task.sleep(for: .milliseconds(120))
        await sender.setPaused(true)
        await sender.stop()
        let cipher = UDPPacketCipher(keys: keys)
        let packets = try await sink.all().map { try cipher.openPacket(datagram: $0) }
        XCTAssertGreaterThanOrEqual(packets.count, 3)
        XCTAssertEqual(packets.first?.points.first?.state, .down)
        XCTAssertEqual(packets.map(\.seq), Array(1...UInt32(packets.count)))
        XCTAssertTrue(packets.dropFirst().dropLast().allSatisfy { $0.flags.contains(.heartbeat) })
        XCTAssertTrue(packets.last!.flags.contains(.paused))
    }
}

func waitUntil(timeout: Double = 3, _ cond: @Sendable () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if await cond() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("condition not met within \(timeout) s")
}
