import XCTest
import TVTouchProtocol
import CalibrationKit
@testable import DirectControl

final class PointerEmulatorTests: XCTestCase {
    private func pt(_ id: UInt8, _ s: TouchPointState, _ x: Double, _ y: Double) -> TouchPointRecord {
        TouchPointRecord(id: id, state: s, x: UInt16(x * 65535), y: UInt16(y * 65535), confidence: 255, hoverMm: 255, sizeMm10: 100)
    }

    func testTapIsLeftClick() {
        var e = PointerEmulator(desktopWidth: 1920, desktopHeight: 1080)
        var a = e.process(points: [pt(0, .down, 0.5, 0.5)], timeMs: 0)
        a += e.process(points: [pt(0, .move, 0.5, 0.5)], timeMs: 16)
        a += e.process(points: [pt(0, .up, 0.5, 0.5)], timeMs: 100)
        XCTAssertEqual(a, [.move(x: 960, y: 540), .button(.left, down: true, x: 960, y: 540), .button(.left, down: false, x: 960, y: 540)])
    }

    func testDragPressesAtStartAndReleasesAtEnd() {
        var e = PointerEmulator(desktopWidth: 1000, desktopHeight: 1000)
        var a = e.process(points: [pt(0, .down, 0.1, 0.1)], timeMs: 0)
        a += e.process(points: [pt(0, .move, 0.2, 0.1)], timeMs: 16)
        a += e.process(points: [pt(0, .move, 0.3, 0.1)], timeMs: 32)
        a += e.process(points: [], timeMs: 48)
        XCTAssertEqual(a.first, .move(x: 100, y: 100))
        XCTAssertEqual(a[1], .button(.left, down: true, x: 100, y: 100))
        XCTAssertEqual(a.last, .button(.left, down: false, x: 300, y: 100))
        XCTAssertTrue(a.contains(.move(x: 200, y: 100)))
    }

    func testLongPressIsRightClickOnce() {
        var e = PointerEmulator(desktopWidth: 1000, desktopHeight: 1000)
        var a: [PointerAction] = []
        for i in 0...50 { a += e.process(points: [pt(0, .move, 0.5, 0.5)], timeMs: Double(i) * 16) }
        a += e.process(points: [], timeMs: 900)
        XCTAssertEqual(a.filter { if case .button(.right, true, _, _) = $0 { return true }; return false }.count, 1)
        XCTAssertFalse(a.contains { if case .button(.left, _, _, _) = $0 { return true }; return false })
    }

    func testTwoFingerScrollAndTap() {
        var e = PointerEmulator(desktopWidth: 1000, desktopHeight: 1000)
        var a = e.process(points: [pt(0, .down, 0.4, 0.4), pt(1, .down, 0.6, 0.4)], timeMs: 0)
        for i in 1...10 {
            let y = 0.4 + Double(i) * 0.01
            a += e.process(points: [pt(0, .move, 0.4, y), pt(1, .move, 0.6, y)], timeMs: Double(i) * 16)
        }
        a += e.process(points: [], timeMs: 200)
        let wheel = a.compactMap { if case let .wheel(v, _, _, _) = $0 { return v }; return nil }.reduce(0, +)
        XCTAssertEqual(wheel, 3 * 120) // 0.10 travel / 0.03 per notch, natural: fingers down → scroll up
        XCTAssertFalse(a.contains { if case .button = $0 { return true }; return false })

        var e2 = PointerEmulator(desktopWidth: 1000, desktopHeight: 1000)
        var b = e2.process(points: [pt(0, .down, 0.4, 0.4), pt(1, .down, 0.6, 0.4)], timeMs: 0)
        b += e2.process(points: [], timeMs: 120)
        XCTAssertTrue(b.contains(.button(.right, down: true, x: 400, y: 400)))
    }

    func testPinchSendsCtrlWheel() {
        var e = PointerEmulator(desktopWidth: 1000, desktopHeight: 1000)
        var a = e.process(points: [pt(0, .down, 0.45, 0.5), pt(1, .down, 0.55, 0.5)], timeMs: 0)
        a += e.process(points: [pt(0, .move, 0.40, 0.5), pt(1, .move, 0.60, 0.5)], timeMs: 16)
        XCTAssertEqual(Array(a.suffix(3)), [.control(down: true), .wheel(vertical: 120, horizontal: 0, x: 500, y: 500), .control(down: false)])
    }

    func testHoverMovesAndReleaseAllEndsDrag() {
        var e = PointerEmulator(desktopWidth: 1000, desktopHeight: 1000)
        XCTAssertEqual(e.process(points: [pt(0, .hover, 0.25, 0.25)], timeMs: 0), [.move(x: 250, y: 250)])
        _ = e.process(points: [pt(0, .down, 0.1, 0.1)], timeMs: 10)
        _ = e.process(points: [pt(0, .move, 0.3, 0.1)], timeMs: 26)
        XCTAssertEqual(e.releaseAll(), [.button(.left, down: false, x: 300, y: 100)])
    }
}

final class DirectTargetTests: XCTestCase {
    func testValidateAndSplit() {
        XCTAssertNil(DirectTarget.validate(host: "192.168.1.20", port: 3389, username: "an"))
        XCTAssertEqual(DirectTarget.validate(host: "", port: 3389, username: "an"), "direct.error.host")
        XCTAssertEqual(DirectTarget.validate(host: "pc", port: 0, username: "an"), "direct.error.port")
        XCTAssertEqual(DirectTarget.validate(host: "pc", port: 3389, username: " "), "direct.error.user")
        XCTAssertEqual(DirectTarget.splitUser("CORP\\an").domain, "CORP")
        XCTAssertEqual(DirectTarget.splitUser("an").user, "an")
    }

    func testCornerProfileMapsCornersToDesktop() throws {
        let t = DirectTarget(host: "pc", username: "an", desktopWidth: 1920, desktopHeight: 1080)
        let c = [Point2(300, 200), Point2(1600, 230), Point2(1580, 900), Point2(320, 880)]
        let p = try XCTUnwrap(ManualCornerCalibration.profile(corners: c, cameraWidth: 1920, cameraHeight: 1080,
                                                             target: t, optics: OpticsSnapshot(lens: .ultraWide, zoomFactor: 1)))
        let m = try XCTUnwrap(p.mapper)
        let centre = try XCTUnwrap(p.screenToCamera.apply(Point2(960, 540)))
        let n = try XCTUnwrap(m.toScreen(centre))
        XCTAssertEqual(n.x, 0.5, accuracy: 1e-6)
        XCTAssertEqual(n.y, 0.5, accuracy: 1e-6)
        XCTAssertNil(ManualCornerCalibration.profile(corners: [c[0], c[2], c[1], c[3]], cameraWidth: 1920, cameraHeight: 1080,
                                                      target: t, optics: OpticsSnapshot(lens: .wide, zoomFactor: 1)))
    }
}
