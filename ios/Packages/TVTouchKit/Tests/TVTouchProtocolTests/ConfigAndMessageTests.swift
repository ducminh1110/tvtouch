import Foundation
import XCTest
import TVTouchProtocol
import TVTouchTestSupport

final class TouchConfigTests: XCTestCase {
    /// Every key/value of touch_config_defaults.json equals the Swift default, and vice versa.
    func testDefaultsMatchSharedVector() throws {
        let expected = try XCTUnwrap(JSONValue.decodeFrom(TestVectors.data("touch_config_defaults.json")).objectValue)
        let encoded = try XCTUnwrap(JSONValue.decodeFrom(JSONEncoder().encode(TouchConfig())).objectValue)
        XCTAssertEqual(Set(expected.keys), Set(encoded.keys), "key sets differ")
        XCTAssertEqual(Set(expected.keys), Set(TouchConfig.CodingKeys.allCases.map(\.rawValue)))
        for (k, ev) in expected {
            XCTAssertEqual(encoded[k], ev, "value of \(k)")
        }
        // Decoding the shared file gives exactly the defaults.
        let decoded = try TestVectors.decode(TouchConfig.self, from: "touch_config_defaults.json")
        XCTAssertEqual(decoded, TouchConfig())
    }

    func testCodableRoundTripUsesCamelCaseKeys() throws {
        var c = TouchConfig()
        c.sensitivity = 0.8
        c.detectMode = .dwell
        c.confirmFrames = 3
        c.autoframeMaxZoom = 1.5
        let data = try JSONEncoder().encode(c)
        let s = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(s.contains("\"autoframeMaxZoom\""))
        XCTAssertTrue(s.contains("\"detectMode\":\"dwell\""))
        XCTAssertEqual(try JSONDecoder().decode(TouchConfig.self, from: data), c)
    }

    func testPartialMergeKeepsAbsentKeysAndIgnoresUnknown() {
        var base = TouchConfig()
        base.sensitivity = 0.9
        let merged = base.merged(with: ["laserEnabled": .bool(true), "dwellClickMs": .number(450),
                                        "futureKey": .string("x"), "detectMode": .string("touch")])
        XCTAssertTrue(merged.laserEnabled)
        XCTAssertEqual(merged.dwellClickMs, 450)
        XCTAssertEqual(merged.detectMode, .touch)
        XCTAssertEqual(merged.sensitivity, 0.9)
        XCTAssertEqual(merged.touchDownScore, 0.6)
        // Unknown detect modes fall back to auto.
        XCTAssertEqual(base.merged(with: ["detectMode": .string("quantum")]).detectMode, .auto)
    }

    func testEffectiveScoresFollowSensitivityRule() {
        var c = TouchConfig()
        XCTAssertEqual(c.effectiveTouchDownScore, 0.6, accuracy: 1e-12)
        XCTAssertEqual(c.effectiveTouchUpScore, 0.4, accuracy: 1e-12)
        c.sensitivity = 1.0
        XCTAssertEqual(c.effectiveTouchDownScore, 0.5, accuracy: 1e-12)
        XCTAssertEqual(c.effectiveTouchUpScore, 0.3, accuracy: 1e-12)
        c.sensitivity = 0.0
        XCTAssertEqual(c.effectiveTouchDownScore, 0.7, accuracy: 1e-12)
        XCTAssertEqual(c.effectiveTouchUpScore, 0.5, accuracy: 1e-12)
    }
}

final class MessageTests: XCTestCase {
    func testDecodeTcpVectorJSONs() throws {
        let j = try TestVectors.json("tcp_frames.json")
        for e in try XCTUnwrap(j["encrypted"] as? [[String: Any]]) {
            let json = try XCTUnwrap(e["json"] as? String)
            let m = try ControlMessage.decode(Data(json.utf8))
            switch m {
            case .hello(let h):
                XCTAssertEqual(h.protocolVersion, 1)
                XCTAssertEqual(h.model, "iPhone14,5")
                XCTAssertEqual(h.deviceName, "iPhone của An")
                XCTAssertEqual(h.capabilities, Capabilities(lidar: false, maxFps: 60, maxTouches: 2))
                XCTAssertEqual(h.id, 1)
                XCTAssertEqual(h.ts, 123456789)
            case .ping(let p):
                XCTAssertEqual(p.t1, 2_000_000)
            case .calibShow(let s):
                XCTAssertEqual(s.pattern, .dots)
                XCTAssertEqual(s.points?.count, 2)
                XCTAssertEqual(s.on, true)
                XCTAssertEqual(s.nonce, "a1b2c3d4")
            default:
                XCTFail("unexpected \(m.typeName)")
            }
        }
        for e in try XCTUnwrap(j["plaintext"] as? [[String: Any]]) {
            let json = try XCTUnwrap(e["json"] as? String)
            guard case .sessionInit(let s) = try ControlMessage.decode(Data(json.utf8)) else { return XCTFail() }
            XCTAssertEqual(s.pairing, .known)
            XCTAssertEqual(s.nonce, "PvdueNl7eh0NV1t5xke89w")
        }
    }

