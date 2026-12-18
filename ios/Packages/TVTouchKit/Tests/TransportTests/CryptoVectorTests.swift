import Foundation
import XCTest
import TVTouchProtocol
import TVTouchTestSupport
@testable import Transport

final class CryptoVectorTests: XCTestCase {
    func testSessionKeyDerivationTranscriptsAndMACs() throws {
        let j = try TestVectors.json("crypto_session.json")
        let sessions = try XCTUnwrap(j["sessions"] as? [[String: String]])
        XCTAssertFalse(sessions.isEmpty)
        for s in sessions {
            let secret = TestVectors.bytes(s["pairingSecretHex"]!)
            XCTAssertEqual(Base64URL.decode(s["pairingSecretB64u"]!).map(Array.init), secret)
            let nS = TestVectors.bytes(s["nonceSensorHex"]!)
            let nH = TestVectors.bytes(s["nonceHostHex"]!)
            XCTAssertEqual(Base64URL.encode(nS), s["nonceSensorB64u"])
            XCTAssertEqual(Base64URL.encode(nH), s["nonceHostB64u"])
            let okm = try SessionKeys.deriveOKM(pairingSecret: secret, nonceSensor: nS, nonceHost: nH)
            XCTAssertEqual(Hex.encode(okm), s["okmHex"])
            let keys = try SessionKeys.derive(pairingSecret: secret, nonceSensor: nS, nonceHost: nH)
            XCTAssertEqual(Hex.encode(keys.tcpKeyBytes), s["tcpKeyHex"])
            XCTAssertEqual(Hex.encode(keys.udpKeyBytes), s["udpKeyHex"])
            XCTAssertEqual(Hex.encode(keys.confirmKeyBytes), s["confirmKeyHex"])
            XCTAssertEqual(Hex.encode(keys.udpSalt), s["udpSaltHex"])
            let tS = SessionKeys.transcript(role: .sensor, nonceSensor: nS, nonceHost: nH,
                                            hostId: s["hostId"]!, deviceId: s["deviceId"]!)
            let tH = SessionKeys.transcript(role: .host, nonceSensor: nS, nonceHost: nH,
                                            hostId: s["hostId"]!, deviceId: s["deviceId"]!)
            XCTAssertEqual(Hex.encode(tS), s["transcriptSensorHex"])
            XCTAssertEqual(Hex.encode(tH), s["transcriptHostHex"])
            XCTAssertEqual(Base64URL.encode(keys.confirmationMAC(transcript: tS)), s["macSensorB64u"])
            XCTAssertEqual(Base64URL.encode(keys.confirmationMAC(transcript: tH)), s["macHostB64u"])
            let mac = Base64URL.decode(s["macHostB64u"]!).map(Array.init)!
            XCTAssertTrue(keys.verifyConfirmationMAC(mac, transcript: tH))
            XCTAssertFalse(keys.verifyConfirmationMAC(mac, transcript: tS))
            var bad = mac
            bad[0] ^= 1
            XCTAssertFalse(keys.verifyConfirmationMAC(bad, transcript: tH))
        }
        XCTAssertThrowsError(try SessionKeys.derive(pairingSecret: [1, 2], nonceSensor: [UInt8](repeating: 0, count: 16),
                                                    nonceHost: [UInt8](repeating: 0, count: 16)))
    }

    func testCodePairingSecrets() throws {
        let j = try TestVectors.json("crypto_session.json")
        let cases = try XCTUnwrap(j["codePairing"] as? [[String: String]])
        XCTAssertEqual(cases.count, 3)
        for c in cases {
            XCTAssertTrue(CodePairing.isValidCode(c["code"]!))
            XCTAssertEqual(Hex.encode(CodePairing.pairingSecret(code: c["code"]!, hostId: c["hostId"]!)), c["pairingSecretHex"])
        }
        XCTAssertFalse(CodePairing.isValidCode("12345"))
        XCTAssertFalse(CodePairing.isValidCode("12a456"))
    }

