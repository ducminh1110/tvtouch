import XCTest
import TVTouchProtocol
@testable import DirectControl

final class RDPEITests: XCTestCase {
    private func enc(_ f: (inout [UInt8]) throws -> Void) rethrows -> [UInt8] { var b: [UInt8] = []; try f(&b); return b }

    /// Expected bytes follow FreeRDP rdpei_common.c (rdpei_write_*), which interoperates with Windows.
    func testVariableLengthIntegers() throws {
        XCTAssertEqual(try enc { try RDPEI.put2U(0x05, &$0) }, [0x05])
        XCTAssertEqual(try enc { try RDPEI.put2U(0x7F, &$0) }, [0x80, 0x7F])       // FreeRDP: >= 0x7F uses 2 bytes
        XCTAssertEqual(try enc { try RDPEI.put2U(0x1234, &$0) }, [0x92, 0x34])
        XCTAssertThrowsError(try enc { try RDPEI.put2U(0x8000, &$0) })
        XCTAssertEqual(try enc { try RDPEI.put2S(-5, &$0) }, [0x45])
        XCTAssertEqual(try enc { try RDPEI.put2S(0x123, &$0) }, [0x81, 0x23])
        XCTAssertEqual(try enc { try RDPEI.put2S(-0x123, &$0) }, [0xC1, 0x23])
        XCTAssertEqual(try enc { try RDPEI.put4U(0x3F, &$0) }, [0x3F])
        XCTAssertEqual(try enc { try RDPEI.put4U(0x40, &$0) }, [0x40, 0x40])
        XCTAssertEqual(try enc { try RDPEI.put4U(0x12345, &$0) }, [0x81, 0x23, 0x45])
        XCTAssertEqual(try enc { try RDPEI.put4U(0x1234567, &$0) }, [0xC1, 0x23, 0x45, 0x67])
        XCTAssertEqual(try enc { try RDPEI.put4S(1919, &$0) }, [0x47, 0x7F])
        XCTAssertEqual(try enc { try RDPEI.put4S(-3, &$0) }, [0x23])
        XCTAssertEqual(try enc { try RDPEI.put8U(0, &$0) }, [0x00])
        XCTAssertEqual(try enc { try RDPEI.put8U(16_000, &$0) }, [0x40, 0x3E, 0x80]) // 0x3E80 > 0x1FFF → 3 bytes
        XCTAssertEqual(try enc { try RDPEI.put8U(0x12345, &$0) }, [0x41, 0x23, 0x45])
        XCTAssertEqual(try enc { try RDPEI.put8U(0x12_3456_789A, &$0) }, [0x92, 0x34, 0x56, 0x78, 0x9A])
    }

    func testReadyHandshake() throws {
        var s = RDPEITouchState(desktopWidth: 1920, desktopHeight: 1080)
        // SC_READY: header (eventId 1, length 10) + protocolVersion V200
        let sc = Data([0x01, 0x00, 0x0A, 0, 0, 0, 0x00, 0x00, 0x02, 0x00])
        let reply = try XCTUnwrap(s.receive(sc))
        XCTAssertEqual([UInt8](reply), [0x02, 0x00, 0x10, 0, 0, 0, 0x03, 0, 0, 0, 0x00, 0x00, 0x02, 0x00, 0x0A, 0x00])
        XCTAssertTrue(s.isActive)
        _ = s.receive(Data([0x04, 0x00, 0x06, 0, 0, 0]))
        XCTAssertFalse(s.isActive)
    }

    func testContactTransitions() throws {
        var s = RDPEITouchState(desktopWidth: 1920, desktopHeight: 1080)
        _ = s.receive(Data([0x01, 0x00, 0x0A, 0, 0, 0, 0x00, 0x00, 0x01, 0x00]))
        func p(_ id: UInt8, _ st: TouchPointState) -> TouchPointRecord {
            TouchPointRecord(id: id, state: st, x: 32768, y: 32768, confidence: 255, hoverMm: 255, sizeMm10: 100)
        }
        let down = try XCTUnwrap(s.frame([p(0, .down)], timeUs: 1_000))
        XCTAssertEqual(down[0], 0x03)                       // EVENTID_TOUCH
        XCTAssertEqual(Int(down[2]), down.count)            // pduLength
        // body: encodeTime 0, frameCount 1, contactCount 1, frameOffset 0, contactId 0, fields 0x05
        XCTAssertEqual(Array(down[6..<12]), [0x00, 0x01, 0x01, 0x00, 0x00, 0x05])
        XCTAssertTrue(down.contains(0x19))                  // DOWN|INRANGE|INCONTACT
        let move = try XCTUnwrap(s.frame([p(0, .move)], timeUs: 17_000))
        XCTAssertTrue(move.contains(0x1A))                  // UPDATE|INRANGE|INCONTACT
        let up = try XCTUnwrap(s.frame([], timeUs: 33_000)) // missing from full state → UP
        XCTAssertTrue(up.contains(0x04))
        XCTAssertNil(s.frame([], timeUs: 50_000))
    }
}