    func testUnknownTypeAndUnknownKeysAreTolerated() throws {
        let m = try ControlMessage.decode(Data(#"{"type":"teleport","id":3,"ts":1}"#.utf8))
        XCTAssertEqual(m, .unknown(type: "teleport"))
        let p = try ControlMessage.decode(Data(#"{"type":"pong","id":2,"ts":5,"t1":1,"t2":2,"t3":3,"extra":{"a":1}}"#.utf8))
        XCTAssertEqual(p, .pong(Pong(t1: 1, t2: 2, t3: 3).with(id: 2, ts: 5)))
    }

    func testEncoderAssignsIncreasingIdsAndClockTs() throws {
        let clock = ManualClock(startUs: 1_000)
        var enc = ControlMessageEncoder(clock: clock)
        let (d1, id1) = try enc.encode(StateMessage(state: .running, reason: nil))
        clock.advance(byUs: 500)
        let (d2, id2) = try enc.encode(CalibResult(ok: true, rmsPx: 0.8, dotsFound: 24, dotsTotal: 24, reason: nil, message: nil))
        XCTAssertEqual(id1, 1)
        XCTAssertEqual(id2, 2)
        let o1 = try JSONSerialization.jsonObject(with: d1) as! [String: Any]
        XCTAssertEqual(o1["ts"] as? Int, 1_000)
        XCTAssertTrue(o1.keys.contains("reason"), "state.reason is written as null")
        let o2 = try JSONSerialization.jsonObject(with: d2) as! [String: Any]
        XCTAssertEqual(o2["ts"] as? Int, 1_500)
        XCTAssertTrue(o2["reason"] is NSNull)
        XCTAssertEqual(o2["type"] as? String, "calib_result")
    }

    func testHelloEncodesProtocolKeyAndConfigFull() throws {
        let h = Hello(model: "iPhone14,5", appVersion: "1.0.0 (1)", deviceName: "A",
                      capabilities: Capabilities(lidar: true, maxFps: 120, maxTouches: 2))
        let o = try JSONSerialization.jsonObject(with: ControlMessageEncoder.encodeHandshake(h)) as! [String: Any]
        XCTAssertEqual(o["protocol"] as? Int, 1)
        XCTAssertNil(o["protocolVersion"])
        let cfg = ConfigMessage(full: TouchConfig())
        XCTAssertEqual(cfg.touch.count, TouchConfig.CodingKeys.allCases.count)
        XCTAssertEqual(TouchConfig().merged(with: cfg.touch), TouchConfig())
    }

    func testPairingURIVector() throws {
        let j = try TestVectors.json("crypto_session.json")
        let p = try XCTUnwrap(j["pairingUri"] as? [String: Any])
        let uri = try PairingURI.parse(try XCTUnwrap(p["uri"] as? String))
        XCTAssertEqual(uri.host, p["host"] as? String)
        XCTAssertEqual(Int(uri.port), p["port"] as? Int)
        XCTAssertEqual(uri.hostId, p["hostId"] as? String)
        XCTAssertEqual(Hex.encode(uri.secret), p["secretHex"] as? String)
        XCTAssertEqual(uri.name, p["name"] as? String)
        XCTAssertEqual(try PairingURI.parse(uri.uriString()), uri)
        XCTAssertThrowsError(try PairingURI.parse("http://pair?h=1.2.3.4:47800"))
        XCTAssertThrowsError(try PairingURI.parse("tvtouch://pair?h=1.2.3.4:47800&id=zz&k=AA"))
        XCTAssertThrowsError(try PairingURI.parse("tvtouch://pair?h=1.2.3.4:47800&id=05c87460e907e28f&k=AAAA"))
    }

    func testBase64URL() {
        let bytes: [UInt8] = [0xfb, 0xff, 0xfe, 0x00, 0x01]
        let s = Base64URL.encode(bytes)
        XCTAssertFalse(s.contains("="))
        XCTAssertFalse(s.contains("+"))
        XCTAssertEqual(Base64URL.decode(s).map { [UInt8]($0) }, bytes)
        XCTAssertNil(Base64URL.decode("a"))
        XCTAssertNil(Base64URL.decode("ab*c"))
    }
}

extension Pong {
    func with(id: Int, ts: Int64) -> Pong {
        var p = self
        p.id = id
        p.ts = ts
        return p
    }
}