    func testUDPEncryptedVectors() throws {
        let j = try TestVectors.json("udp_encrypted.json")
        let cipher = try UDPPacketCipher(udpKey: TestVectors.bytes(j["udpKeyHex"] as! String),
                                         udpSalt: TestVectors.bytes(j["udpSaltHex"] as! String))
        let datagrams = try XCTUnwrap(j["datagrams"] as? [[String: String]])
        XCTAssertEqual(datagrams.count, 7)
        for d in datagrams {
            let plain = TestVectors.bytes(d["plainHex"]!)
            let packet = try TouchPacket.decode(plain)
            XCTAssertEqual(Hex.encode(cipher.nonce(seq: packet.seq)), d["nonceHex"], d["name"]!)
            XCTAssertEqual(Hex.encode(try cipher.seal(plaintextPacket: plain)), d["datagramHex"], d["name"]!)
            XCTAssertEqual(Hex.encode(try cipher.seal(packet)), d["datagramHex"], d["name"]!)
            XCTAssertEqual(try cipher.open(datagram: TestVectors.bytes(d["datagramHex"]!)), plain, d["name"]!)
            XCTAssertEqual(try cipher.openPacket(datagram: TestVectors.bytes(d["datagramHex"]!)), packet)
        }
        let tampered = try XCTUnwrap(j["tampered"] as? [[String: String]])
        XCTAssertEqual(tampered.count, 4)
        for t in tampered {
            XCTAssertThrowsError(try cipher.open(datagram: TestVectors.bytes(t["datagramHex"]!)), t["name"]!) {
                XCTAssertEqual($0 as? SessionCryptoError, .authenticationFailed)
            }
        }
        XCTAssertThrowsError(try cipher.open(datagram: [UInt8](repeating: 0, count: 32)))
        XCTAssertThrowsError(try cipher.open(datagram: [UInt8](repeating: 0, count: 134)))
    }

    func testTCPFrameVectors() throws {
        let j = try TestVectors.json("tcp_frames.json")
        let cipher = try TCPFrameCipher(tcpKey: TestVectors.bytes(j["tcpKeyHex"] as! String))
        let enc = try XCTUnwrap(j["encrypted"] as? [[String: String]])
        for e in enc {
            let json = Array(e["json"]!.utf8)
            let body = try cipher.seal(json, nonce: TestVectors.bytes(e["nonceHex"]!))
            let frame = try FrameCodec.frame(body)
            XCTAssertEqual(Hex.encode(frame), e["frameHex"])
            // Decode via the streaming decoder, byte by byte.
            var dec = FrameDecoder()
            var got: [UInt8]?
            for b in TestVectors.bytes(e["frameHex"]!) {
                dec.append([b])
                if let f = try dec.nextFrame() { got = f }
            }
            XCTAssertEqual(try cipher.open(XCTUnwrap(got)), json)
            var flipped = try XCTUnwrap(got)
            flipped[20] ^= 0x01
            XCTAssertThrowsError(try cipher.open(flipped))
        }
        // Random nonces differ between frames but still decrypt.
        let a = try cipher.seal([1, 2, 3]), b = try cipher.seal([1, 2, 3])
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(try cipher.open(a), [1, 2, 3])
        for p in try XCTUnwrap(j["plaintext"] as? [[String: String]]) {
            XCTAssertEqual(Hex.encode(try FrameCodec.frame(Array(p["json"]!.utf8))), p["frameHex"])
        }
    }

    func testFrameDecoderRejectsOversizeAndHandlesMultipleFrames() throws {
        var dec = FrameDecoder()
        dec.append([0x00, 0x10, 0x00, 0x01]) // 1 048 577
        XCTAssertThrowsError(try dec.nextFrame())
        var d2 = FrameDecoder()
        d2.append(try FrameCodec.frame([1]) + FrameCodec.frame([2, 3]) + [0, 0])
        XCTAssertEqual(try d2.nextFrame(), [1])
        XCTAssertEqual(try d2.nextFrame(), [2, 3])
        XCTAssertNil(try d2.nextFrame())
        XCTAssertEqual(d2.bufferedByteCount, 2)
        XCTAssertThrowsError(try FrameCodec.frame([UInt8](repeating: 0, count: FrameCodec.maxFrameLength + 1)))
    }

    func testClockSyncVector() throws {
        let j = try TestVectors.json("clock_sync.json")
        var sync = ClockSync()
        for s in try XCTUnwrap(j["samples"] as? [[String: Any]]) {
            let sample = ClockSample(t1: Int64(s["t1"] as! Int), t2: Int64(s["t2"] as! Int),
                                     t3: Int64(s["t3"] as! Int), t4: Int64(s["t4"] as! Int))
            XCTAssertEqual(sample.offsetUs, s["offsetUs"] as! Double, accuracy: 1e-9)
            XCTAssertEqual(Int(sample.rttUs), s["rttUs"] as! Int)
            sync.add(sample)
        }
        XCTAssertEqual(try XCTUnwrap(sync.bestOffsetUs), j["bestOffsetUs"] as! Double, accuracy: 1e-9)
        // Window of 8: the best sample ages out.
        for i in 0..<8 { sync.add(ClockSample(t1: 0, t2: 10, t3: 10, t4: Int64(5000 + i))) }
        XCTAssertEqual(sync.sampleCount, 8)
        XCTAssertEqual(sync.bestRttUs, 5000)
    }
}

