import XCTest
import TVTouchProtocol
import TVTouchTestSupport

final class TouchPacketTests: XCTestCase {
    struct Vectors: Decodable {
        struct Point: Decodable {
            var id: UInt8; var state: UInt8; var x: UInt16; var y: UInt16
            var confidence: UInt8; var hoverMm: UInt8; var sizeMm10: UInt16; var stateName: String
        }
        struct Decoded: Decodable {
            var flags: UInt8; var paused: Bool; var calibrating: Bool; var heartbeat: Bool
            var seq: UInt32; var captureTimeUs: UInt64; var points: [Point]
        }
        struct Valid: Decodable { var name: String; var hex: String; var decoded: Decoded }
        struct Invalid: Decodable { var name: String; var hex: String; var reason: String }
        var valid: [Valid]
        var invalid: [Invalid]
    }

    func testValidVectorsDecodeAndRoundTrip() throws {
        let v = try TestVectors.decode(Vectors.self, from: "udp_packets.json")
        XCTAssertFalse(v.valid.isEmpty)
        for c in v.valid {
            let bytes = TestVectors.bytes(c.hex)
            let p = try TouchPacket.decode(bytes)
            XCTAssertEqual(p.flags.rawValue, c.decoded.flags, c.name)
            XCTAssertEqual(p.flags.contains(.paused), c.decoded.paused, c.name)
            XCTAssertEqual(p.flags.contains(.calibrating), c.decoded.calibrating, c.name)
            XCTAssertEqual(p.flags.contains(.heartbeat), c.decoded.heartbeat, c.name)
            XCTAssertEqual(p.seq, c.decoded.seq, c.name)
            XCTAssertEqual(p.captureTimeUs, c.decoded.captureTimeUs, c.name)
            XCTAssertEqual(p.points.count, c.decoded.points.count, c.name)
            for (a, e) in zip(p.points, c.decoded.points) {
                XCTAssertEqual(a.id, e.id)
                XCTAssertEqual(a.state.rawValue, e.state)
                XCTAssertEqual(a.state.description, e.stateName)
                XCTAssertEqual(a.x, e.x)
                XCTAssertEqual(a.y, e.y)
                XCTAssertEqual(a.confidence, e.confidence)
                XCTAssertEqual(a.hoverMm, e.hoverMm)
                XCTAssertEqual(a.sizeMm10, e.sizeMm10)
            }
            // Encode from the *expected* fields and compare byte-exact.
            let rebuilt = TouchPacket(
                flags: TouchPacketFlags(rawValue: c.decoded.flags), seq: c.decoded.seq,
                captureTimeUs: c.decoded.captureTimeUs,
                points: c.decoded.points.map {
                    TouchPointRecord(id: $0.id, state: TouchPointState(rawValue: $0.state)!, x: $0.x, y: $0.y,
                                     confidence: $0.confidence, hoverMm: $0.hoverMm, sizeMm10: $0.sizeMm10)
                })
            XCTAssertEqual(Hex.encode(rebuilt.encoded()), c.hex.lowercased(), c.name)
            XCTAssertEqual(rebuilt.encodedSize, bytes.count)
        }
    }

    func testInvalidVectorsAreRejectedWithReason() throws {
        let v = try TestVectors.decode(Vectors.self, from: "udp_packets.json")
        XCTAssertFalse(v.invalid.isEmpty)
        for c in v.invalid {
            XCTAssertThrowsError(try TouchPacket.decode(TestVectors.bytes(c.hex)), c.name) { err in
                XCTAssertEqual((err as? TouchPacketError)?.rawValue, c.reason, c.name)
            }
        }
    }

    func testMaxSizeAndSlices() throws {
        let pts = (0..<10).map { TouchPointRecord(id: UInt8($0), state: .move, x: 1, y: 2, confidence: 3) }
        let p = TouchPacket(seq: 7, captureTimeUs: 99, points: pts)
        let enc = p.encoded()
        XCTAssertEqual(enc.count, TouchPacket.maxPlaintextSize)
        // Decoding from an ArraySlice with a non-zero start index must work too.
        let padded = [0xAA] + enc
        XCTAssertEqual(try TouchPacket.decode(padded[1...]), p)
    }
}

final class CoordinatesTests: XCTestCase {
    func testNormalizeVectors() throws {
        let j = try TestVectors.json("coords.json")
        let norm = try XCTUnwrap(j["normalize"] as? [[String: Any]])
        for c in norm {
            let v = try XCTUnwrap(c["value"] as? Double)
            let u = try XCTUnwrap(c["u16"] as? Int)
            XCTAssertEqual(Int(Coordinates.toU16(v)), u, "value \(v)")
        }
        let mapping = try XCTUnwrap(j["mapping"] as? [[String: Any]])
        for m in mapping {
            let b = try XCTUnwrap(m["bounds"] as? [Double])
            let u = try XCTUnwrap(m["u16"] as? [Int])
            let px = try XCTUnwrap(m["px"] as? [Double])
            XCTAssertEqual(Coordinates.toPixels(u: UInt16(u[0]), origin: b[0], extent: b[2]), px[0], accuracy: 1e-9)
            XCTAssertEqual(Coordinates.toPixels(u: UInt16(u[1]), origin: b[1], extent: b[3]), px[1], accuracy: 1e-9)
        }
        XCTAssertEqual(Coordinates.toU16(.nan), 0)
        XCTAssertEqual(Coordinates.fromU16(65535), 1)
    }

    func testCalibQRPayloadVector() throws {
        let j = try TestVectors.json("coords.json")
        let q = try XCTUnwrap(j["calibQrPayload"] as? [String: Any])
        let payload = try XCTUnwrap(q["payload"] as? String)
        let parsed = try XCTUnwrap(CalibQRPayload.parse(payload))
        XCTAssertEqual(parsed.corner.rawValue, q["corner"] as? String)
        XCTAssertEqual(parsed.widthPx, q["widthPx"] as? Int)
        XCTAssertEqual(parsed.heightPx, q["heightPx"] as? Int)
        XCTAssertEqual(parsed.nonce, q["nonce"] as? String)
        XCTAssertEqual(parsed.string, payload)
        XCTAssertNil(CalibQRPayload.parse("TVT2:TR:3840x2160:a1b2c3d4"))
        XCTAssertNil(CalibQRPayload.parse("TVT1:XX:3840x2160:a1b2c3d4"))
        XCTAssertNil(CalibQRPayload.parse("TVT1:TR:3840:a1b2c3d4"))
        XCTAssertNil(CalibQRPayload.parse("TVT1:TR:3840x2160:a1b2"))
    }

    func testQRGeometry() {
        let g = CalibQRGeometry(widthPx: 1920, heightPx: 1080)
        XCTAssertEqual(g.margin, 21.6, accuracy: 1e-9)
        XCTAssertEqual(g.side, 129.6, accuracy: 1e-9)
        XCTAssertEqual(g.origin(of: .topLeft).x, 21.6, accuracy: 1e-9)
        XCTAssertEqual(g.origin(of: .topRight).x, 1920 - 21.6 - 129.6, accuracy: 1e-9)
        XCTAssertEqual(g.origin(of: .bottomRight).y, 1080 - 21.6 - 129.6, accuracy: 1e-9)
        XCTAssertEqual(g.origin(of: .bottomLeft).x, 21.6, accuracy: 1e-9)
        XCTAssertEqual(g.corners(of: .topLeft)[2].x, 21.6 + 129.6, accuracy: 1e-9)
    }
}