final class SchedulerAndStoreTests: XCTestCase {
    func testSchedulerSeqHeartbeatAndPause() {
        var s = TouchPacketScheduler(heartbeatHz: 10)
        let p1 = s.heartbeatIfDue(nowUs: 1_000)
        XCTAssertEqual(p1?.seq, 1)
        XCTAssertEqual(p1?.flags, [.heartbeat])
        XCTAssertNil(s.heartbeatIfDue(nowUs: 50_000), "not due before 100 ms")
        XCTAssertNil(s.packet(forFrame: [], captureTimeUs: 60_000, nowUs: 60_000), "empty frames rely on heartbeat")
        let pt = TouchPointRecord(id: 0, state: .down, x: 1, y: 1, confidence: 200)
        let p2 = s.packet(forFrame: [pt], captureTimeUs: 70_000, nowUs: 71_000)
        XCTAssertEqual(p2?.seq, 2)
        XCTAssertEqual(p2?.points.count, 1)
        XCTAssertEqual(p2?.captureTimeUs, 70_000)
        XCTAssertNil(s.heartbeatIfDue(nowUs: 150_000))
        XCTAssertEqual(s.heartbeatIfDue(nowUs: 171_000)?.seq, 3)
        s.paused = true
        let p4 = s.heartbeat(nowUs: 172_000)
        XCTAssertEqual(p4.flags, [.heartbeat, .paused])
        XCTAssertTrue(p4.points.isEmpty)
        XCTAssertNil(s.packet(forFrame: [pt], captureTimeUs: 1, nowUs: 180_000), "paused suppresses points")
        XCTAssertEqual(s.packetsSent, 4)
    }

    func testPairingStoreRoundTrip() throws {
        let store = PairingStore(store: InMemorySecretStore())
        let id = store.deviceId()
        XCTAssertEqual(id, store.deviceId())
        XCTAssertEqual(id, id.lowercased())
        XCTAssertNotNil(UUID(uuidString: id))
        let secret = [UInt8](repeating: 7, count: 32)
        try store.save(PairedHost(hostId: "05c87460e907e28f", hostName: "PC", lastHost: "10.0.0.2", lastPort: 47800), secret: secret)
        XCTAssertEqual(store.secret(for: "05c87460e907e28f"), secret)
        XCTAssertEqual(store.allHosts().map(\.hostName), ["PC"])
        try store.remove(hostId: "05c87460e907e28f")
        XCTAssertNil(store.secret(for: "05c87460e907e28f"))
    }

    func testReconnectPolicyStaysWithinBudget() {
        let p = ReconnectPolicy()
        XCTAssertEqual(p.delay(forAttempt: 1), 0.2, accuracy: 1e-9)
        XCTAssertEqual(p.delay(forAttempt: 2), 0.4, accuracy: 1e-9)
        XCTAssertEqual(p.delay(forAttempt: 3), 0.8, accuracy: 1e-9)
        XCTAssertEqual(p.delay(forAttempt: 10), 1.0, accuracy: 1e-9)
    }

    func testDiscoveredHostTXTParsing() {
        let h = DiscoveredHost(serviceName: "PC", endpoint: .bonjour(name: "PC", type: "_tvtouch._tcp", domain: "local."),
                               txt: ["v": "1", "name": "Phòng khách", "os": "windows", "id": "05C87460E907E28F"])
        XCTAssertEqual(h.displayName, "Phòng khách")
        XCTAssertEqual(h.hostId, "05c87460e907e28f")
        XCTAssertTrue(h.isCompatible)
        let bad = DiscoveredHost(serviceName: "X", endpoint: .hostPort(host: "1.2.3.4", port: 1), txt: ["v": "2", "id": "zz"])
        XCTAssertNil(bad.hostId)
        XCTAssertFalse(bad.isCompatible)
        XCTAssertEqual(bad.displayName, "X")
    }
}
